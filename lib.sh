# Shared by build.sh and check.sh. Needs bash 3.2 or later, git and Go.
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
RELEASE=$(cat "$ROOT/VERSION")
# Sources and the Go build cache. Put it on a fast disk; it needs about 6 GB.
WORK=${WORK:-${TMPDIR:-/tmp}/aixshift-work}
# field NAME N: one field of the line of a component.
field() { awk -v n="$1" -v f="$2" '$1 == n {print $f}' "$ROOT/components"; }
case $WORK in *\ *) echo "WORK must not contain spaces: $WORK" >&2; exit 1 ;; esac
# All components, and those of the release: above the comment "Not in the release".
all() { awk '!/^#/ && NF {print $1}' "$ROOT/components"; }
released() { awk '/^# Not in/ {exit} !/^#/ && NF {print $1}' "$ROOT/components"; }
export GOCACHE=$WORK/go-build CGO_ENABLED=0 GOTOOLCHAIN=${GOTOOLCHAIN:-auto}

say() { printf '\n== %s\n' "$*"; }
die() { echo "$*" >&2; exit 1; }

# source_of NAME: get the sources of a component at its commit, print where.
source_of() {
	local d=$WORK/src/$1 rev repo
	rev=$(field "$1" 3) repo=$(field "$1" 2)
	[ -n "$rev" ] || die "unknown component $1"
	if [ "$(cat "$d/.git/aixshift-rev" 2>/dev/null)" != "$rev" ]; then
		rm -rf "$d"
		git init -q "$d"
		git -C "$d" fetch -q --depth 1 "$repo" "$rev" >&2
		git -C "$d" -c advice.detachedHead=false checkout -q FETCH_HEAD
		echo "$rev" >"$d/.git/aixshift-rev"
	fi
	git -C "$d" diff --quiet HEAD || die "$d was changed; delete it"
	echo "$d"
}

# The disk may be small: with CLEAN=1 a component leaves nothing behind.
done_with() {
	[ "${CLEAN:-0}" = 1 ] || return 0
	rm -rf "$WORK/src/$1"
	go clean -cache
}
