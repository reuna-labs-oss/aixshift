#!/usr/bin/env bash
#
# The cluster that the AIX VM joins, in one container of Docker.
#
#   cluster.sh up kind         Kubernetes 1.36, for the 5.0 kubelet
#   cluster.sh up microshift   MicroShift 4.20 built from OKD, for the 4.20 kubelet:
#                              OpenShift's API server with SCC admission, its
#                              DNS, router and service CA
#   cluster.sh down
#
# STEPS="amco topolvm" cluster.sh up ... repeats only these steps.
#
# Neither has the OpenShift operators. What AMCO reads of them is put there by
# hand: the types and the objects that the MCO and the config operator own, and
# with kind also SCCs (as a type only), DNS and the service CA.
set -euo pipefail
. "$(dirname "$0")/env.sh"
KIND_IMAGE=${KIND_IMAGE:-kindest/node:v1.36.4}
MICROSHIFT_IMAGE=${MICROSHIFT_IMAGE:-ghcr.io/microshift-io/microshift:4.20.0_g153ff0ca9_4.20.0_okd_scos.16}
# Where the types come from: the OpenShift API that machine-config-operator-aix is built with
API_REV=${API_REV:-6cace88a52c909de118c431df6dd50018c8a4178}
OC_VERSION=${OC_VERSION:-stable-4.20}

tools() {
	need docker kubectl helm curl openssl go
	[ -x "$STATE/bin/oc" ] || {
		local os arch=''
		os=$(uname -s | sed 's/Darwin/mac/; s/Linux/linux/')
		[ "$(uname -m)" = x86_64 ] || arch=-arm64
		[ "$os$arch" != linux-arm64 ] || os=linux
		curl -fsSL "https://mirror.openshift.com/pub/openshift-v4/clients/ocp/$OC_VERSION/openshift-client-$os$arch.tar.gz" | tar -xzf - -C "$STATE/bin" oc
	}
	[ -x "$STATE/bin/crane" ] || GOBIN=$STATE/bin go install github.com/google/go-containerregistry/cmd/crane@v0.20.6
}

network() {
	docker network inspect aixshift-lab >/dev/null 2>&1 || docker network create --subnet $NET.0/24 --gateway $NET.1 aixshift-lab >/dev/null
	# The node has the address $NODE_IP for the cluster too: this container has it,
	# and passes the ports of the kubelet and the test app on to the VM.
	docker run -d --name $CP-node --network aixshift-lab --ip $NODE_IP --add-host host.docker.internal:host-gateway --entrypoint sh alpine/socat -c \
		'for p in 10250:11250 9080:11908; do socat TCP-LISTEN:${p%:*},fork,reuseaddr TCP:host.docker.internal:${p#*:} & done; wait' >/dev/null
}

up_kind() {
	need kind
	cat >"$STATE/kind.yaml" <<-YAML
	kind: Cluster
	apiVersion: kind.x-k8s.io/v1alpha4
	name: $CP
	networking: {serviceSubnet: 172.30.0.0/16, podSubnet: 10.128.0.0/14, apiServerAddress: 127.0.0.1, apiServerPort: 16443}
	nodes:
	- role: control-plane
	  image: $KIND_IMAGE
	  extraPortMappings:
	  - {containerPort: 31443, hostPort: 31443, listenAddress: 127.0.0.1}
	  - {containerPort: 31500, hostPort: 31500, listenAddress: 127.0.0.1}
	YAML
	KIND_EXPERIMENTAL_DOCKER_NETWORK=aixshift-lab kind create cluster --config "$STATE/kind.yaml" --kubeconfig "$KUBECONFIG" --wait 120s
	kubectl label node --all node-role.kubernetes.io/master= >/dev/null
	docker exec "$C" cat /etc/kubernetes/pki/ca.crt >"$STATE/root-ca.crt"
	cp "$STATE/root-ca.crt" "$STATE/kubelet-ca.crt"
	openssl req -x509 -newkey rsa:2048 -nodes -days 30 -subj /CN=service-ca -keyout "$STATE/service-ca.key" -out "$STATE/service-ca.crt" 2>/dev/null
	kubectl apply -f - <<-YAML
	apiVersion: apiextensions.k8s.io/v1
	kind: CustomResourceDefinition
	metadata: {name: securitycontextconstraints.security.openshift.io}
	spec:
	  group: security.openshift.io
	  scope: Cluster
	  names: {kind: SecurityContextConstraints, plural: securitycontextconstraints, singular: securitycontextconstraints}
	  versions: [{name: v1, served: true, storage: true, schema: {openAPIV3Schema: {type: object, x-kubernetes-preserve-unknown-fields: true}}}]
	---
	apiVersion: v1
	kind: Namespace
	metadata: {name: openshift-dns}
	---
	apiVersion: v1
	kind: Service
	metadata: {name: dns-default, namespace: openshift-dns}
	spec: {clusterIP: $DNS_IP, ports: [{name: dns, port: 53, protocol: UDP, targetPort: 53}, {name: dns-tcp, port: 53, protocol: TCP, targetPort: 53}]}
	YAML
	try 90 kubectl -n kube-system rollout status deploy/coredns --timeout=80s
	kubectl apply -f - <<-YAML
	apiVersion: discovery.k8s.io/v1
	kind: EndpointSlice
	metadata: {name: dns-default-1, namespace: openshift-dns, labels: {kubernetes.io/service-name: dns-default}}
	addressType: IPv4
	ports: [{name: dns, port: 53, protocol: UDP}, {name: dns-tcp, port: 53, protocol: TCP}]
	endpoints: [$(kubectl -n kube-system get endpointslice -l k8s-app=kube-dns -o jsonpath='{range .items[0].endpoints[*]}{"{addresses: ["}{.addresses[0]}{"], conditions: {ready: true}}, "}{end}')]
	YAML
}

