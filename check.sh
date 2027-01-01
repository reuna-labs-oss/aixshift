#!/usr/bin/env bash
#
# What CI would do, on this computer.
#
#   ./check.sh source [COMPONENT...]   build and vet each component for AIX, and
#                                      run the tests of what the ports changed
#   ./check.sh join 5.0                install dist/ on AIX in an emulator, join it
#   ./check.sh join 4.20               to a cluster, test it, and take it all down
#   ./check.sh                         all of it, with build.sh in between
#
# source needs Docker if this is not Linux. join needs Docker and the AIX machine
# described in lab/README.md; KEEP=1 leaves it and the cluster running. WORK and
# CLEAN are as for build.sh.
set -euo pipefail
. "$(dirname "$0")/lib.sh"

aix() { GOOS=aix GOARCH=ppc64 "$@"; }

# go test on Linux, which the tests were written for: elsewhere the programs run
# in a container. They see the sources at the same path.
linux_test() {
	if [ "$(uname -s)" = Linux ]; then
		go test "$@"
		return
	fi
	mkdir -p "$WORK/tmp"
	printf '#!/bin/sh\nexec docker run --rm --privileged -v "%s:%s" -w "$PWD" debian:stable-slim "$@"\n' "$WORK" "$WORK" >"$WORK/in-linux"
	chmod +x "$WORK/in-linux"
	GOOS=linux GOTMPDIR=$WORK/tmp go test -exec "$WORK/in-linux" "$@"
}

source_containerd() {
	linux_test ./internal/wpar ./core/runtime/v2
	linux_test -run AIX ./internal/cri/server
	aix go build -o "$WORK/bin/" ./cmd/containerd ./cmd/containerd-shim-wpar-v1 ./cmd/ctr
	aix go vet ./internal/wpar ./cmd/containerd-shim-wpar-v1 ./core/runtime/v2 ./internal/cri/server/...
	aix go test -c -o /dev/null ./internal/wpar
	aix go test -c -o /dev/null ./internal/cri/server
}
source_kubernetes() {
	local p
	p=$({
		git ls-files '*_aix.go' '*_aix_*.go'
		git grep -lE '^//go:build .*aix|GOOS [!=]= "aix"' -- '*.go'
	} | grep -v '^vendor/' | xargs -n1 dirname | sort -u | sed 's,^,./,')
	aix go build -o "$WORK/bin/" ./cmd/kubelet
	# shellcheck disable=SC2086
	aix go vet $p
	# shellcheck disable=SC2086
	aix go test -c -o /dev/null $p
	linux_test ./pkg/kubelet/aixstats ./pkg/kubelet/pluginmanager/pluginwatcher ./pkg/kubelet/lifecycle \
		./pkg/volume ./pkg/volume/emptydir ./pkg/volume/util ./pkg/volume/util/subpath \
		./staging/src/k8s.io/cri-client/pkg/logs ./staging/src/k8s.io/mount-utils
}
source_amco() { make verify OUT="$WORK/amco"; rm -rf "$WORK/amco"; }
source_topolvm() { make check-aix; rm -rf build; }
source_buildah() {
	export GOFLAGS=-tags=containers_image_openpgp
	./hack/aix/vendor.sh check
	aix go build -mod=vendor -o "$WORK/bin/" ./cmd/buildah
	aix go vet . ./bind/... ./chroot/... ./cmd/... ./copier/... ./define/... ./imagebuildah/... ./internal/namefs/... ./internal/volumes/... ./pkg/... ./util/...
	linux_test ./internal/namefs/... ./pkg/parse/... ./pkg/util/...
}
source_csi-registrar() { aix go vet -mod=vendor ./cmd/csi-node-driver-registrar; }
source_machine-config() {
	export GOFLAGS=-mod=vendor
	linux_test ./pkg/daemon/aix
	make machine-config-daemon-aix
	# -copylocks=false: upstream's pinned_image_set_test.go fails that check.
	aix go vet -copylocks=false -tags containers_image_openpgp ./pkg/daemon/... ./cmd/machine-config-daemon
	aix go test -c -o /dev/null -tags containers_image_openpgp ./pkg/daemon
	rm -rf _output
}
source_trivy() {
	hack/aix/build.sh "$WORK/bin/trivy"
	# The skipped test reads a package that upstream downloads first (mage rpm:fixtures).
	linux_test -skip Test_rpmArchiveAnalyzer_Analyze ./internal/sqlite/... ./pkg/detector/ospkg/... ./pkg/fanal/analyzer/pkg/... ./pkg/purl/... ./pkg/report/table/... ./pkg/scan/...
}

source_checks() {
	local n src rc=0 failed=''
	mkdir -p "$WORK/bin" "$WORK/log"
	[ $# -gt 0 ] || set -- $(all)
	for n in "$@"; do
		src=$(source_of "$n")
		printf '%-18s ' "$n"
		SECONDS=0
		# In a shell of its own: set -e has no effect in the condition of an if.
		set +e
		(
			set -e
			cd "$src"
			"source_${n%%-[0-9]*}"
		) >"$WORK/log/$n" 2>&1
		rc=$?
		set -e
		if [ $rc = 0 ]; then
			echo "ok    ${SECONDS}s"
		else
			echo "FAIL  see $WORK/log/$n"
			failed="$failed $n"
		fi
		rm -rf "${WORK:?}/bin/"*
		git -C "$src" checkout -q .
		done_with "$n"
	done
	[ -z "$failed" ] || die "failed:$failed"
}

join_check() {
	local cluster rc=0
	case ${1:-} in 5.0) cluster=kind ;; 4.20) cluster=microshift ;; *) die "usage: check.sh join 5.0|4.20" ;; esac
	"$ROOT/lab/cluster.sh" up $cluster
	"$ROOT/lab/vm/up.sh"
	"$ROOT/lab/node.sh" join "$1"
	if [ -n "${KEEP:-}" ]; then
		KEEP=1 "$ROOT/lab/test.sh"
		return
	fi
	KEEP=1 "$ROOT/lab/test.sh" || rc=1
	"$ROOT/lab/test.sh" reboot || rc=1
	kubectl --kubeconfig "${STATE:-$HOME/.cache/aixshift-lab}/kubeconfig" delete namespace lab lab-other --timeout=180s || rc=1
	"$ROOT/lab/node.sh" leave || rc=1
	"$ROOT/lab/vm/down.sh" || rc=1
	"$ROOT/lab/cluster.sh" down
	return $rc
}

case ${1:-all} in
source) shift; source_checks "$@" ;;
join) shift; join_check "$@" ;;
all)
	source_checks
	"$ROOT/build.sh"
	join_check 5.0
	join_check 4.20
	;;
*) sed -n '3,15p' "$0"; exit 2 ;;
esac
