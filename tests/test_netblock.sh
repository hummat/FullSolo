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
ns='' peer=''

cleanup() {
	[[ -z $ns ]] || kill "$ns" 2>/dev/null || true
	[[ -z $peer ]] || kill "$peer" 2>/dev/null || true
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

# A peer namespace on a veth link sends to the slice from one LAN-scoped and one
# documentation source per family (RFC 1918, RFC 4193; RFC 5737, RFC 3849).
nsenter --preserve-credentials -U -n -t "$ns" unshare --net sleep infinity &
peer=$!
for _ in $(seq 100); do
	[[ $(readlink "/proc/$peer/ns/net") != "$(readlink "/proc/$ns/ns/net")" ]] && break
	sleep 0.02
done
as_peer() { nsenter --preserve-credentials -U -n -t "$peer" "$@"; }
as_ns_root ip link add v0 type veth peer name v1 netns "$peer"
as_ns_root ip addr add 192.168.50.1/24 dev v0
as_ns_root ip addr add 198.51.100.1/24 dev v0
as_ns_root ip -6 addr add fd50::1/64 dev v0 nodad
as_ns_root ip -6 addr add 2001:db8:50::1/64 dev v0 nodad
as_ns_root ip link set v0 up
as_peer ip link set lo up
as_peer ip addr add 192.168.50.2/24 dev v1
as_peer ip addr add 198.51.100.2/24 dev v1
as_peer ip -6 addr add fd50::2/64 dev v1 nodad
as_peer ip -6 addr add 2001:db8:50::2/64 dev v1 nodad
as_peer ip link set v1 up

# Prints "sent" or "error <errno>"; an nftables output drop reports EPERM (1).
send='import socket, sys
s = socket.socket(socket.AF_INET6 if ":" in sys.argv[1] else socket.AF_INET, socket.SOCK_DGRAM)
try:
    s.sendto(b"x", (sys.argv[1], 9))
    print("sent")
except OSError as e:
    print("error", e.errno)'
# One line "ADDRESS pass|eperm|error <errno>" per argument. pass is a send the table let
# through: sent, or ENETUNREACH where the namespace has no route. SO_BROADCAST lets
# 255.255.255.255 reach the table instead of failing with EACCES; an address may carry a
# %device scope.
send_each='import errno, socket, sys
for a in sys.argv[1:]:
    s = socket.socket(socket.AF_INET6 if ":" in a else socket.AF_INET, socket.SOCK_DGRAM)
    s.setsockopt(socket.SOL_SOCKET, socket.SO_BROADCAST, 1)
    try:
        s.sendto(b"x", (a, 9))
        r = "pass"
    except OSError as e:
        r = {errno.EPERM: "eperm", errno.ENETUNREACH: "pass"}.get(e.errno, "error %d" % e.errno)
    print(a, r)'
# Inside the slice: binds UDP port 5000 on both families, creates the ready file
# argv[1], then prints the sorted source addresses of the datagrams that arrive
# within two seconds.
receive='import select, socket, sys, time
socks = []
for fam, any_addr in ((socket.AF_INET, "0.0.0.0"), (socket.AF_INET6, "::")):
    s = socket.socket(fam, socket.SOCK_DGRAM)
    if fam == socket.AF_INET6:
        s.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 1)
    s.bind((any_addr, 5000))
    socks.append(s)
open(sys.argv[1], "w").close()
seen, end = set(), time.monotonic() + 2
while (left := end - time.monotonic()) > 0:
    for s in select.select(socks, [], [], left)[0]:
        seen.add(s.recvfrom(64)[1][0])
print(" ".join(sorted(seen)))'
# Each source sends to v0's address of the other scope, so an input rule that
# matched the local destination instead of the remote source would let the
# documentation sources through and drop the LAN ones.
send_from='import socket, sys
for src, dst in zip(sys.argv[1::2], sys.argv[2::2]):
    s = socket.socket(socket.AF_INET6 if ":" in src else socket.AF_INET, socket.SOCK_DGRAM)
    s.bind((src, 0))
    s.sendto(b"x", (dst, 5000))'
# received_from WHAT WANT: runs the receiver in the slice; once it is bound, the peer
# sends from both a LAN and a documentation source of each family.
received_from() {
	local got
	rm -f "$tmp/ready"
	as_user "$script" launch python3 -c "$receive" "$tmp/ready" >"$tmp/received" 2>/dev/null &
	local receiver=$!
	for _ in $(seq 250); do
		[[ ! -e $tmp/ready ]] || break
		sleep 0.02
	done
	if [[ -e $tmp/ready ]]; then
		as_peer python3 -c "$send_from" 192.168.50.2 198.51.100.1 198.51.100.2 192.168.50.1 \
			fd50::2 2001:db8:50::1 2001:db8:50::2 fd50::1
	fi
	wait "$receiver" || true
	got=$(<"$tmp/received")
	[[ -e $tmp/ready && $got == "$2" ]] || fail "$1: expected '$2', got '$got'"
}
# LAN-scoped remote addresses, each range's first and last address, as one argument list.
lan_addresses=(10.0.0.1 10.255.255.254 169.254.0.1 169.254.255.254 172.16.0.1 172.31.255.254
	192.168.0.1 192.168.255.254 224.0.0.251 239.255.255.250 255.255.255.255
	fc00::1 fdff:ffff::1 fe80::1%d0 febf::1%d0 ff02::fb ff05::1:3)