up_microshift() {
	# Without the TopoLVM that it brings along: it is older and has no AIX nodes.
	docker run -d --name $CP --hostname $CP --privileged --cgroupns=private --tmpfs /run --tmpfs /tmp \
		--tmpfs /usr/lib/microshift/manifests.d/001-microshift-topolvm \
		--network aixshift-lab --ip $CP_IP --add-host "$NODE:$NODE_IP" \
		-p 127.0.0.1:16443:6443 -p 127.0.0.1:31443:31443 -p 127.0.0.1:31500:31500 \
		"$MICROSHIFT_IMAGE" >/dev/null
	local d=/var/lib/microshift
	try 300 docker exec $CP test -s $d/resources/kubeadmin/kubeconfig || die "MicroShift did not start"
	docker exec $CP cat $d/resources/kubeadmin/kubeconfig | sed 's,https://localhost:6443,https://localhost:16443,' >"$KUBECONFIG"
	try 120 kubectl get --raw /readyz >/dev/null
	# The certificate for the address that AIX uses is of a CA of its own.
	docker exec $CP cat $d/certs/ca-bundle/service-account-token-ca.crt $d/certs/kube-apiserver-external-signer/ca.crt >"$STATE/root-ca.crt"
	docker exec $CP cat $d/certs/ca-bundle/kubelet-ca.crt >"$STATE/kubelet-ca.crt"
	linux_node() { [ -n "$(kubectl get nodes -o name)" ]; }
	try 300 linux_node
	kubectl wait --for=condition=Ready node --all --timeout=300s
	try 300 kubectl -n openshift-dns rollout status ds/dns-default --timeout=60s
}

