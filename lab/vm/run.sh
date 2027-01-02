#!/usr/bin/env bash
#
# Runs AIX 7.2 in QEMU, with an emulated POWER processor, until it is shut down.
#
#   run.sh disk                 the installed system
#   run.sh install ISO          boot the first AIX disc, to install on hdisk0.qcow2
#
# Files are in $AIXVM. Console: console.sock, log console.log. Control: qmp.sock.
# The network card is connected to nothing until net.sh runs.
# Pauses the VM below 4 GiB of free disk space and resumes it above 6.
#
# AIX crashes on a warm restart here (888 102 700 at LED 2071, in the virtio-scsi
# driver). So QEMU exits when AIX restarts, and this script starts it again.
set -uo pipefail
mode=${1:-disk} iso=${2:+$(cd "$(dirname "$2")" && pwd)/$(basename "$2")}
mkdir -p "${AIXVM:-$HOME/aix-vm}"
. "$(dirname "$0")/common.sh"
[ -f hdisk0.qcow2 ] || qemu-img create -q -f qcow2 hdisk0.qcow2 24G
# For TopoLVM
[ -f spare1.qcow2 ] || qemu-img create -q -f qcow2 spare1.qcow2 8G
# The CD must be on spapr-vscsi: on virtio-scsi AIX stops at LED 518.
cd_args=(-device spapr-vscsi,id=vscsi0)
if [ "$mode" = install ]; then
	[ -f "$iso" ] || die "usage: run.sh install ISO"
	cd_args+=(-drive "file=$iso,if=none,id=cd0,format=raw,readonly=on,media=cdrom" -device scsi-cd,bus=vscsi0.0,id=cdrom,drive=cd0,scsi-id=2)
	boot='boot cdrom: -s verbose'
else
	cd_args+=(-device scsi-cd,bus=vscsi0.0,id=cdrom,scsi-id=2) # empty, for push.sh
	boot='boot disk:'
fi
while :; do
	rm -f console.sock qmp.sock events.sock
	touch console.log
	echo "$(date +%T) starting"
	qemu-system-ppc64 -name aix -accel "tcg${AIXVM_TB:+,tb-size=$AIXVM_TB}" -cpu "${AIXVM_CPU:-POWER8}" -m "${AIXVM_MEM:-4096}" -smp 1 \
		-M pseries,graphics=off,cap-cfpc=broken,cap-sbbc=broken,cap-ibs=broken,cap-ccf-assist=off \
		-display none -vga none -netdev hubport,id=net0,hubid=0 -device spapr-vlan,netdev=net0 -monitor none -action reboot=shutdown \
		-device virtio-scsi-pci,id=scsi0 \
		-drive file=hdisk0.qcow2,if=none,id=hd0,format=qcow2,cache=writeback,discard=unmap \
		-device scsi-hd,bus=scsi0.0,drive=hd0,scsi-id=0 "${cd_args[@]}" \
		-drive file=spare1.qcow2,if=none,id=sp1,format=qcow2,discard=unmap \
		-device scsi-hd,bus=scsi0.0,drive=sp1,scsi-id=1 \
		-chardev socket,id=con,path=console.sock,server=on,wait=off,logfile=console.log,logappend=on \
		-serial chardev:con -qmp unix:qmp.sock,server=on,wait=off -qmp unix:events.sock,server=on,wait=off \
		-prom-env "boot-command=$boot" </dev/null &
	q=$!
	echo $q >qemu.pid
	# Why it ends is only in the events. The sleep keeps the connection open.
	until [ -S events.sock ] || ! kill -0 $q 2>/dev/null; do sleep 0.2; done
	{ echo '{"execute":"qmp_capabilities"}'; while kill -0 $q 2>/dev/null; do sleep 2; done; } | socat -t5 - unix-connect:events.sock >events.log 2>/dev/null &
	events=$!
	paused=
	while kill -0 $q 2>/dev/null; do
		f=$(df -k . | awk 'END{print $4}')
		if [ -z "$paused" ] && [ "$f" -lt 4194304 ]; then
			qmp '{"execute":"stop"}' >/dev/null
			paused=1
			echo "$(date +%T) PAUSED: low disk space"
		elif [ -n "$paused" ] && [ "$f" -gt 6291456 ]; then
			qmp '{"execute":"cont"}' >/dev/null
			paused=
			echo "$(date +%T) resumed"
		fi
		sleep 2
	done
	wait $q
	rc=$?
	wait $events
	if [ $rc = 0 ] && grep -q '"reason": "guest-reset"' events.log; then continue; fi
	echo "$(date +%T) stopped, exit code $rc"
	exit $rc
done
