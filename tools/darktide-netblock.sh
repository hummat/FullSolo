#!/usr/bin/env bash
# Block Darktide's network access on Linux (Steam + Proton) while Steam stays online.
#
# The game runs in its own systemd user slice. An nftables table drops every
# non-loopback packet sent or received by sockets in that slice and logs each
# drop to the kernel log (journalctl -k, prefix "fullsolo-netblock"), so blocked
# attempts keep their destination. Steam, loopback and Unix-socket IPC are not
# blocked. block-lan makes the same block but lets through packets whose remote
# address is LAN-scoped (see LAN4 and LAN6), for co-op between machines on one
# network; everything else stays dropped and logged.
#
#   systemctl --user start fullsolo.slice        # as the Steam user, before block
#   sudo tools/darktide-netblock.sh block|block-lan|status|unblock
#   Steam launch options: /absolute/path/tools/darktide-netblock.sh launch %command%
#
# nftables resolves the slice path to a cgroup id when the rule is added. A
# restarted slice gets a new id and the rule silently stops matching, so block
# records the id and launch refuses to start the game unless it still matches.
# Launch also checks from inside the slice that one probe datagram is rejected,
# because the state file alone cannot show that the table still exists.
set -euo pipefail

# Overrides exist for tests/test_netblock.sh only.
SLICE=${FULLSOLO_NETBLOCK_SLICE:-fullsolo.slice}
STATE=${FULLSOLO_NETBLOCK_STATE:-/run/fullsolo-netblock.state}
LOG=${XDG_STATE_HOME:-$HOME/.local/state}/fullsolo-netblock.log
TABLE=fullsolo_netblock
# Block and unblock hold this exclusively for their whole run; launch holds it
# shared from inside the slice. It is never removed, so every lifecycle
# operation locks the same file whether or not a block exists.
LOCK=$STATE.lock
# Remote addresses block-lan accepts: IPv4 private (RFC 1918), link-local (RFC
# 3927), multicast (RFC 5771) and limited broadcast (RFC 919); IPv6 unique local
# (RFC 4193), link-local and multicast (RFC 4291). In the order `nft list` prints
# them, since status compares text.
LAN4='10.0.0.0/8, 169.254.0.0/16, 172.16.0.0/12, 192.168.0.0/16, 224.0.0.0/4, 255.255.255.255'
LAN6='fc00::/7, fe80::/10, ff00::/8'

die() {
	echo "darktide-netblock: $*" >&2
	exit 1
}

# A dash in a slice name means nesting (a-b.slice lives inside a.slice).
[[ $SLICE =~ ^[a-z0-9_]+\.slice$ ]] || die "invalid slice name: $SLICE"

slice_dir() {
	echo "/sys/fs/cgroup/user.slice/user-$1.slice/user@$1.service/$SLICE"
}

populated() {
	grep -qx 'populated 1' "$1/cgroup.events"
}

slice_processes() {
	local pid
	find "$1" -name cgroup.procs -exec cat {} + | while read -r pid; do
		ps -o pid=,comm= -p "$pid" || true
	done
}

# The complete table for a slice cgroup path relative to /sys/fs/cgroup and a
# mode (block or block-lan). Status compares `nft -s list` against this text, so
# any added rule, changed verdict or changed hook makes the block inconsistent.
# block-lan's accepts come first and need no slice match: for sockets outside the
# slice they repeat the chain's accept policy.
ruleset() {
	local out='' in=''
	if [[ $2 == block-lan ]]; then
		out=$'\t\t'"ip daddr { $LAN4 } accept"$'\n\t\t'"ip6 daddr { $LAN6 } accept"$'\n'
		in=$'\t\t'"ip saddr { $LAN4 } accept"$'\n\t\t'"ip6 saddr { $LAN6 } accept"$'\n'
	fi
	cat <<EOF
table inet $TABLE {
	chain output {
		type filter hook output priority filter; policy accept;
${out}		oifname != "lo" socket cgroupv2 level 4 "$1" counter log prefix "fullsolo-netblock out: " drop
	}

	chain input {
		type filter hook input priority filter; policy accept;
${in}		iifname != "lo" socket cgroupv2 level 4 "$1" counter log prefix "fullsolo-netblock in: " drop
	}
}
EOF
}

require_root() {
	(($(id -u) == 0)) || die "$1 needs root: run it with sudo"
}

sudo_uid() {
	[[ ${SUDO_UID:-} =~ ^[1-9][0-9]*$ ]] || die "run with sudo from the Steam user's session (SUDO_UID missing)"
	echo "$SUDO_UID"
}