# What the operators of OpenShift would have put there
openshift_objects() {
	local f base=https://raw.githubusercontent.com/openshift/api/$API_REV root kubelet
	for f in config/v1/zz_generated.crd-manifests/0000_10_config-operator_01_{apiservers-Default,imagedigestmirrorsets,images,imagetagmirrorsets,infrastructures-Default,networks-Default}.crd.yaml \
		machineconfiguration/v1/zz_generated.crd-manifests/0000_80_machine-config_01_{containerruntimeconfigs,controllerconfigs,kubeletconfigs}-Default.crd.yaml; do
		mkdir -p "$STATE/crd-$API_REV"
		[ -s "$STATE/crd-$API_REV/${f##*/}" ] || curl -fsSL -o "$STATE/crd-$API_REV/${f##*/}" "$base/$f"
		kubectl apply --server-side -f "$STATE/crd-$API_REV/${f##*/}"
	done
	kubectl wait --for condition=established --timeout=60s crd/controllerconfigs.machineconfiguration.openshift.io crd/infrastructures.config.openshift.io >/dev/null
	root=$(base64 <"$STATE/root-ca.crt" | tr -d '\n') kubelet=$(base64 <"$STATE/kubelet-ca.crt" | tr -d '\n')
	local infra='{"apiServerInternalURI": "https://'$CP_IP':6443", "apiServerURL": "https://'$CP_IP':6443", "infrastructureName": "lab", "infrastructureTopology": "SingleReplica", "controlPlaneTopology": "SingleReplica", "platform": "None"}'
	kubectl create namespace openshift-config --dry-run=client -o yaml | kubectl apply -f -
	kubectl apply -f - <<-YAML
	apiVersion: config.openshift.io/v1
	kind: APIServer
	metadata: {name: cluster}
	spec: {}
	---
	apiVersion: config.openshift.io/v1
	kind: Image
	metadata: {name: cluster}
	spec: {registrySources: {insecureRegistries: ["$REGISTRY"]}}
	---
	apiVersion: config.openshift.io/v1
	kind: Infrastructure
	metadata: {name: cluster}
	spec: {platformSpec: {type: None}}
	---
	apiVersion: config.openshift.io/v1
	kind: Network
	metadata: {name: cluster}
	spec: {clusterNetwork: [{cidr: $PODS, hostPrefix: 24}], serviceNetwork: [$SERVICES], networkType: OVNKubernetes}
	---
	apiVersion: v1
	kind: Secret
	metadata: {name: pull-secret, namespace: openshift-config}
	type: kubernetes.io/dockerconfigjson
	stringData: {.dockerconfigjson: '{"auths":{"registry.invalid":{"auth":"dGVzdDp0ZXN0"}}}'}
	---
	apiVersion: machineconfiguration.openshift.io/v1
	kind: ControllerConfig
	metadata: {name: machine-config-controller}
	spec:
	  clusterDNSIP: $DNS_IP
	  kubeAPIServerServingCAData: $kubelet
	  rootCAData: $root
	  additionalTrustBundle: $root
	  cloudProviderCAData: $root
	  cloudProviderConfig: ""
	  internalRegistryPullSecret: null
	  images: {}
	  baseOSContainerImage: ""
	  baseOSExtensionsContainerImage: ""
	  osImageURL: ""
	  releaseImage: ""
	  ipFamilies: IPv4
	  proxy: {}
	  network: {mtuMigration: {network: {from: 1400, to: 1400}, machine: {from: 1500, to: 1500}}}
	  infra: {apiVersion: config.openshift.io/v1, kind: Infrastructure, metadata: {name: cluster}, spec: {platformSpec: {type: None}}, status: $infra}
	  dns: {apiVersion: config.openshift.io/v1, kind: DNS, metadata: {name: cluster}, spec: {baseDomain: lab.test}}
	YAML
	kubectl patch infrastructure cluster --subresource=status --type merge -p "{\"status\": $infra}"
}

# load ARCHIVE NAME: the image from an OCI archive of build.sh into the cluster's node
load() {
	docker cp -qL "$1" "$C:/var/tmp/image.tar"
	if [ "$CLUSTER" = kind ]; then
		docker exec "$C" ctr -n k8s.io images import --local "/var/tmp/image.tar"
	else
		docker exec "$C" skopeo copy -q "oci-archive:/var/tmp/image.tar" "containers-storage:$2"
	fi
	docker exec "$C" rm /var/tmp/image.tar
}

amco() {
	local archive image
	archive=$(ls "$DIST"/aixshift-*-amco-image.tar) || die "no AMCO image in $DIST"
	image=$(sed -n 's/^ *image: *//p' "$DIST/cluster/manifests/04-deployment.yaml" | head -1)
	load "$archive" "$image"
	kubectl apply -f "$DIST/cluster/manifests/00-namespace.yaml" -f "$DIST/cluster/manifests/01-crd.yaml"
	kubectl wait --for condition=established --timeout=60s crd/aixconfigpools.amco.reuna-labs.io
	if [ "$CLUSTER" = kind ]; then # no service CA, which makes these two
		local n=aix-service-gateway.aix-machine-config-operator.svc
		openssl req -newkey rsa:2048 -nodes -subj "/CN=$n" -keyout "$STATE/gw.key" -out "$STATE/gw.csr" 2>/dev/null
		openssl x509 -req -in "$STATE/gw.csr" -CA "$STATE/service-ca.crt" -CAkey "$STATE/service-ca.key" -CAcreateserial -days 30 -extfile <(echo "subjectAltName=DNS:$n") -out "$STATE/gw.crt" 2>/dev/null
		kubectl -n aix-machine-config-operator create secret tls aix-service-gateway-tls --cert "$STATE/gw.crt" --key "$STATE/gw.key"
		kubectl -n aix-machine-config-operator create configmap openshift-service-ca.crt --from-file=service-ca.crt="$STATE/service-ca.crt"
	fi
	kubectl apply -f "$DIST/cluster/manifests"
	# The port that the VM can reach
	kubectl -n aix-machine-config-operator patch service aix-service-gateway --type json -p '[{"op":"add","path":"/spec/ports/0/nodePort","value":31443}]'
	try 150 kubectl -n aix-machine-config-operator rollout status deploy/aix-machine-config-operator --timeout=60s
	try 150 kubectl -n aix-machine-config-operator rollout status deploy/aix-service-gateway --timeout=60s
	rendered() { [ -n "$(kubectl get aixconfigpool aix -o jsonpath='{.status.renderedConfig}')" ]; }
	try 60 rendered || { kubectl get aixconfigpool aix -o yaml; die "the pool has no rendered configuration"; }
	kubectl -n aix-machine-config-operator patch configmap aix-instances --type merge -p '{"data":{"'"$NODE"'":"'$NODE_IP'"}}'
}

