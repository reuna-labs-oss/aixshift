#!/usr/bin/env bash
#
# Builds everything in `components` from the sources on GitHub into dist/.
#
#   ./build.sh                   all
#   ./build.sh containerd amco   only these; then `./build.sh package`
#
# WORK=DIR   sources and build cache, about 6 GB (default: in $TMPDIR)
# CLEAN=1    delete them after each component, for small disks
# IMAGE=REF  what the manifests and the image call the AMCO image
#
# Needs Go, git, and docker with buildx for the AMCO image.
set -euo pipefail
. "$(dirname "$0")/lib.sh"
OUT=$ROOT/dist
NODE=$OUT/node CLUSTER=$OUT/cluster
IMAGE=${IMAGE:-ghcr.io/reuna-labs-oss/aix-machine-config-operator:$RELEASE}

aix() { GOOS=aix GOARCH=ppc64 go build -trimpath "$@"; }

build_containerd() {
	local p=github.com/containerd/containerd/v2/version c
	mkdir -p "$NODE/containerd-aix"
	for c in containerd containerd-shim-wpar-v1 ctr; do
		aix -ldflags "-s -w -X $p.Version=$(field containerd 5) -X $p.Revision=$(field containerd 3)" -o "$NODE/containerd-aix/$c" "./cmd/$c"
	done
	cp contrib/aix/build-wpar-template.sh "$NODE/"
}

build_kubernetes() { # the script stamps the version of the OpenShift release
	SOURCE_DATE_EPOCH=$(git show -s --format=%ct HEAD) openshift-hack/build-aix-kubelet.sh
	mkdir -p "$NODE"
	mv _output/local/bin/aix/ppc64/kubelet "$NODE/kubelet-${1#kubernetes-}"
}

build_amco() {
	local a tmp
	mkdir -p "$NODE" "$CLUSTER/hack"
	GOFLAGS=-trimpath make -s agent-aix VERSION="$RELEASE" OUT="$WORK/amco"
	cp "$WORK/amco/aix/ppc64/amco-agent" hack/aix/install-*.sh "$NODE/"
	cp hack/agent-kubeconfig.sh hack/node-bootstrap-kubeconfig.sh hack/rendered-config.sh "$CLUSTER/hack/"
	make -s manifests IMAGE="$IMAGE" OUT="$WORK/amco"
	rm -rf "$CLUSTER/manifests"
	cp -R "$WORK/amco/manifests" "$CLUSTER/"
	# The image, for every kind of node that OpenShift runs on. Nothing in the
	# Dockerfile runs, so no emulation is needed.
	tmp=$WORK/amco/image
	for a in amd64 arm64 ppc64le s390x; do
		mkdir -p "$tmp/$a"
		GOOS=linux GOARCH=$a go build -trimpath -mod=vendor -tags containers_image_openpgp -ldflags "-s -w -X github.com/reuna-labs/aix-machine-config-operator/pkg/version.Version=$RELEASE" -o "$tmp/$a/" ./cmd/aix-machine-config-operator ./cmd/aix-service-gateway
		[ "${CLEAN:-0}" != 1 ] || go clean -cache # more than 1 GB for each
	done
	licenses amco ./cmd/... >"$tmp/LICENSES.txt"
	cat >"$tmp/Dockerfile" <<-'DOCKER'
	FROM registry.access.redhat.com/ubi9/ubi-minimal:latest
	ARG TARGETARCH
	COPY ${TARGETARCH}/* /usr/bin/
	COPY LICENSES.txt /licenses/
	USER 65532:65532
	ENTRYPOINT ["/usr/bin/aix-machine-config-operator"]
	DOCKER
	"$ROOT/image.sh" archive "$tmp" "$IMAGE" "$OUT/aixshift-$RELEASE-amco-image.tar"
	rm -rf "$WORK/amco"
}

build_topolvm() {
	mkdir -p "$NODE/topolvm" "$CLUSTER/hack"
	aix -ldflags "-s -w -X github.com/topolvm/topolvm.Version=$(field topolvm 5)" -o "$NODE/topolvm/hypertopolvm" ./cmd/hypertopolvm
	cp hack/aix/install-topolvm.sh "$NODE/topolvm/"
	cp hack/aix/node-kubeconfig.sh "$CLUSTER/hack/topolvm-node-kubeconfig.sh"
	# The released chart does not fit: its LogicalVolume type lacks a field that
	# this topolvm-node selects by. Without cert-manager, which most clusters have.
	rm -rf "$CLUSTER/topolvm-chart"
	cp -R charts/topolvm "$CLUSTER/topolvm-chart"
	rm -f "$CLUSTER/topolvm-chart/Chart.lock"
	sed -i.bak '/^dependencies:/,/condition:/d' "$CLUSTER/topolvm-chart/Chart.yaml"
	rm "$CLUSTER/topolvm-chart/Chart.yaml.bak"
	grep -q '^version:' "$CLUSTER/topolvm-chart/Chart.yaml"
}

build_csi-registrar() {
	mkdir -p "$NODE/topolvm"
	aix -mod=vendor -ldflags "-s -w -X main.version=$(field csi-registrar 5)" -o "$NODE/topolvm/csi-node-driver-registrar" ./cmd/csi-node-driver-registrar
}

build_buildah() {
	mkdir -p "$NODE"
	aix -mod=vendor -tags containers_image_openpgp -ldflags "-s -w -X main.GitCommit=$(field buildah 3)" -o "$NODE/buildah" ./cmd/buildah
}

# licenses NAME PACKAGE...: the licences of the component and of what is linked in.
# (From the sources: Go cannot read the build information of stripped AIX programs.)
licenses() {
	local name=$1 m v d platforms=aix/ppc64
	shift
	[ "$name" != amco ] || platforms="aix/ppc64 linux/amd64" # the image
	echo "######## $name: $(field "$name" 2) $(field "$name" 3)"
	find . -maxdepth 1 -type f \( -iname 'LICENSE*' -o -iname 'NOTICE*' \) -exec cat {} +
	for v in $platforms; do
		GOOS=${v%/*} GOARCH=${v#*/} go list -tags containers_image_openpgp -deps -f '{{with .Module}}{{if not .Main}}{{.Path}} {{with .Replace}}{{.Version}}{{else}}{{.Version}}{{end}} {{.Dir}}{{end}}{{end}}' "$@"
	done | sort -u >"$WORK/modules"
	[ -s "$WORK/modules" ] || die "no modules found for $name"
	while read -r m v d; do
		[ ! -d "vendor/$m" ] || d=vendor/$m
		[ -d "$d" ] || die "no sources of $m for its licence"
		echo "######## $m $v"
		find "$d/" -maxdepth 1 -type f \( -iname 'LICENSE*' -o -iname 'LICENCE*' -o -iname 'NOTICE*' -o -iname 'COPYING*' -o -iname 'PATENTS*' \) -exec cat {} +
	done <"$WORK/modules"
}

