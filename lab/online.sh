#!/usr/bin/env bash
#
# Runs the AIX machine on a Debian 13 computer in the network of a cluster, not
# on this one. The node has the name and the address of that computer. A small one
# is enough: one processor, 4 GB of memory and 30 GB of disk. AIX gets 2.5 GB of it;
# with 3 GB, QEMU filled the computer until it hung.
#
#   online.sh setup NAME@HOST     QEMU, these scripts, and what AIX may reach
#   online.sh up|down NAME@HOST   boot AIX, and let sh.sh here run commands in it
#
# First copy the disks hdisk0.qcow2 and spare1.qcow2 to ~/aix-vm there.
# ALLOW: the addresses that AIX may connect to, such as the nodes, the API server
# and the Services. SSH_OPTS: options for ssh.
set -euo pipefail
. "$(dirname "$0")/env.sh"
to=${2:?NAME@HOST}
on() { ssh ${SSH_OPTS:-} -o BatchMode=yes "$to" "$@"; }
env="NODE=$NODE AIXVM=\$HOME/aix-vm AIXVM_MEM=${AIXVM_MEM:-2560} AIXVM_TB=256 AGENT_READY=1 BOOT_TIMEOUT=2400"
case ${1:-} in
setup)
	(cd "$LAB/vm/agent" && CGO_ENABLED=0 GOOS=aix GOARCH=ppc64 go build -trimpath -ldflags '-s -w' -o "$STATE/vmagent" .)
	mkdir -p "$AIXVM/agent"
	[ -s "$AIXVM/agent/token" ] || (umask 077; head -c 32 /dev/urandom | od -An -tx1 | tr -d ' \n' >"$AIXVM/agent/token")
	COPYFILE_DISABLE=1 tar --format ustar -cf - -C "$LAB/.." lab -C "$STATE" vmagent -C "$AIXVM/agent" token |
		on 'mkdir -p -m 700 aix-vm/agent && tar -xf - && mv vmagent token aix-vm/agent/ && chmod 600 aix-vm/agent/token'
	# QEMU opens the connections of AIX, as this user. So the limit is on the user;
	# replies to ssh are connections that exist.
	on "sudo sh -s" <<-SH
	export DEBIAN_FRONTEND=noninteractive
	apt-get -qq update && apt-get -qq install -y --no-install-recommends qemu-system-ppc qemu-utils socat curl nftables >/dev/null 2>&1
	[ -f /swapfile ] || { fallocate -l 2G /swapfile; chmod 600 /swapfile; mkswap -q /swapfile; echo "/swapfile none swap sw 0 0" >>/etc/fstab; swapon -a; }
	cat >/etc/nftables.conf <<-NFT
	flush ruleset
	table inet aixshift {
		chain out {
			type filter hook output priority 0;
			meta skuid ${to%@*} oifname != "lo" ct state new ip daddr != { ${ALLOW:?} } reject
			meta skuid ${to%@*} oifname != "lo" meta nfproto ipv6 reject
		}
	}
	NFT
	systemctl -q enable nftables && systemctl restart nftables
	SH
	;;
up)
	ip=$(on "ip -4 route get 1.1.1.1 | sed -n 's/.* src \([0-9.]*\).*/\1/p'")
	on "$env NODE_IP=$ip lab/vm/up.sh"
	pkill -f "ssh.*-L 127.0.0.1:17070:127.0.0.1:17070.*$to" || true
	ssh ${SSH_OPTS:-} -o BatchMode=yes -o ExitOnForwardFailure=yes -o ServerAliveInterval=20 -f -N -L 127.0.0.1:17070:127.0.0.1:17070 "$to"
	try 20 curl -s -o /dev/null -m 4 http://127.0.0.1:17070/ || die "no connection to AIX"
	echo "AIX is $NODE, $ip"
	;;
down)
	on "$env lab/vm/down.sh"
	pkill -f "ssh.*-L 127.0.0.1:17070:127.0.0.1:17070.*$to" || true
	;;
*) sed -n '3,13p' "$0"; exit 2 ;;
esac