# A registry with the test app, an image for aix/ppc64
registry() {
	kubectl apply -f "$LAB/cluster/registry.yaml"
	try 150 kubectl -n lab-registry rollout status deploy/registry --timeout=60s
	try 30 curl -sf -m 3 http://127.0.0.1:31500/v2/ >/dev/null || die "the registry does not answer on its NodePort"
	local r=127.0.0.1:31500/test/app:aix d=$STATE/app
	mkdir -p "$d/app"
	(cd "$LAB/app" && CGO_ENABLED=0 GOOS=aix GOARCH=ppc64 go build -trimpath -ldflags '-s -w' -o "$d/app/server" .)
	COPYFILE_DISABLE=1 tar --format ustar -cf "$d/layer.tar" -C "$d" app
	crane append --insecure -f "$d/layer.tar" -t $r --platform aix/ppc64
	crane mutate --insecure $r --set-platform aix/ppc64 --entrypoint /app/server -t $r
}

# The side of TopoLVM that runs on Linux, with the image that its project released.
# MicroShift has the type LogicalVolume already, for its own storage.
topolvm() {
	kubectl create namespace topolvm-system --dry-run=client -o yaml | kubectl apply -f -
	kubectl label namespace topolvm-system topolvm.io/webhook=ignore --overwrite
	local n=topolvm-controller.topolvm-system.svc
	openssl req -x509 -newkey rsa:2048 -nodes -days 30 -subj "/CN=$n" -addext "subjectAltName=DNS:$n" -keyout "$STATE/wh.key" -out "$STATE/wh.crt" 2>/dev/null
	kubectl -n topolvm-system create secret tls topolvm-mutatingwebhook --cert "$STATE/wh.crt" --key "$STATE/wh.key" --dry-run=client -o yaml | kubectl apply -f -
	[ "$CLUSTER" = kind ] || oc adm policy add-scc-to-user nonroot-v2 -z topolvm-controller -n topolvm-system
	helm template topolvm "$DIST/cluster/topolvm-chart" -n topolvm-system -f "$LAB/cluster/topolvm-values.yaml" \
		--set webhook.caBundle="$(base64 <"$STATE/wh.crt" | tr -d '\n')" | kubectl apply -n topolvm-system --server-side --force-conflicts -f -
	try 180 kubectl -n topolvm-system rollout status deploy/topolvm-controller --timeout=60s
}

# step NAME: one of the functions above, with its output in a file
step() {
	say "$1"
	STEP=$1
	"$1" >"$STATE/$1.log" 2>&1
	STEP=
}
exec 3>&2 # a step that fails leaves stderr pointing at its log
failed() { [ -z "${STEP:-}" ] || { tail -20 "$STATE/$STEP.log"; echo "$STEP failed; all output: $STATE/$STEP.log"; } >&3; }
trap failed EXIT

case ${1:-} in
up)
	case ${2:-} in kind | microshift) ;; *) die "usage: cluster.sh up kind|microshift" ;; esac
	[ -d "$DIST/cluster/manifests" ] || die "nothing in $DIST; run build.sh first"
	if [ -z "${STEPS:-}" ]; then
		[ -z "$CLUSTER" ] || die "there is a cluster already ($CLUSTER); first: cluster.sh down"
		STEPS="tools network up_$2 openshift_objects amco registry topolvm"
	fi
	CLUSTER=$2
	echo "$CLUSTER" >"$STATE/cluster"
	if [ "$CLUSTER" = kind ]; then
		C=$CP-control-plane SERVICES=172.30.0.0/16 PODS=10.128.0.0/14 DNS_IP=172.30.0.53
	else
		C=$CP SERVICES=10.43.0.0/16 PODS=10.42.0.0/16 DNS_IP=10.43.0.10
	fi
	for s in $STEPS; do step "$s"; done
	say "cluster is up: export KUBECONFIG=$KUBECONFIG"
	kubectl get nodes
	;;
down)
	docker rm -fv $CP-node $CP >/dev/null 2>&1 || true
	[ "$CLUSTER" != kind ] || kind delete cluster --name $CP
	docker network rm aixshift-lab >/dev/null 2>&1 || true
	rm -f "$STATE/cluster" "$KUBECONFIG"
	;;
*)
	sed -n '3,17p' "$0"
	exit 2
	;;
esac
