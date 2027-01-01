#!/usr/bin/env bash
# Sends raw keys to the console of the VM and prints the reply, for the menus
# of the installation. Usage: key.sh KEYS [QUIET-SECONDS] [MAX-SECONDS]
# KEYS is for printf %b: '\x1b3' is Esc 3 (F3, back), '\r' is Enter.
. "$(dirname "$0")/common.sh"
quiet=${2:-4} max=${3:-40}
start=$(size console.log)
{ printf '%b' "$1"; sleep 1; } | socat -t1 - unix-connect:console.sock >/dev/null
last=$start idle=0 t=0
while [ $t -lt "$max" ]; do
	sleep 1
	t=$((t + 1)) now=$(size console.log)
	if [ "$now" = "$last" ]; then idle=$((idle + 1)); else idle=0; fi
	last=$now
	[ $idle -ge "$quiet" ] && break
done
tail -c +$((start + 1)) console.log | plain | LC_ALL=C sed $'s/\x1b(.//g' | grep -av '^ *$' | tail -c 2500
