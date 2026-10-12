#!/usr/bin/env bash
# Block Darktide's network access on Linux (Steam + Proton) while Steam stays online.
#
# The game runs in its own systemd user slice. An nftables table drops every
# non-loopback packet sent or received by sockets in that slice. Steam, loopback
# and Unix-socket IPC are not blocked.
#
#   systemctl --user start fullsolo.slice        # as the Steam user, before block
#   sudo tools/darktide-netblock.sh block|status|unblock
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

# The complete table for a slice cgroup path relative to /sys/fs/cgroup. Status
# compares `nft -s list` against this text, so any added rule, changed verdict
# or changed hook makes the block inconsistent.
ruleset() {
	cat <<EOF
table inet $TABLE {
	chain output {
		type filter hook output priority filter; policy accept;
		oifname != "lo" socket cgroupv2 level 4 "$1" counter drop
	}

	chain input {
		type filter hook input priority filter; policy accept;
		iifname != "lo" socket cgroupv2 level 4 "$1" counter drop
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

# Sets state_slice, state_uid and state_id; returns 1 when no state file exists.
read_state() {
	[[ -e $STATE ]] || return 1
	state_slice='' state_uid='' state_id=''
	local key value
	while IFS='=' read -r key value; do
		case $key in
			slice) state_slice=$value ;;
			uid) state_uid=$value ;;
			cgroup_id) state_id=$value ;;
		esac
	done <"$STATE"
	[[ -n $state_slice && $state_uid =~ ^[0-9]+$ && $state_id =~ ^[0-9]+$ ]] || die "damaged state file: $STATE"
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
		printf 'state: slice=%s uid=%s cgroup_id=%s\n' "$state_slice" "$state_uid" "$state_id"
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
		[[ -z $rules || $(nft -s list table inet "$TABLE") == "$(ruleset "$cg")" ]] ||
			problems+=("table differs from the expected ruleset")
	else
		problems+=("nftables table present without state file")
	fi
	if ((${#problems[@]})); then
		printf 'problem: %s\n' "${problems[@]}"
		echo "verdict: inconsistent (do not launch; quit the game, then unblock)"
		return 1
	fi
	echo "verdict: blocked"
}

block() {
	require_root block
	local uid dir cg id tmp
	uid=$(sudo_uid)
	[[ ! -e $STATE ]] || die "state file exists ($STATE): run status, then unblock"
	! table_exists || die "table inet $TABLE exists: run status, then unblock"
	dir=$(slice_dir "$uid")
	cg=${dir#/sys/fs/cgroup/}
	[[ -d $dir ]] || die "slice missing ($cg): run 'systemctl --user start $SLICE' as the Steam user"
	if populated "$dir"; then
		slice_processes "$dir" >&2
		die "processes already run in $SLICE: quit the game before block"
	fi
	id=$(stat -c %i "$dir")
	ruleset "$cg" | nft -f -
	if [[ $(stat -c %i "$dir") != "$id" ]]; then
		nft delete table inet "$TABLE"
		die "slice restarted during block; table removed, run block again"
	fi
	tmp=$(mktemp "$STATE.XXXXXX")
	printf 'slice=%s\nuid=%s\ncgroup_id=%s\n' "$SLICE" "$uid" "$id" >"$tmp"
	chmod 644 "$tmp"
	mv -f "$tmp" "$STATE"
	echo "blocked non-loopback traffic for $cg (cgroup id $id)"
	status
}

unblock() {
	require_root unblock
	local uid dir lock
	if read_state; then
		uid=$state_uid
		# Exclusive against the shared lock that launch takes inside the slice;
		# held until this process exits, past the removal below.
		exec {lock}<"$STATE"
		flock -x -n "$lock" || die "a launch is starting or the game still holds the block: quit it first"
	else
		uid=$(sudo_uid)
	fi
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

# Sends one UDP datagram to documentation-only addresses (RFC 5737, RFC 3849).
# The block must reject IPv4 locally with EPERM; IPv6 must not leave either.
probe_block() {
	local err
	if err=$(LC_ALL=C bash -c 'printf x >/dev/udp/192.0.2.1/9' 2>&1); then return 1; fi
	[[ $err == *"Operation not permitted"* ]] || return 1
	! LC_ALL=C bash -c 'printf x >/dev/udp/2001:db8::1/9' 2>/dev/null
}

launch() {
	local uid dir
	uid=$(id -u)
	((uid != 0)) || die "launch runs as the Steam user, not root"
	(($#)) || die "usage: $0 launch COMMAND..."
	check_state "$uid"
	exec systemd-run --user --scope --quiet --slice="$SLICE" -- "$0" in-scope "$@"
}

# Second half of launch, already inside the slice, so unblock's populated check
# now refuses. The shared lock covers the window where unblock saw an empty
# slice but has not removed the block yet; the game inherits the descriptor.
in_scope() {
	local uid dir lock
	uid=$(id -u)
	[[ -e $STATE ]] || refuse "block state disappeared before the game started"
	exec {lock}<"$STATE"
	flock -s -n "$lock" || refuse "unblock is running"
	check_state "$uid"
	probe_block || refuse "probe datagram was not rejected: the block is missing or altered, run 'sudo $0 status'"
	log "launching in $SLICE (cgroup id $state_id, probe rejected): $*"
	exec "$@"
}

action=${1:-}
shift || true
case $action in
	block | unblock | status) "$action" ;;
	launch) launch "$@" ;;
	in-scope) in_scope "$@" ;;
	*) die "usage: $0 block|unblock|status|launch COMMAND..." ;;
esac
