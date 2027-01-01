#!/usr/bin/env bash
# Shuts AIX down and waits until QEMU can be stopped.
. "$(dirname "$0")/common.sh"
p=$(cat qemu.pid 2>/dev/null) && kill -0 "$p" 2>/dev/null || { echo "the VM is not running"; exit 0; }
from=$(size console.log)
echo 'sync; nohup sh -c "sleep 2; shutdown -F" >/dev/null 2>&1 &' >"$STATE/shutdown.sh"
"$LAB/vm/sh.sh" -t 30 "$STATE/shutdown.sh"
halted() { ! kill -0 "$p" 2>/dev/null || tail -c +$((from + 1)) console.log | LC_ALL=C grep -aq 'Halt completed'; }
try 300 halted || die "AIX did not halt"
sleep 3
! kill -0 "$p" 2>/dev/null || qmp '{"execute":"quit"}' >/dev/null
echo "the VM is down"