package() {
	local f name tar
	[ -d "$NODE" ] && [ -d "$CLUSTER" ] || die "nothing was built"
	cp "$ROOT/LICENSE" "$ROOT/VERSION" "$ROOT/components" "$NODE/"
	cp "$ROOT/LICENSE" "$ROOT/VERSION" "$ROOT/components" "$ROOT/image.sh" "$CLUSTER/"
	cat "$OUT"/licenses/* >"$NODE/THIRD-PARTY-LICENSES.txt"
	# AIX has no GNU tar: plain ustar, without the extended headers of macOS.
	for f in node cluster; do
		name=aixshift-$RELEASE-$f
		if tar --version | grep -q GNU; then
			tar=(--owner=0 --group=0 --transform "s,^$f,$name,")
		else
			tar=(--uid 0 --gid 0 -s ",^$f,$name,")
		fi
		COPYFILE_DISABLE=1 tar --format ustar "${tar[@]}" -cf - -C "$OUT" "$f" | gzip -9n >"$OUT/$name.tar.gz" ||
			die "packing $f failed"
	done
	(cd "$OUT" && shasum -a 256 aixshift-"$RELEASE"-* >SHA256SUMS && cat SHA256SUMS && du -h aixshift-*)
}

names=$*
[ -n "$names" ] || names="$(released) package"
mkdir -p "$WORK" "$OUT/licenses"
for n in $names; do
	say "$n"
	if [ "$n" = package ]; then package; continue; fi
	src=$(source_of "$n")
	(
		cd "$src"
		case $n in
		kubernetes-*) build_kubernetes "$n"; pkgs=(./cmd/kubelet) ;;
		containerd) build_containerd; pkgs=(./cmd/containerd ./cmd/containerd-shim-wpar-v1 ./cmd/ctr) ;;
		amco) build_amco; pkgs=(./cmd/...) ;;
		topolvm) build_topolvm; pkgs=(./cmd/hypertopolvm) ;;
		csi-registrar) build_csi-registrar; pkgs=(./cmd/csi-node-driver-registrar) ;;
		buildah) build_buildah; pkgs=(./cmd/buildah) ;;
		esac
		licenses "$n" "${pkgs[@]}" >"$OUT/licenses/$n"
	)
	done_with "$n"
done