table_exists() {
	nft list table inet "$TABLE" >/dev/null 2>&1
}

# Sets state_slice, state_uid, state_id and state_mode; returns 1 when no state
# file exists. State files written before block-lan existed have no mode line
# and record a plain block.
read_state() {
	[[ -e $STATE ]] || return 1
	state_slice='' state_uid='' state_id='' state_mode=block
	local key value
	while IFS='=' read -r key value; do
		case $key in
			slice) state_slice=$value ;;
			uid) state_uid=$value ;;
			cgroup_id) state_id=$value ;;
			mode) state_mode=$value ;;
		esac
	done <"$STATE"
	[[ -n $state_slice && $state_uid =~ ^[0-9]+$ && $state_id =~ ^[0-9]+$ &&
		$state_mode =~ ^(block|block-lan)$ ]] || die "damaged state file: $STATE"
}

status() {
	require_root status
	local problems=() uid dir cg rules=''
	if table_exists; then
		rules=$(nft list table inet "$TABLE")
		echo "$rules"
	else
		echo "nftables table inet $TABLE: absent"
	fi
	if read_state; then
		printf 'state: slice=%s uid=%s cgroup_id=%s mode=%s\n' "$state_slice" "$state_uid" "$state_id" "$state_mode"
		uid=$state_uid
		[[ $state_slice == "$SLICE" ]] || problems+=("state names $state_slice, expected $SLICE")
	else
		echo "state: absent ($STATE)"
		uid=${SUDO_UID:-}
	fi
	if [[ -n $uid ]]; then
		dir=$(slice_dir "$uid")
		cg=${dir#/sys/fs/cgroup/}
		if [[ -d $dir ]]; then
			echo "slice: $cg cgroup_id=$(stat -c %i "$dir")"
			echo "processes in slice:"
			slice_processes "$dir"
		else
			echo "slice: absent ($cg)"
		fi
	fi
	if [[ -z $rules && ! -e $STATE ]]; then
		echo "verdict: unblocked"
		return 0
	fi
	[[ -n $rules ]] || problems+=("state file present without nftables table")
	if [[ -e $STATE ]]; then
		[[ -d $dir ]] || problems+=("slice missing")
		[[ ! -d $dir || $(stat -c %i "$dir") == "$state_id" ]] || problems+=("slice cgroup id changed since block")
		[[ -z $rules || $(nft -s list table inet "$TABLE") == "$(ruleset "$cg" "$state_mode")" ]] ||
			problems+=("table differs from the expected $state_mode ruleset")
	else
		problems+=("nftables table present without state file")
	fi
	if ((${#problems[@]})); then
		printf 'problem: %s\n' "${problems[@]}"
		echo "verdict: inconsistent (do not launch; quit the game, then unblock)"
		return 1
	fi
	[[ $state_mode != block-lan ]] || echo "lan: accepted to and from $LAN4, $LAN6"
	echo "verdict: blocked"
}

lock_exclusive() {
	local fd
	exec {fd}>>"$LOCK"
	chmod 644 "$LOCK"
	flock -x -n "$fd" || die "another block or unblock is running, or a launched game holds the lock: quit it first"
}

# block MODE: MODE is block or block-lan, as named on the command line.
block() {
	local mode=$1 uid dir cg id tmp
	require_root "$mode"
	lock_exclusive
	uid=$(sudo_uid)
	[[ ! -e $STATE ]] || die "state file exists ($STATE): run status, then unblock"
	! table_exists || die "table inet $TABLE exists: run status, then unblock"
	dir=$(slice_dir "$uid")
	cg=${dir#/sys/fs/cgroup/}
	[[ -d $dir ]] || die "slice missing ($cg): run 'systemctl --user start $SLICE' as the Steam user"
	if populated "$dir"; then
		slice_processes "$dir" >&2
		die "processes already run in $SLICE: quit the game before $mode"
	fi
	id=$(stat -c %i "$dir")
	ruleset "$cg" "$mode" | nft -f -
	if [[ $(stat -c %i "$dir") != "$id" ]]; then
		nft delete table inet "$TABLE"
		die "slice restarted during $mode; table removed, run $mode again"
	fi
	tmp=$(mktemp "$STATE.XXXXXX")
	printf 'slice=%s\nuid=%s\ncgroup_id=%s\nmode=%s\n' "$SLICE" "$uid" "$id" "$mode" >"$tmp"
	chmod 644 "$tmp"
	mv -f "$tmp" "$STATE"
	if [[ $mode == block-lan ]]; then
		echo "blocked non-loopback traffic for $cg (cgroup id $id) except to and from LAN addresses"
	else
		echo "blocked non-loopback traffic for $cg (cgroup id $id)"
	fi
	status
}

unblock() {
	require_root unblock
	lock_exclusive
	local uid dir
	if read_state; then uid=$state_uid; else uid=$(sudo_uid); fi
	dir=$(slice_dir "$uid")
	if [[ -d $dir ]] && populated "$dir"; then
		slice_processes "$dir" >&2
		die "processes still run in $SLICE: quit them first, or pending requests flush when the block ends"
	fi
	# State goes first: without it, launch refuses even if the table removal fails.
	rm -f "$STATE"
	if table_exists; then nft delete table inet "$TABLE"; fi
	echo "removed table inet $TABLE and $STATE"
	status
}

log() {
	mkdir -p "${LOG%/*}"
	printf '%s %s\n' "$(date -Is)" "$*" | tee -a "$LOG" >&2
}

refuse() {
	log "REFUSED launch: $*"
	exit 1
}

# Refuses unless the recorded block belongs to this user's current slice; sets dir.
check_state() {
	local id
	read_state || refuse "no block state ($STATE): run 'sudo $0 block' first"
	[[ $state_slice == "$SLICE" ]] || refuse "state names $state_slice, expected $SLICE"
	[[ $state_uid == "$1" ]] || refuse "block was made for uid $state_uid, not $1"
	dir=$(slice_dir "$1")
	[[ -d $dir ]] || refuse "slice $SLICE no longer exists: unblock, start the slice, block again"
	id=$(stat -c %i "$dir")
	[[ $id == "$state_id" ]] || refuse "slice restarted since block (cgroup id $id, blocked $state_id): unblock, then block again"
}

# Supplementary to status, which compares the exact table: catches a block that
# was removed or flushed after status ran. One UDP datagram goes to each
# documentation-only address (RFC 5737, RFC 3849), which block-lan's accepts do
# not cover, and must be rejected locally with EPERM. ENETUNREACH is accepted for
# IPv6 only: with no matching route at all, no IPv6 datagram can leave.
probe_block() {
	local err
	if err=$(LC_ALL=C bash -c 'printf x >/dev/udp/192.0.2.1/9' 2>&1); then return 1; fi
	[[ $err == *"Operation not permitted"* ]] || return 1
	if err=$(LC_ALL=C bash -c 'printf x >/dev/udp/2001:db8::1/9' 2>&1); then return 1; fi
	[[ $err == *"Operation not permitted"* || $err == *"Network is unreachable"* ]]
}

launch() {
	local uid dir
	uid=$(id -u)
	((uid != 0)) || die "launch runs as the Steam user, not root"
	(($#)) || die "usage: $0 launch COMMAND..."
	check_state "$uid"
	# systemd-run expands ${VAR} in the command by default (seen with systemd 262),
	# which empties the "${@/...}" that Steam launch options hand to bash -c.
	exec systemd-run --user --scope --quiet --expand-environment=no --slice="$SLICE" -- "$0" in-scope "$@"
}

# Second half of launch, already inside the slice, so unblock's populated check
# now refuses. The shared lock covers the window where block or unblock is
# still changing the table; the game inherits the descriptor.
in_scope() {
	local uid dir lock
	uid=$(id -u)
	[[ -e $LOCK ]] || refuse "no lock file ($LOCK): run 'sudo $0 block' first"
	exec {lock}<"$LOCK"
	flock -s -n "$lock" || refuse "block or unblock is running"
	check_state "$uid"
	probe_block || refuse "probe datagram was not rejected: the block is missing or altered, run 'sudo $0 status'"
	# Steam launches with STEAM_LAUNCH_WRAPPER_SCOPE=1, and steam-launch-wrapper then
	# moves itself and the game into its own app-steam-app<id>-<pid>.scope outside
	# the slice. PRESSURE_VESSEL_SYSTEMD_SCOPE is pressure-vessel's equivalent.
	unset STEAM_LAUNCH_WRAPPER_SCOPE PRESSURE_VESSEL_SYSTEMD_SCOPE
	log "launching in $SLICE (cgroup id $state_id, $state_mode, probe rejected): $*"
	exec "$@"
}

action=${1:-}
shift || true
case $action in
	block | block-lan) block "$action" ;;
	unblock | status) "$action" ;;
	launch) launch "$@" ;;
	in-scope) in_scope "$@" ;;
	*) die "usage: $0 block|block-lan|unblock|status|launch COMMAND..." ;;
esac
