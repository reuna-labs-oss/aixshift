#!/usr/bin/env bash
#
# AMCO in a GKE cluster that has OpenShift's Machine Config controller, for a
# node made with online.sh. Everything that it adds has the label owner=aixshift
# or is in a namespace of its own; `down` removes it all.
#
#   gke.sh up      AMCO, a registry, and the image of the test application
#   gke.sh image   put that image into containerd on the joined node
#   gke.sh down
#
# The kubeconfig is that of env.sh. POOL: the node pool for AMCO. AMCO_SRC: a
# checkout of aix-machine-config-operator, for its current admission policy.
#
# Unlike cluster.sh it changes no object that the cluster already has. So there
# is no SCC, no TopoLVM (its webhook would concern every PersistentVolumeClaim),
# and AIX does not pull from the registry: it has no TLS, and to allow that
# means changing the cluster's Image configuration.
set -euo pipefail
. "$(dirname "$0")/env.sh"
POOL=${POOL:-default-pool} NS=aix-machine-config-operator
M=$DIST/cluster/manifests POLICY=${AMCO_SRC:-$LAB/../../aix-machine-config-operator}/manifests/12-aix-pod-admission-policy.yaml
[ "$(cat "$STATE/cluster" 2>/dev/null)" = gke ] || die "$STATE/cluster does not say gke"
forward() { # NAMESPACE WHAT LOCAL:REMOTE
	kubectl -n "$1" port-forward "$2" "$3" >/dev/null 2>&1 &
	fwd=$!
	trap 'kill $fwd 2>/dev/null' EXIT
	try 30 curl -s -o /dev/null -m 3 "http://127.0.0.1:${3%:*}/v2/"
}
case ${1:-} in
up)
	need kubectl openssl crane go
	# The policy first, as a dry run, and ordinary Pods against it afterwards.
	kubectl apply --dry-run=server -f "$POLICY"
	kubectl apply -f - <<-YAML
	apiVersion: v1
	kind: Namespace
	metadata: {name: lab-registry, labels: {owner: aixshift}}
	---
	apiVersion: apps/v1
	kind: Deployment
	metadata: {name: registry, namespace: lab-registry}
	spec:
	  selector: {matchLabels: {app: registry}}
	  template:
	    metadata: {labels: {app: registry}}
	    spec:
	      nodeSelector: {cloud.google.com/gke-nodepool: $POOL}
	      containers:
	      - name: registry
	        image: docker.io/library/registry:2
	        ports: [{containerPort: 5000, hostPort: 5000, hostIP: 127.0.0.1}] # containerd needs no TLS there
	        resources: {requests: {cpu: 10m, memory: 64Mi}}
	---
	apiVersion: v1
	kind: Service
	metadata: {name: registry, namespace: lab-registry}
	spec: {selector: {app: registry}, ports: [{port: 5000}]}
	YAML
	kubectl -n lab-registry rollout status deploy/registry --timeout=120s
	forward lab-registry deploy/registry 31500:5000
	d=$STATE/gke
	rm -rf "$d"; mkdir -p "$d/oci" "$d/layer/app"
	tar -xf "$DIST"/aixshift-*-amco-image.tar -C "$d/oci"
	crane push --index --insecure "$d/oci" 127.0.0.1:31500/amco:lab
	(cd "$LAB/app" && CGO_ENABLED=0 GOOS=aix GOARCH=ppc64 go build -trimpath -ldflags '-s -w' -o "$d/layer/app/server" .)
	COPYFILE_DISABLE=1 tar --format ustar -cf "$d/layer.tar" -C "$d/layer" app
	crane append --insecure -f "$d/layer.tar" -t 127.0.0.1:31500/test/app:aix --platform aix/ppc64
	crane mutate --insecure 127.0.0.1:31500/test/app:aix --set-platform aix/ppc64 --entrypoint /app/server -t 127.0.0.1:31500/test/app:aix

	kubectl apply -f "$M/00-namespace.yaml" -f "$M/01-crd.yaml"
	kubectl wait --for condition=established --timeout=60s crd/aixconfigpools.amco.reuna-labs.io
	# No service CA here, which would make these two
	n=aix-service-gateway.$NS.svc
	openssl req -x509 -newkey rsa:2048 -nodes -days 30 -subj "/CN=lab service CA" -keyout "$d/ca.key" -out "$d/ca.crt" 2>/dev/null
	openssl req -newkey rsa:2048 -nodes -subj "/CN=$n" -keyout "$d/gw.key" -out "$d/gw.csr" 2>/dev/null
	openssl x509 -req -in "$d/gw.csr" -CA "$d/ca.crt" -CAkey "$d/ca.key" -CAcreateserial -days 30 -extfile <(echo "subjectAltName=DNS:$n") -out "$d/gw.crt" 2>/dev/null
	kubectl -n $NS create secret tls aix-service-gateway-tls --cert "$d/gw.crt" --key "$d/gw.key" --dry-run=client -o yaml | kubectl apply -f -
	kubectl -n $NS create configmap openshift-service-ca.crt --from-file=service-ca.crt="$d/ca.crt" --dry-run=client -o yaml | kubectl apply -f -
	# GKE admits system-cluster-critical outside kube-system only with a quota.
	kubectl apply -f - <<-YAML
	apiVersion: v1
	kind: ResourceQuota
	metadata: {name: critical-pods, namespace: $NS}
	spec: {hard: {pods: "10"}, scopeSelector: {matchExpressions: [{scopeName: PriorityClass, operator: In, values: [system-cluster-critical]}]}}
	YAML
	services=$(kubectl get --raw /apis/networking.k8s.io/v1/servicecidrs/kubernetes | python3 -I -c 'import json,sys; print(",".join(json.load(sys.stdin)["spec"]["cidrs"]))')
	for f in "$M"/*.yaml; do
		case $f in
		*/11-scc.yaml) ;;
		*/12-*) ;;
		*/07-*) ;; # the pull secret of the cluster: nothing here needs it on the node
		*) sed "s#^\( *image: \).*#\1127.0.0.1:5000/amco:lab#; s#node-role.kubernetes.io/master: \"\"#cloud.google.com/gke-nodepool: $POOL#; s#args: \[--v=2\]#args: [--v=2, --service-network=$services]#" "$f" | kubectl apply -f - ;;
		esac
	done
	# On a small VM it can take minutes to start a container. At the usual limit of
	# two the kubelet would start over each time.
	kubectl apply -f - <<-YAML
	apiVersion: machineconfiguration.openshift.io/v1
	kind: KubeletConfig
	metadata: {name: lab-slow-node}
	spec:
	  machineConfigPoolSelector: {matchLabels: {pools.amco.reuna-labs.io/aix: ""}}
	  kubeletConfig: {runtimeRequestTimeout: 15m}
	YAML
	# The policy is bound to the namespaces of the test only.
	kubectl create namespace lab --dry-run=client -o yaml | kubectl apply -f -
	kubectl create namespace lab-other --dry-run=client -o yaml | kubectl apply -f -
	kubectl label namespace lab lab-other owner=aixshift --overwrite
	sed '/^  validationActions/i\
\  matchResources: {namespaceSelector: {matchLabels: {owner: aixshift}}}
' "$POLICY" | kubectl apply -f -
	kubectl -n $NS patch configmap aix-instances --type merge -p '{"data":{"'"$NODE"'":"'"${NODE_IP:?}"'"}}'
	kubectl -n $NS rollout status deploy/aix-machine-config-operator --timeout=150s
	kubectl -n $NS rollout status deploy/aix-service-gateway --timeout=150s
	try 60 sh -c "kubectl get aixconfigpool aix -o jsonpath='{.status.renderedConfig}' | grep -q ." || die "nothing rendered: kubectl get aixconfigpool aix -o yaml"
	;;
image)
	forward lab-registry deploy/registry 31500:5000
	crane pull --insecure --platform aix/ppc64 127.0.0.1:31500/test/app:aix "$STATE/app.tar"
	cat >"$STATE/image.sh" <<-SH
	/opt/containerd/bin/ctr -n k8s.io images import --platform aix/ppc64 app.tar && /opt/containerd/bin/ctr -n k8s.io images ls -q
	SH
	"$LAB/vm/sh.sh" -t 200 "$STATE/image.sh" "$STATE/app.tar"
	;;
down)
	kubectl delete --ignore-not-found kubeletconfig lab lab-slow-node
	kubectl delete --ignore-not-found --timeout=120s namespace lab lab-other lab-registry
	for f in "$M"/1[0345]*.yaml "$POLICY" "$M"/0[1-9]*.yaml "$M"/00-namespace.yaml; do
		kubectl delete --ignore-not-found --timeout=120s -f "$f"
	done
	kubectl get nodes,csr
	;;
*) sed -n '3,18p' "$0"; exit 2 ;;
esac