# Just outside each LAN range, carrier-grade NAT, and public and documentation addresses.
wan_addresses=(9.255.255.254 11.0.0.1 169.253.255.254 169.255.0.1 172.15.255.254 172.32.0.1
	192.167.255.254 192.169.0.1 100.64.0.1 8.8.8.8 192.0.2.1 223.255.255.254 255.255.255.254
	fbff::1 fe00::1 fec0::1 2001:db8::1 2606:4700::1)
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
grep -qx 'verdict: blocked' "$tmp/out" || fail "status after block does not report 'verdict: blocked'"
! grep -q '^lan:' "$tmp/out" || fail "status after block names a LAN allowance"
expect_refused "second block" as_ns_root "$script" block
expect_refused "block-lan over a block" as_ns_root "$script" block-lan
# A state file written before block-lan existed has no mode line and stays a plain block.
as_ns_root sed -i '/^mode=/d' "$state"
expect_ok "status of a state file without a mode" as_ns_root "$script" status
grep -qx 'verdict: blocked' "$tmp/out" || fail "a state file without a mode is not a plain block"

expect_output "LAN sends from the blocked slice" "$(printf '%s eperm\n' "${lan_addresses[@]}")" \
	as_user "$script" launch python3 -c "$send_each" "${lan_addresses[@]}"
received_from "sources reaching the blocked slice" ""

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
expect_refused "block-lan while a launch holds the lock" as_ns_root "$script" block-lan
expect_refused "unblock without state while a launch holds the lock" as_ns_root "$script" unblock
exec {held}<&-

# block-lan: the same block, except that LAN-scoped remote addresses pass for co-op.
expect_refused "block-lan without root" "$script" block-lan
start_sleeper
expect_refused "block-lan with processes already in the slice" as_ns_root "$script" block-lan
systemctl --user stop fullsolotest-sleeper.service
expect_ok "block-lan" as_ns_root "$script" block-lan
expect_ok "status after block-lan" as_ns_root "$script" status
grep -qx 'verdict: blocked' "$tmp/out" || fail "status after block-lan does not report 'verdict: blocked'"
grep -q '^lan: ' "$tmp/out" || fail "status after block-lan does not name the LAN allowance"
expect_refused "second block-lan" as_ns_root "$script" block-lan
expect_refused "block over a block-lan" as_ns_root "$script" block

expect_output "LAN sends from the block-lan slice" "$(printf '%s pass\n' "${lan_addresses[@]}")" \
	as_user "$script" launch python3 -c "$send_each" "${lan_addresses[@]}"
expect_output "non-LAN sends from the block-lan slice" "$(printf '%s eperm\n' "${wan_addresses[@]}")" \
	as_user "$script" launch python3 -c "$send_each" "${wan_addresses[@]}"
expect_output "loopback send from the block-lan slice" "sent" as_user "$script" launch python3 -c "$send" 127.0.0.1
received_from "sources reaching the block-lan slice" "192.168.50.2 fd50::2"

# The state's mode must match the table: a block-lan table under a plain block's state,
# an unknown mode, and an extra accept in the block-lan table are all inconsistent.
as_ns_root sed -i 's/^mode=block-lan$/mode=block/' "$state"
expect_refused "status with a block-lan table under a block state" as_ns_root "$script" status
as_ns_root sed -i 's/^mode=block$/mode=open/' "$state"
expect_refused "status with an unknown mode" as_ns_root "$script" status
launch_refused "launch with an unknown mode"
as_ns_root sed -i 's/^mode=open$/mode=block-lan/' "$state"
expect_ok "status with the mode restored" as_ns_root "$script" status
as_ns_root nft insert rule inet fullsolo_netblock output ip daddr 100.64.0.0/10 accept
expect_refused "status with an extra accept in the block-lan table" as_ns_root "$script" status

expect_ok "unblock of block-lan" as_ns_root "$script" unblock
expect_refused "nftables table after unblock of block-lan" as_ns_root nft list table inet fullsolo_netblock
[[ ! -e $state ]] || fail "state file left after unblock of block-lan"
launch_refused "launch after unblock of block-lan"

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
