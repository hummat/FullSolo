#!/usr/bin/env bash
# Permanent Steam launch-option prefix for Darktide. It runs the game unchanged
# unless tools/fullsolo-run.sh left a one-shot request for a network-blocked
# launch, which it hands to the root-installed network block:
#
#   Steam launch options: /absolute/path/tools/darktide-launch.sh <rest of the options> %command%
#
# The request file holds exactly "netblock". The first launch claims it by
# renaming it, so it applies to one launch only. A stale or damaged request can
# only make a launch blocked or refused, never unblocked, and the block's own
# launch refuses without an active block.
set -euo pipefail

REQUEST=${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/fullsolo-launch.request
# Overridable for tests/test_run_tools.sh only.
NETBLOCK=${FULLSOLO_NETBLOCK_BIN:-/usr/local/sbin/fullsolo-netblock}
# The network block logs its launch decisions to the same file.
LOG=${XDG_STATE_HOME:-$HOME/.local/state}/fullsolo-netblock.log

refuse() {
	mkdir -p "${LOG%/*}"
	printf '%s darktide-launch: REFUSED launch: %s\n' "$(date -Is)" "$*" | tee -a "$LOG" >&2
	exit 1
}

(($#)) || {
	echo "usage: $0 COMMAND..." >&2
	exit 2
}

if [[ ! -e $REQUEST && ! -L $REQUEST ]]; then
	exec "$@"
fi

# rename(2) moves a symlink itself, not its target, and fails for a directory.
claimed=$(mktemp "${REQUEST%/*}/.fullsolo-launch.claimed.XXXXXX")
if ! mv -f -- "$REQUEST" "$claimed"; then
	rm -f -- "$claimed"
	refuse "could not claim the request file $REQUEST"
fi
content='' problem=''
if [[ -L $claimed ]]; then
	problem="the request file is a symlink"
elif [[ ! -f $claimed ]]; then
	problem="the request file is not a regular file"
elif [[ ! -O $claimed ]]; then
	problem="the request file is not owned by $(id -un)"
else
	content=$(<"$claimed")
fi
rm -f -- "$claimed"
[[ -z $problem ]] || refuse "$problem"
[[ $content == netblock ]] || refuse "unknown request in $REQUEST: ${content:0:80}"
exec "$NETBLOCK" launch "$@"
