#!/usr/bin/env bash
# Boots the installed VM if it is not running, logs in as root and connects it.
# root must have no password (the VM has no other way in than this computer).
. "$(dirname "$0")/common.sh"
curl -s -o /dev/null -m 4 http://127.0.0.1:17070/ && { echo "the VM is running"; exit 0; }
if ! kill -0 "$(cat qemu.pid 2>/dev/null)" 2>/dev/null; then
	from=$(size console.log)
	nohup "$LAB/vm/run.sh" disk >run.log 2>&1 &
	sleep 3
	echo "booting AIX, about three minutes"
	booted() { tail -c +$((from + 1)) "$AIXVM/console.log" | LC_ALL=C grep -aq 'Console login:'; }
	try "${BOOT_TIMEOUT:-900}" booted || die "AIX did not boot; see $AIXVM/console.log"
fi
"$LAB/vm/say.sh" root 6 40 >/dev/null
exec "$LAB/vm/net.sh"
