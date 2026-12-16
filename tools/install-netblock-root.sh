#!/usr/bin/env bash
# Installs a root-owned copy of tools/darktide-netblock.sh and a sudoers rule that
# lets the invoking user run exactly its block, block-lan, status and unblock without a
# password, so tools/fullsolo-run.sh can run blocked launches unattended.
#
#   sudo tools/install-netblock-root.sh install|uninstall
#
# The copy, not the checkout, is what sudo runs: a user-writable script with a
# NOPASSWD rule would hand root to anything that can edit the checkout.
set -euo pipefail

# Test-only redirection for tests/test_run_tools.sh; sudo's env_reset drops it.
PREFIX=${FULLSOLO_ROOT_PREFIX:-}
BIN=/usr/local/sbin/fullsolo-netblock
SUDOERS=/etc/sudoers.d/fullsolo-netblock
SOURCE=$(dirname "$(readlink -f "$0")")/darktide-netblock.sh

die() {
	echo "install-netblock-root: $*" >&2
	exit 1
}

# Temporary files next to their destinations, so the final mv is atomic. sudo
# ignores sudoers.d files whose names contain a dot, so it never parses one.
staged=()
trap 'rm -f "${staged[@]}"' EXIT

# stage VAR DEST: writes stdin to a new temporary file next to DEST, sets VAR to its path.
stage() {
	local dir=${2%/*} file
	[[ -d $dir ]] || die "missing directory $dir"
	file=$(mktemp "$dir/.${2##*/}.XXXXXX")
	staged+=("$file")
	cat >"$file"
	printf -v "$1" %s "$file"
}

install_root() {
	local user=${SUDO_USER:-} rule bin
	[[ $user =~ ^[a-z_][a-z0-9_-]*$ && $user != root ]] ||
		die "run with sudo from the Steam user's account (SUDO_USER missing, invalid or root)"
	id -u "$user" >/dev/null 2>&1 || die "unknown user $user"

	# Sudoers matches these command lines exactly: no other arguments are allowed.
	stage rule "$PREFIX$SUDOERS" <<EOF
# Installed by FullSolo tools/install-netblock-root.sh; remove with its uninstall action.
$user ALL=(root) NOPASSWD: $BIN block, $BIN block-lan, $BIN status, $BIN unblock
EOF
	visudo -cf "$rule" >&2 || die "visudo rejected the generated rule; nothing was installed"
	stage bin "$PREFIX$BIN" <"$SOURCE"
	chown 0:0 "$bin" "$rule"
	chmod 0755 "$bin"
	chmod 0440 "$rule"
	# The copy goes first: the rule must never point at a missing or stale file.
	mv -f "$bin" "$PREFIX$BIN"
	mv -f "$rule" "$PREFIX$SUDOERS"
	echo "installed $PREFIX$BIN and $PREFIX$SUDOERS for $user"
}

uninstall_root() {
	rm -f "$PREFIX$SUDOERS" "$PREFIX$BIN"
	echo "removed $PREFIX$SUDOERS and $PREFIX$BIN"
}

(($(id -u) == 0)) || die "needs root: run it with sudo"
case ${1:-} in
	install) install_root ;;
	uninstall) uninstall_root ;;
	*) die "usage: sudo $0 install|uninstall" ;;
esac
