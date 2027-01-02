#!/usr/bin/env bash
#
# After each boot of the VM, with root logged in on its console: connects its
# network card and starts the agent through which node.sh runs commands.
#
# The network is private (restrict=on). Out of it lead only the API server, the
# service gateway and the registry of the lab cluster; into it only ports on
# 127.0.0.1 of this computer (see env.sh), to the agent, the kubelet and the test app.
# With another NODE_IP (online.sh) AIX reaches what its host reaches, and has the
# address of the host as well, whose ports of the kubelet and the app lead to AIX.
. "$(dirname "$0")/common.sh"
set -e
need socat tar
mkdir -p agent
[ -s agent/token ] || (umask 077; head -c 32 /dev/urandom | od -An -tx1 | tr -d ' \n' >agent/token)
[ -n "${AGENT_READY:-}" ] || (cd "$LAB/vm/agent" && CGO_ENABLED=0 GOOS=aix GOARCH=ppc64 go build -trimpath -ldflags '-s -w' -o "$AIXVM/agent/vmagent" .)
cat >agent/start-agent.sh <<SH
mkdir -p /opt/aixshift-lab; chmod 700 /opt/aixshift-lab
cp vmagent token /opt/aixshift-lab/
ifconfig en0 $VM_IP netmask 255.255.255.0 up
nohup /opt/aixshift-lab/vmagent /opt/aixshift-lab/token >/tmp/vmagent.log 2>&1 &
SH
restrict=true
if [ "$NODE_IP" != "$VM_IP" ]; then # online: AIX has the address of its host too
	echo "ifconfig lo0 inet $NODE_IP netmask 255.255.255.255 alias; route add default $NET.1" >>agent/start-agent.sh
	restrict=false
fi
guest() { echo "{\"str\":\"tcp:$CP_IP:$1-cmd:$(command -v socat) STDIO TCP:127.0.0.1:$2\"}"; }
host() { echo "{\"str\":\"tcp:${3:-127.0.0.1}:$1-$VM_IP:$2\"}"; }
if [ $restrict = true ]; then
	in="$(host 17070 7070),$(host 11250 10250),$(host 11908 9080)" out="$(guest 6443 16443),$(guest 31443 31443),$(guest 31500 31500)"
else
	in="$(host 17070 7070),$(host 10250 10250 $NODE_IP),$(host 9080 9080 $NODE_IP)" out=
fi
qmp '{"execute":"netdev_add","arguments":{"type":"user","id":"un0","restrict":'$restrict',"net":"'$NET.0/24'","host":"'$NET.1'","dns":"'$NET.3'","dhcpstart":"'$NET.20'","hostfwd":['"$in"'],"guestfwd":['"$out"']}}' \
	'{"execute":"netdev_add","arguments":{"type":"hubport","id":"hp1","hubid":0,"netdev":"un0"}}' | grep error && exit 1
# The CD drive is the way in until the network works: a tar as the disc.
qmp '{"execute":"blockdev-open-tray","arguments":{"id":"cdrom","force":true}}' '{"execute":"blockdev-remove-medium","arguments":{"id":"cdrom"}}' >/dev/null
COPYFILE_DISABLE=1 tar --format ustar -cf transfer.tar -C agent start-agent.sh vmagent token
truncate -s $((($(size transfer.tar) / 1048576 + 2) * 1048576)) transfer.tar
qmp '{"execute":"blockdev-change-medium","arguments":{"id":"cdrom","filename":"'"$AIXVM"'/transfer.tar","format":"raw","read-only-mode":"read-only"}}' | grep error && exit 1
"$LAB/vm/say.sh" 'mkdir -p /tmp/a && cd /tmp/a && tar -xf /dev/rcd0 && sh ./start-agent.sh; cd /; rm -rf /tmp/a' 3 60 >/dev/null
try 40 curl -s -o /dev/null -m 4 http://127.0.0.1:17070/ || die "the agent does not answer; is root logged in on the console?"
echo "the VM is $VM_IP"
