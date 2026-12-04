#!/usr/bin/env bash
# Boundary test for tools/darktide-netblock.sh. Everything runs inside a private
# user+network namespace, so the host ruleset is never touched: block, status and
# unblock as namespace root, launch as the invoking uid in a nested user
# namespace. Needs unprivileged user namespaces, nft, python3, flock and a
# systemd user session; it starts and stops the user slice fullsolotest.slice.
set -euo pipefail
cd "$(dirname "$0")/.."

script=$PWD/tools/darktide-netblock.sh
slice=fullsolotest.slice
uid=$(id -u)
tmp=$(mktemp -d)
export FULLSOLO_NETBLOCK_SLICE=$slice FULLSOLO_NETBLOCK_STATE=$tmp/state XDG_STATE_HOME=$tmp
state=$FULLSOLO_NETBLOCK_STATE
failures=0
ns=''

cleanup() {
	[[ -z $ns ]] || kill "$ns" 2>/dev/null || true
	systemctl --user stop fullsolotest-sleeper.service 2>/dev/null || true
	systemctl --user stop "$slice" 2>/dev/null || true
	rm -rf "$tmp"
}
trap cleanup EXIT

fail() {
	echo "FAIL $*" >&2
	failures=$((failures + 1))
}
expect_ok() {
	local what=$1
	shift
	"$@" >"$tmp/out" 2>&1 || fail "$what: $(tail -n 3 "$tmp/out")"
}
expect_refused() {
	local what=$1
	shift
	! "$@" >"$tmp/out" 2>&1 || fail "$what was not refused"
}
expect_output() {
	local what=$1 want=$2 got
	shift 2
	got=$("$@" 2>/dev/null) || true
	[[ $got == "$want" ]] || fail "$what: expected '$want', got '$got'"
}

unshare --user --map-root-user --net sleep infinity &
ns=$!
for _ in $(seq 100); do
	[[ $(readlink "/proc/$ns/ns/net") != "$(readlink /proc/self/ns/net)" ]] && break
	sleep 0.02
done
as_ns_root() { nsenter --preserve-credentials -U -n -t "$ns" env SUDO_UID="$uid" "$@"; }
# The invoking uid inside the test network namespace, where launch's probe runs.
as_user() {
	nsenter --preserve-credentials -U -n -t "$ns" \
		unshare --user --map-user="$uid" --map-group="$(id -g)" "$@"
}
as_ns_root ip link set lo up
as_ns_root ip link add d0 type dummy
as_ns_root ip addr add 10.99.0.1/24 dev d0
as_ns_root ip -6 addr add fd00:99::1/64 dev d0 nodad
as_ns_root ip link set d0 up
as_ns_root ip route add default dev d0
as_ns_root ip -6 route add default dev d0
as_ns_root nft add table inet unrelated

# Prints "sent" or "error <errno>"; an nftables output drop reports EPERM (1).
send='import socket, sys
s = socket.socket(socket.AF_INET6 if ":" in sys.argv[1] else socket.AF_INET, socket.SOCK_DGRAM)
try:
    s.sendto(b"x", (sys.argv[1], 9))
    print("sent")
except OSError as e:
    print("error", e.errno)'
start_sleeper() {
	systemd-run --user --quiet --slice="$slice" --unit=fullsolotest-sleeper.service sleep 60
}
launch_refused() {
	rm -f "$tmp/ran"
	expect_refused "$1" as_user "$script" launch touch "$tmp/ran"
	[[ ! -e $tmp/ran ]] || fail "$1: the command ran"
}

expect_refused "block without root" "$script" block
launch_refused "launch without block state"
systemctl --user stop "$slice" 2>/dev/null || true
expect_refused "block without the slice" as_ns_root "$script" block

systemctl --user start "$slice"
start_sleeper
expect_refused "block with processes already in the slice" as_ns_root "$script" block
systemctl --user stop fullsolotest-sleeper.service

