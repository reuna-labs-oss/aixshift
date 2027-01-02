#!/usr/bin/env bash
#
# Checks an AIX node that node.sh has joined. Prints one line per check, and
# ends with 1 if one failed.
#
#   test.sh           everything but the next
#   test.sh reboot    restart AIX, and see that all comes back
#
# It makes the namespaces lab and lab-other, and deletes them in the end
# unless KEEP=1.
set -uo pipefail
. "$(dirname "$0")/env.sh"
[ -n "$CLUSTER" ] || die "no cluster; first: cluster.sh up"
LOG=$STATE/test.log
fails=0 passes=0
[ "$CLUSTER" = gke ] && slow=4 || slow=1 # the small VM of online.sh takes its time
[ "${1:-}" = reboot ] || : >"$LOG"
k() { kubectl -n lab "$@"; }
ok() { passes=$((passes + 1)); printf 'ok    %s\n' "$1"; }
bad() { fails=$((fails + 1)); printf 'FAIL  %s\n' "$1"; [ -z "${2:-}" ] || printf '%s\n' "$2" | head -5 | cut -c1-300 | sed 's/^/        /'; }
# t NAME COMMAND...: the command must succeed
t() { local n=$1 o; shift; echo "## $n: $*" >>"$LOG"; if o=$("$@" 2>&1); then ok "$n"; else bad "$n" "$o"; fi; echo "$o" >>"$LOG"; }
# has NAME TEXT COMMAND...: and its output must contain TEXT
has() { local n=$1 w=$2 o; shift 2; echo "## $n: $*" >>"$LOG"; o=$("$@" 2>&1); echo "$o" >>"$LOG"; case $o in *"$w"*) ok "$n" ;; *) bad "$n" "no '$w' in: $o" ;; esac; }
# refused NAME TEXT [OPTION...]: the API server must refuse the Pod on stdin, and say TEXT
refused() {
	local o rc=0
	o=$(kubectl -n lab-other "${@:3}" apply -f - 2>&1) || rc=$?
	echo "## refused $1: $o" >>"$LOG"
	case $rc:$o in 0:*) bad "refused: $1" "accepted: $o" ;; *"$2"*) ok "refused: $1" ;; *) bad "refused: $1" "$o" ;; esac
}
app() { k exec probe -- curl -s -m 15 "http://app.lab.svc.cluster.local/$1"; }

if [ "${1:-}" = reboot ]; then
	id=$(kubectl get node "$NODE" -o jsonpath='{.status.nodeInfo.bootID}')
	k exec deploy/db -- /usr/bin/sh -c 'echo before >/data/reboot; sync' || die "first: KEEP=1 test.sh"
	echo 'sync; nohup shutdown -Fr >/dev/null 2>&1 &' >"$STATE/reboot.sh"
	from=$(wc -c <"$AIXVM/console.log")
	"$LAB/vm/sh.sh" -t 30 "$STATE/reboot.sh"
	booted() { tail -c +$((from + 1)) "$AIXVM/console.log" | LC_ALL=C grep -aq 'Console login:'; }
	try 900 booted || die "AIX did not boot"
	"$LAB/vm/up.sh"
	t "node is Ready again" try 300 kubectl wait --for=condition=Ready "node/$NODE" --timeout=10s
	t "app runs again" try 240 k rollout status deploy/app --timeout=30s
	t "db runs again" try 240 k rollout status deploy/db --timeout=30s
	has "volume kept its data" before k exec deploy/db -- /usr/bin/cat /data/reboot
	t "Service reaches the app" try 90 app ''
	echo "$passes passed, $fails failed"
	[ $fails = 0 ]
	exit
fi

say "node"
t "node is Ready" kubectl wait --for=condition=Ready "node/$NODE" --timeout=60s
has "AMCO approved its certificates" AMCOApproved kubectl get csr -o jsonpath='{.items[*].status.conditions[*].reason}'
has "role and taint" 'aix NoSchedule' kubectl get node "$NODE" -o jsonpath='{.spec.taints[?(@.key=="os")].value} {.spec.taints[?(@.key=="os")].effect}'
updated() { kubectl get aixconfigpool aix -o jsonpath='{.status.conditions[?(@.type=="Updated")].status} {.status.machineCount} {.status.updatedMachineCount}' | grep -qx 'True 1 1'; }
t "pool is Updated" try 120 updated

