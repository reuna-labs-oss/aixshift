#!/usr/bin/env bash
# Types a line on the console of the VM and prints what comes back.
# Usage: say.sh TEXT [QUIET-SECONDS] [MAX-SECONDS]    an empty TEXT is Enter
. "$(dirname "$0")/common.sh"
quiet=${2:-4} max=${3:-60}
start=$(size console.log)
{
	printf '%s' "$1" | while IFS= read -r -n1 c; do printf '%s' "$c"; sleep 0.05; done
	printf '\r'
	sleep 1
} | socat -t1 - unix-connect:console.sock >/dev/null
last=$start idle=0 t=0
while [ $t -lt "$max" ]; do
	sleep 1
	t=$((t + 1)) now=$(size console.log)
	if [ "$now" = "$last" ]; then idle=$((idle + 1)); else idle=0; fi
	last=$now
	[ "$now" -gt "$start" ] && [ $idle -ge "$quiet" ] && break
done
tail -c +$((start + 1)) console.log | plain | tail -c 3500