expect_ok "block" as_ns_root "$script" block
expect_ok "status after block" as_ns_root "$script" status
expect_refused "second block" as_ns_root "$script" block

expect_output "external IPv4 send from the blocked slice" "error 1" as_user "$script" launch python3 -c "$send" 10.99.0.2
expect_output "external IPv6 send from the blocked slice" "error 1" as_user "$script" launch python3 -c "$send" fd00:99::2
expect_output "loopback send from the blocked slice" "sent" as_user "$script" launch python3 -c "$send" 127.0.0.1
# shellcheck disable=SC2016 # the arguments must reach the command unexpanded
expect_output "launch arguments pass through verbatim" '${@/a/b} ${HOME}' as_user "$script" launch printf '%s %s' '${@/a/b}' '${HOME}'
expect_output "launch drops Steam's per-game scope variables" "" as_user env STEAM_LAUNCH_WRAPPER_SCOPE=1 PRESSURE_VESSEL_SYSTEMD_SCOPE=1 "$script" launch printenv STEAM_LAUNCH_WRAPPER_SCOPE PRESSURE_VESSEL_SYSTEMD_SCOPE
expect_output "external send outside the slice" "sent" as_user python3 -c "$send" 10.99.0.2

# Locks: block/unblock (exclusive) and launch inside the slice (shared) exclude each other.
exec {held}<"$state.lock"
flock -x "$held"
launch_refused "launch while block or unblock holds the lock"
exec {held}<&-
exec {held}<"$state.lock"
flock -s "$held"
expect_refused "unblock while a launch holds the lock" as_ns_root "$script" unblock
exec {held}<&-

start_sleeper
expect_refused "unblock with processes in the slice" as_ns_root "$script" unblock
systemctl --user stop fullsolotest-sleeper.service

# IPv6 let through while 2001:db8::/32 alone is unreachable: status must notice,
# and the probe must not count "No route to host" as a block.
as_ns_root nft insert rule inet fullsolo_netblock output meta nfproto ipv6 accept
as_ns_root ip -6 route add unreachable 2001:db8::/32
expect_refused "status with an IPv6 accept rule in the table" as_ns_root "$script" status
launch_refused "launch with IPv6 let through"
as_ns_root ip -6 route del unreachable 2001:db8::/32

# A table removed behind the state file's back (for example a firewall reload).
as_ns_root nft delete table inet fullsolo_netblock
expect_refused "status with the table deleted" as_ns_root "$script" status
launch_refused "launch with the table deleted"
expect_ok "unblock with the table deleted" as_ns_root "$script" unblock

expect_ok "block again" as_ns_root "$script" block
systemctl --user restart "$slice"
launch_refused "launch after the slice changed its cgroup id"
grep -q 'slice restarted since block' "$tmp/fullsolo-netblock.log" || fail "launch did not name the restarted slice"
expect_refused "status after the slice changed its cgroup id" as_ns_root "$script" status

expect_ok "unblock" as_ns_root "$script" unblock
expect_refused "nftables table after unblock" as_ns_root nft list table inet fullsolo_netblock
[[ ! -e $state ]] || fail "state file left after unblock"
expect_ok "unrelated table kept by unblock" as_ns_root nft list table inet unrelated
launch_refused "launch after unblock"
exec {held}<"$state.lock"
flock -s "$held"
expect_refused "block while a launch holds the lock" as_ns_root "$script" block
expect_refused "unblock without state while a launch holds the lock" as_ns_root "$script" unblock
exec {held}<&-

# A table left behind without its state file (for example a failed state write).
as_ns_root nft add table inet fullsolo_netblock
expect_refused "block over a leftover table" as_ns_root "$script" block
expect_refused "status with a leftover table" as_ns_root "$script" status
expect_ok "unblock of a leftover table" as_ns_root "$script" unblock
expect_refused "nftables table after the second unblock" as_ns_root nft list table inet fullsolo_netblock

if ((failures)); then
	echo "netblock: $failures failure(s)" >&2
	exit 1
fi
echo "netblock: ok"