say "application"
kubectl create namespace lab >/dev/null 2>&1
kubectl create namespace lab-other >/dev/null 2>&1
k create serviceaccount app >/dev/null 2>&1
kubectl -n lab-other create serviceaccount app >/dev/null 2>&1
uid=1000680000
if [ "$CLUSTER" = microshift ]; then # the real SCC admission picks the uid
	for n in lab lab-other; do oc adm policy add-scc-to-user aix-restricted -z app -n $n >/dev/null; done
	ranged() { [ -n "$(kubectl get namespace lab -o jsonpath='{.metadata.annotations.openshift\.io/sa\.scc\.uid-range}')" ]; }
	t "namespace has a uid range" try 30 ranged
	uid=$(kubectl get namespace lab -o jsonpath='{.metadata.annotations.openshift\.io/sa\.scc\.uid-range}' | cut -d/ -f1)
fi
[ "$CLUSTER" = microshift ] && user= || user="runAsUser: $uid, fsGroup: $uid, "
sed "s#@IMAGE@#$REGISTRY/test/app:aix#; s#@USER@#$user#; s#@GID@#$uid#" "$LAB/cluster/app.yaml" | k apply -f - >>"$LOG" 2>&1
t "Deployment" k rollout status deploy/app --timeout=240s
t "Linux Pod" k wait pod/probe --for=condition=Ready --timeout=120s
has "env from ConfigMap and field, uid of the namespace" "uid $uid" k logs deploy/app
has "Service, from a Linux Pod" "hello from AIX $NODE" try 60 app ''
has "DNS, from AIX" "[" app 'lookup?h=app.lab.svc.cluster.local'
svc=$(kubectl -n lab-registry get service registry -o jsonpath='{.spec.clusterIP}')
t "ClusterIP Service, from AIX" try 60 sh -c "kubectl -n lab exec probe -- curl -sf -m 15 'http://app.lab.svc.cluster.local/fetch?u=http://$svc:5000/v2/_catalog' | grep test/app"
t "Service name, from AIX" try 30 sh -c "kubectl -n lab exec probe -- curl -sf -m 15 'http://app.lab.svc.cluster.local/fetch?u=http://registry.lab-registry.svc.cluster.local:5000/v2/_catalog' | grep test/app"
if [ "$CLUSTER" = microshift ]; then
	oc -n lab expose service app --hostname=app.lab.test >>"$LOG" 2>&1
	router=$(kubectl -n openshift-ingress get service router-internal-default -o jsonpath='{.spec.clusterIP}')
	t "Route, through OpenShift's router" try 60 sh -c "kubectl -n lab exec probe -- curl -sf -m 10 -H 'Host: app.lab.test' http://$router/ | grep 'hello from AIX'"
fi

say "kubectl"
has "exec" "uid=$uid" k exec deploy/app -- /usr/bin/id
has "exec -i" piped sh -c 'echo piped | kubectl -n lab exec -i deploy/app -- /usr/bin/cat'
has "exec returns the exit code" "code 7" k exec deploy/app -- /usr/bin/sh -c 'exit 7'
# A command that ends at once must not lose its output, or hang.
many() { local i n=0; for i in $(seq 1 25); do [ "$(timeout 20 kubectl -n lab exec deploy/app -- /usr/bin/echo "$i")" = "$i" ] && n=$((n + 1)); done; echo "$n of 25"; }
has "25 short commands in a row" "25 of 25" many
k logs -f --tail=1 deploy/app >"$STATE/follow" 2>&1 &
p=$!
sleep 3; app follow-me >/dev/null; sleep 4; kill $p; wait $p 2>/dev/null
has "logs -f" follow-me cat "$STATE/follow"
k port-forward deploy/app 19080:9080 >/dev/null 2>&1 &
p=$!
sleep 4
has "port-forward" "hello from AIX" curl -s -m 8 http://127.0.0.1:19080/
kill $p; wait $p 2>/dev/null
pod=$(k get pod -l app=app -o jsonpath='{.items[0].metadata.name}')
k cp "$LAB/env.sh" "$pod:/data/copied" >>"$LOG" 2>&1
has "cp" NODE_IP k exec deploy/app -- /usr/bin/cat /data/copied
has "metrics" "pod=\"$pod\"" kubectl get --raw "/api/v1/nodes/$NODE/proxy/metrics/resource"

