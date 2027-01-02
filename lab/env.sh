# Settings of the lab. Override them in the environment.
LAB=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
DIST=${DIST:-$LAB/../dist}              # what build.sh made, or an unpacked release
STATE=${STATE:-$HOME/.cache/aixshift-lab} # kubeconfigs, generated files, tools
AIXVM=${AIXVM:-$HOME/aix-vm}            # disk images, sockets and logs of the AIX VM

NODE=${NODE:-aixprod01}                 # the AIX node. It gets its name from here.
NET=172.31.77                           # of the Docker network
VM_IP=$NET.15                           # of AIX, on the private link to QEMU
NODE_IP=${NODE_IP:-$VM_IP}              # of the node, for the cluster; see online.sh
CP_IP=$NET.2                            # the control plane
CP=aixshift-lab                         # its container
REGISTRY=$CP_IP:31500                   # in the cluster; 127.0.0.1:31500 from here
# Ports of this computer, all on 127.0.0.1:
#   16443 API, 31443 service gateway, 31500 registry  -> the cluster
#   17070 agent, 11250 kubelet, 11908 test app        -> the AIX VM

export KUBECONFIG=$STATE/kubeconfig     # never the one of your real clusters
export PATH=$STATE/bin:$PATH
mkdir -p "$STATE/bin"
CLUSTER=$(cat "$STATE/cluster" 2>/dev/null || true) # kind, microshift or gke
[ "$CLUSTER" != gke ] || REGISTRY=127.0.0.1:31500 # only a name: gke.sh brings the image

say() { printf '\n== %s\n' "$*"; }
die() { echo "$*" >&2; exit 1; }
need() { for c in "$@"; do command -v "$c" >/dev/null || die "missing: $c"; done; }
command -v timeout >/dev/null || timeout() { shift; "$@"; } # macOS has none of its own
# try SECONDS COMMAND...: repeat it until it succeeds.
try() {
	local end=$((SECONDS + $1))
	shift
	until "$@"; do [ $SECONDS -lt $end ] || return 1; sleep 2; done
}
