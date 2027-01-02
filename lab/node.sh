#!/usr/bin/env bash
#
# The AIX node: joins the VM to the cluster of cluster.sh with what is in
# dist/, or removes it again.
#
#   node.sh join [4.20|5.0]    the kubelet; by default the one for the cluster
#   node.sh leave
set -euo pipefail
. "$(dirname "$0")/env.sh"
[ -n "$CLUSTER" ] || die "no cluster; first: cluster.sh up"
W=$STATE/node
mkdir -p "$W"

# on STEP [FILE...]: node/install.sh in the VM
on() {
	local step=$1
	shift
	printf 'STEP=%s\nNODE=%s\nNODE_IP=%s\nKUBELET=%s\nPROXY_ARGS="%s"\n' "$step" "$NODE" "$NODE_IP" "${KUBELET:-}" "${PROXY_ARGS:-}" >"$W/vars"
	say "$step"
	"$LAB/vm/sh.sh" -t 3000 "$LAB/node/install.sh" "$W/vars" "$@" || die "$step failed on the node"
}

case ${1:-} in
join)
	KUBELET=${2:-}
	[ -n "$KUBELET" ] || { [ "$CLUSTER" = microshift ] && KUBELET=4.20 || KUBELET=5.0; }
	"$DIST/cluster/hack/agent-kubeconfig.sh" >"$W/agent-kubeconfig"
	"$DIST/cluster/hack/node-bootstrap-kubeconfig.sh" >"$W/bootstrap-kubeconfig"
	"$DIST/cluster/hack/rendered-config.sh" aix >"$W/rendered.json"
	if [ "$CLUSTER" = gke ]; then PROXY_ARGS='-- --dns-service=kube-system/kube-dns'; else
	SERVER=https://$CP_IP:6443 "$DIST/cluster/hack/topolvm-node-kubeconfig.sh" >"$W/topolvm-kubeconfig"
	# MicroShift's service account tokens lack the CA for the address that AIX uses.
	for f in agent bootstrap topolvm; do
		sed -i.bak "s/certificate-authority-data:.*/certificate-authority-data: $(base64 <"$STATE/root-ca.crt" | tr -d '\n')/" "$W/$f-kubeconfig"
	done
	fi
	printf 'device-classes:\n  - name: aix\n    volume-group: myvg\n    spare-gb: 1\n    default: true\n' >"$W/lvmd.yaml"
	# SAME_FILES=1 uses the files that a former join left on the node.
	if [ -n "${SAME_FILES:-}" ]; then : >"$W/node.tar.gz"; else
		COPYFILE_DISABLE=1 tar --format ustar -cf - -C "$DIST/node" . | gzip -1 >"$W/node.tar.gz"
	fi
	on join "$W/node.tar.gz" "$W/agent-kubeconfig" "$W/bootstrap-kubeconfig" "$W/rendered.json"
	rm "$W/node.tar.gz"
	say "waiting for the node"
	try 180 kubectl wait --for=condition=Ready "node/$NODE" --timeout=10s 2>/dev/null || die "$NODE did not become Ready"
	on proxy
	if [ "$CLUSTER" = gke ]; then "$LAB/gke.sh" image; else
	on topolvm "$W/topolvm-kubeconfig" "$W/lvmd.yaml"
	fi
	on template # about 15 minutes, the first time
	rm -f "$W"/*kubeconfig "$W"/*.bak
	kubectl get nodes -o wide
	;;
leave)
	kubectl drain "$NODE" --ignore-daemonsets --delete-emptydir-data --force --timeout=120s || true
	kubectl delete node "$NODE" || true
	on leave
	;;
*)
	sed -n '3,7p' "$0"
	exit 2
	;;
esac
