# Shared by the scripts that drive the VM. Needs socat and QEMU 10 or later.
. "$(dirname "${BASH_SOURCE[0]}")/../env.sh"
cd "$AIXVM" 2>/dev/null || die "no directory $AIXVM for the AIX VM; see lab/README.md"
size() { wc -c <"$1" | tr -d ' '; }
qmp() { { echo '{"execute":"qmp_capabilities"}'; printf '%s\n' "$@"; } | socat -t3 - unix-connect:qmp.sock; }
# Without escape sequences
plain() { LC_ALL=C tr -d '\r\000' | LC_ALL=C sed $'s/\x1b\\[[0-9;?]*[A-Za-z]//g'; }