say "what must be refused"
pod() { # NAME CLASS POD-FIELDS CONTAINER-FIELDS
	cat <<-YAML
	apiVersion: v1
	kind: Pod
	metadata: {name: $1}
	spec: {serviceAccountName: app, runtimeClassName: $2, automountServiceAccountToken: false, restartPolicy: Never, securityContext: {$user runAsGroup: $uid}$3, containers: [{name: c, image: "$REGISTRY/test/app:aix", command: [/usr/bin/sleep, "3000"]$4}]}
	YAML
}
refused "limits with aix-host" limits < <(pod limits aix-host ', hostNetwork: true' ', resources: {limits: {cpu: 500m, memory: 256Mi}}')
refused "root" "non-zero uid" < <(pod root aix-host ', hostNetwork: true' ', securityContext: {runAsUser: 0}')
refused "privileged" rivileged < <(pod priv aix-host ', hostNetwork: true' ', securityContext: {privileged: true}')
# The SCC does this, or else the Pod Security level of the namespace; not our policy.
# Not for an administrator, who may use every SCC. So be a user of the project, and
# see that the same Pod is accepted without the hostPath.
if [ "$CLUSTER" = microshift ]; then
	kubectl -n lab-other create rolebinding dev --clusterrole=edit --user=dev >>"$LOG" 2>&1
	dev=(--as=dev --as-group=system:authenticated)
	has "a user of the project may use aix-restricted" "openshift.io/scc: aix-restricted" kubectl -n lab-other "${dev[@]}" create --dry-run=server -o yaml -f <(pod plain aix-host ', hostNetwork: true' '')
	refused "hostPath" "hostPath volumes are not allowed" "${dev[@]}" < <(pod hostpath aix-host ', hostNetwork: true, volumes: [{name: h, hostPath: {path: /etc}}]' ', volumeMounts: [{name: h, mountPath: /h}]')
fi
refused "aix-host without the host network" ostNetwork < <(pod nonet aix-host '' '')

say "configuration"
cfg() { kubectl get --raw "/api/v1/nodes/$NODE/proxy/configz" | grep -q '"maxPods":47'; }
kubectl apply -f - >>"$LOG" 2>&1 <<'YAML'
apiVersion: machineconfiguration.openshift.io/v1
kind: KubeletConfig
metadata: {name: lab}
spec:
  machineConfigPoolSelector: {matchLabels: {pools.amco.reuna-labs.io/aix: ""}}
  kubeletConfig: {maxPods: 47}
YAML
t "KubeletConfig reaches the kubelet" try 180 cfg
t "pool is Updated again" try 120 updated
kubectl delete kubeletconfig lab >>"$LOG" 2>&1
t "app survived it" k rollout status deploy/app --timeout=$((slow * 120))s

if [ "$CLUSTER" != gke ]; then # see gke.sh
say "storage"
has "TopoLVM is registered" topolvm.io try 60 kubectl get csinode "$NODE" -o jsonpath='{.spec.drivers[*].name}'
sed "s#@IMAGE@#$REGISTRY/test/app:aix#; s#@USER@#$user#; s#@GID@#$uid#" "$LAB/cluster/db.yaml" | k apply -f - >>"$LOG" 2>&1
t "Pod with a volume" k rollout status deploy/db --timeout=180s
t "write" k exec deploy/db -- /usr/bin/sh -c 'echo kept >/data/f'
k delete pod -l app=db >>"$LOG" 2>&1
t "new Pod" k rollout status deploy/db --timeout=180s
has "has the data" kept k exec deploy/db -- /usr/bin/cat /data/f
k patch pvc data -p '{"spec":{"resources":{"requests":{"storage":"512Mi"}}}}' >>"$LOG" 2>&1
grown() { [ "$(k get pvc data -o jsonpath='{.status.capacity.storage}')" = 512Mi ] && k exec deploy/db -- /usr/bin/df -m /data | awk 'END {exit !($2 >= 500)}'; }
t "grows while in use" try 180 grown
fi

say "WPAR"
pod wpar aix-wpar ', hostNetwork: true, dnsPolicy: ClusterFirstWithHostNet' ', resources: {limits: {cpu: 500m, memory: 256Mi}}' | k apply -f - >>"$LOG" 2>&1
t "Pod in a WPAR" k wait pod/wpar --for=condition=Ready --timeout=$((slow * 300))s
wpar() { [ "$(k exec wpar -- /usr/bin/uname -W)" -gt 0 ]; }
t "it is one" wpar
t "delete" k delete pod wpar --timeout=$((slow * 120))s

if [ "${KEEP:-}" != 1 ]; then
	say "clean up"
	t "delete the namespaces" kubectl delete namespace lab lab-other --timeout=180s
	gone() { [ -z "$(kubectl get logicalvolumes -o name)" ]; }
	t "volumes are gone" try 60 gone
fi
echo
echo "$passes passed, $fails failed; details: $LOG"
[ $fails = 0 ]
