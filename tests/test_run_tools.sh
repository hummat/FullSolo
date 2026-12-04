#!/usr/bin/env bash
# Boundary tests for tools/darktide-launch.sh and tools/install-netblock-root.sh.
# Needs no Steam, sudo or systemd: the launch prefix runs against stub commands,
# and the installer runs as root of an unprivileged user namespace under a
# temporary prefix.
set -euo pipefail
cd "$(dirname "$0")/.."

launch=$PWD/tools/darktide-launch.sh
installer=$PWD/tools/install-netblock-root.sh
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
failures=0

fail() {
	echo "FAIL $*" >&2
	failures=$((failures + 1))
}

# --- Launch prefix
export XDG_RUNTIME_DIR=$tmp/run XDG_STATE_HOME=$tmp/state FULLSOLO_NETBLOCK_BIN=$tmp/netblock
mkdir -m 700 "$XDG_RUNTIME_DIR"
request=$XDG_RUNTIME_DIR/fullsolo-launch.request
# shellcheck disable=SC2016 # "$@" belongs to the stub
printf '#!/bin/sh\nprintf "netblock"; printf " [%%s]" "$@"\n' >"$FULLSOLO_NETBLOCK_BIN"
chmod +x "$FULLSOLO_NETBLOCK_BIN"
# The game command and its arguments must arrive unchanged, empty and spaced ones included.
game=(printf '[%s]' 'a b' '' c)
plain='[a b][][c]'
blocked='netblock [launch] [printf] [[%s]] [a b] [] [c]'

expect_launch() {
	local what=$1 want=$2 got
	got=$("$launch" "${game[@]}" 2>/dev/null) || fail "$what: exit status $?"
	[[ $got == "$want" ]] || fail "$what: expected '$want', got '$got'"
}
expect_refused() {
	local what=$1 got
	if got=$("$launch" "${game[@]}" 2>/dev/null); then fail "$what was not refused"; fi
	[[ -z $got ]] || fail "$what ran a command: '$got'"
	[[ ! -e $request && ! -L $request ]] || fail "$what left the request in place"
	grep -q 'darktide-launch: REFUSED' "$XDG_STATE_HOME/fullsolo-netblock.log" || fail "$what was not logged"
	rm -f "$XDG_STATE_HOME/fullsolo-netblock.log"
}

expect_launch "launch without a request" "$plain"
printf netblock >"$request"
expect_launch "launch with a netblock request" "$blocked"
[[ ! -e $request ]] || fail "netblock request left after its launch"
expect_launch "launch after the request was used" "$plain"

printf 'netblock\nunblocked' >"$request"
expect_refused "launch with an unknown request"
printf netblock >"$tmp/target"
ln -s "$tmp/target" "$request"
expect_refused "launch with a symlinked request"
[[ -f $tmp/target ]] || fail "symlinked request removed its target"
mkdir "$request"
! "$launch" "${game[@]}" >/dev/null 2>&1 || fail "launch with a directory as request was not refused"
rmdir "$request"
[[ -z $(find "$XDG_RUNTIME_DIR" -mindepth 1) ]] || fail "launch left claimed files in $XDG_RUNTIME_DIR"

# --- Root installer, as namespace root under a temporary prefix
root=$tmp/root
user=$(id -un)
mkdir -p "$root/usr/local/sbin" "$root/etc/sudoers.d"
as_root() { unshare --user --map-root-user env -u SUDO_USER FULLSOLO_ROOT_PREFIX="$root" "$@"; }
bin=$root/usr/local/sbin/fullsolo-netblock
rule=$root/etc/sudoers.d/fullsolo-netblock

# Validation needs a working visudo; without one a stub stands in and the check is skipped.
printf 'root ALL=(ALL:ALL) ALL\n' >"$tmp/good-sudoers"
visudo_ok=0
if as_root visudo -cf "$tmp/good-sudoers" >/dev/null 2>&1; then
	visudo_ok=1
else
	echo "note: visudo does not run in an unprivileged user namespace; sudoers syntax is not checked"
	mkdir "$tmp/stub-bin"
	printf '#!/bin/sh\nexit 0\n' >"$tmp/stub-bin/visudo"
	chmod +x "$tmp/stub-bin/visudo"
	export PATH=$tmp/stub-bin:$PATH
fi

FULLSOLO_ROOT_PREFIX=$root SUDO_USER=$user "$installer" install >/dev/null 2>&1 &&
	fail "install without root was not refused"
as_root "$installer" install >/dev/null 2>&1 && fail "install without SUDO_USER was not refused"
as_root SUDO_USER=root "$installer" install >/dev/null 2>&1 && fail "install for root was not refused"
as_root SUDO_USER='x ALL=(ALL) ALL' "$installer" install >/dev/null 2>&1 &&
	fail "install with an injected SUDO_USER was not refused"
[[ -z $(find "$root" -type f) ]] || fail "refused installs left files under $root"

as_root SUDO_USER="$user" "$installer" install >"$tmp/out" 2>&1 || fail "install: $(tail -n 3 "$tmp/out")"
cmp -s "$bin" tools/darktide-netblock.sh || fail "installed copy differs from tools/darktide-netblock.sh"
[[ $(as_root stat -c '%u:%g %a' "$bin") == '0:0 755' ]] || fail "installed copy is not root:root 0755"
[[ $(as_root stat -c '%u:%g %a' "$rule") == '0:0 440' ]] || fail "sudoers rule is not root:root 0440"
want="$user ALL=(root) NOPASSWD: /usr/local/sbin/fullsolo-netblock block, /usr/local/sbin/fullsolo-netblock status, /usr/local/sbin/fullsolo-netblock unblock"
[[ $(grep -v '^#' "$rule") == "$want" ]] || fail "sudoers rule allows more than block, status and unblock: $(grep -v '^#' "$rule")"
if ((visudo_ok)); then
	as_root visudo -cf "$rule" >/dev/null 2>&1 || fail "visudo rejects the installed rule"
fi
[[ $(find "$root" -type f | sort) == "$(printf '%s\n' "$rule" "$bin")" ]] ||
	fail "install left extra files: $(find "$root" -type f)"

as_root "$installer" uninstall >/dev/null 2>&1 || fail "uninstall failed"
[[ -z $(find "$root" -type f) ]] || fail "uninstall left files: $(find "$root" -type f)"

if ((failures)); then
	echo "run tools: $failures failure(s)" >&2
	exit 1
fi
echo "run tools: ok"
