#!/usr/bin/env bash
# Runs a script as root in the VM, prints its output, and ends with its exit code.
# Usage: sh.sh [-t MAX-SECONDS] SCRIPT [FILE...]
# The script runs in a directory of its own that also holds the files.
set -uo pipefail
. "$(dirname "$0")/../env.sh"
max=180
[ "$1" = -t ] && { max=$2; shift 2; }
a=()
for f in "$@"; do a+=(-C "$(cd "$(dirname "$f")" && pwd)" "$(basename "$f")"); done
out=$(mktemp)
trap 'rm -f "$out"' EXIT
COPYFILE_DISABLE=1 tar --format ustar -cf - "${a[@]}" |
	curl -sS --no-buffer --max-time $((max + 120)) -H "X-Token: $(cat "$AIXVM/agent/token")" -X POST --data-binary @- \
		"http://127.0.0.1:17070/run?name=$(basename "$1")&max=$max" | LC_ALL=C tr -d '\r\000' | tee "$out" | grep --line-buffered -v '^rc=[0-9]*$'
# The last thing the agent prints, maybe after output without a newline
rc=$(tail -1 "$out" | sed -n 's/.*rc=\([0-9]*\)$/\1/p')
exit "${rc:-70}"
