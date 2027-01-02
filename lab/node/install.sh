# On the AIX node: the steps of docs/joining-aix-nodes.md of AMCO, with the
# files of a release. Arguments are in ./vars.
. ./vars
FILES=$PWD
D=/data/aixshift
[ "$(hostname)" = "$NODE" ] || { chdev -l inet0 -a hostname="$NODE" >/dev/null; hostname "$NODE"; }
grep "[[:space:]]$NODE" /etc/hosts >/dev/null || echo "$NODE_IP $NODE" >>/etc/hosts
# The file systems of a new AIX are too small.
lsfs /data >/dev/null 2>&1 || { crfs -v jfs2 -g rootvg -m /data -A yes -a size=2G -a logname=INLINE >/dev/null; }
mount | grep " /data " >/dev/null || mount /data
room() { # room FILE-SYSTEM MB: grow it if less is free
	free=$(df -m "$1" | awk 'NR == 2 {print int($3)}')
	[ "$free" -ge "$2" ] || chfs -a size=+$(($2 - free))M "$1"
}
room /opt 450; room /var 3000; room /tmp 800; room /data 900
mkdir -p $D; cd $D || exit 1
case $STEP in
join)
	if [ -s "$FILES/node.tar.gz" ]; then
		rm -rf node; mkdir node; cd node
		gzip -dc "$FILES/node.tar.gz" | tar -xf - || exit 1
		rm "$FILES/node.tar.gz"
	else
		cd node || exit 1
	fi
	cp "$FILES"/agent-kubeconfig "$FILES"/bootstrap-kubeconfig "$FILES"/rendered.json . || exit 1
	chmod 600 *kubeconfig
	./install-containerd.sh -d ./containerd-aix || exit 1
	./install-agent.sh -b ./amco-agent -k ./agent-kubeconfig || exit 1
	/opt/amco/bin/amco-agent apply -f ./rendered.json --no-restart || exit 1
	stopsrc -s containerd; while lssrc -s containerd | grep -v inoperative | grep containerd >/dev/null; do sleep 1; done; startsrc -s containerd
	./install-kubelet.sh -b ./kubelet-$KUBELET -k ./bootstrap-kubeconfig -i "$NODE_IP" || exit 1
	;;
proxy) # needs the certificate that the kubelet gets when it joins
	cd node && ./install-service-proxy.sh $PROXY_ARGS || exit 1
	;;
template)
	# It takes long, and is good until the next update of AIX.
	lslpp -qLc bos.rte bos.mp64 2>/dev/null | cut -d: -f2,3 | cmp -s - /wpars/.template.level && exit 0
	cd node && ./build-wpar-template.sh -p rootvg:4G || exit 1
	;;
topolvm)
	lsvg myvg >/dev/null 2>&1 || mkvg -f -S -y myvg hdisk1 || exit 1
	cd node/topolvm && cp "$FILES/topolvm-kubeconfig" "$FILES/lvmd.yaml" . || exit 1
	./install-topolvm.sh -b hypertopolvm -r csi-node-driver-registrar -k topolvm-kubeconfig -c lvmd.yaml || exit 1
	;;
leave)
	cd node || exit 1
	lssrc -s topolvm-node >/dev/null 2>&1 && (cd topolvm; ./install-topolvm.sh -u)
	./install-service-proxy.sh -u; ./install-kubelet.sh -u; ./install-agent.sh -u; ./install-containerd.sh -u
	cd $D; rm -rf node
	lssrc -a | grep -E "containerd|kubelet|amco|aix-service|topolvm" && exit 1
	;;
esac
exit 0
