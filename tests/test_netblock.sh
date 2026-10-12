#!/usr/bin/env bash
# Boundary test for tools/darktide-netblock.sh. Block, status and unblock run as
# namespace root inside a private user+network namespace, so the host ruleset is
# never touched. Needs unprivileged user namespaces, nft, python3 and a systemd
# user session; it starts and stops the user slice fullsolotest.slice.
set -euo pipefail
cd "$(dirname "$0")/.."

script=$PWD/tools/darktide-netblock.sh
slice=fullsolotest.slice
uid=$(id -u)
tmp=$(mktemp -d)
export FULLSOLO_NETBLOCK_SLICE=$slice FULLSOLO_NETBLOCK_STATE=$tmp/state XDG_STATE_HOME=$tmp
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
as_ns_root ip link set lo up
as_ns_root ip link add d0 type dummy
as_ns_root ip addr add 10.99.0.1/24 dev d0
as_ns_root ip link set d0 up
as_ns_root nft add table inet unrelated

# Prints "sent" or "error <errno>"; an nftables output drop reports EPERM (1).
send='import socket, sys
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
try:
    s.sendto(b"x", (sys.argv[1], 9))
    print("sent")
except OSError as e:
    print("error", e.errno)'
in_ns() { nsenter --preserve-credentials -U -n -t "$ns" "$@"; }
start_sleeper() {
	systemd-run --user --quiet --slice="$slice" --unit=fullsolotest-sleeper.service sleep 60
}

expect_refused "block without root" "$script" block
expect_refused "launch without block state" "$script" launch touch "$tmp/ran"
[[ ! -e $tmp/ran ]] || fail "refused launch still ran its command"
systemctl --user stop "$slice" 2>/dev/null || true
expect_refused "block without the slice" as_ns_root "$script" block

systemctl --user start "$slice"
start_sleeper
expect_refused "block with processes already in the slice" as_ns_root "$script" block
systemctl --user stop fullsolotest-sleeper.service

expect_ok "block" as_ns_root "$script" block
expect_ok "status after block" as_ns_root "$script" status
expect_refused "second block" as_ns_root "$script" block

expect_output "external send from the blocked slice" "error 1" \
	"$script" launch nsenter --preserve-credentials -U -n -t "$ns" python3 -c "$send" 10.99.0.2
expect_output "loopback send from the blocked slice" "sent" \
	"$script" launch nsenter --preserve-credentials -U -n -t "$ns" python3 -c "$send" 127.0.0.1
expect_output "external send outside the slice" "sent" in_ns python3 -c "$send" 10.99.0.2

start_sleeper
expect_refused "unblock with processes in the slice" as_ns_root "$script" unblock
systemctl --user stop fullsolotest-sleeper.service

systemctl --user restart "$slice"
expect_refused "launch after the slice changed its cgroup id" "$script" launch touch "$tmp/ran"
[[ ! -e $tmp/ran ]] || fail "launch ran its command into a stale block"
expect_refused "status after the slice changed its cgroup id" as_ns_root "$script" status

expect_ok "unblock" as_ns_root "$script" unblock
expect_refused "nftables table after unblock" as_ns_root nft list table inet fullsolo_netblock
[[ ! -e $FULLSOLO_NETBLOCK_STATE ]] || fail "state file left after unblock"
expect_ok "unrelated table kept by unblock" as_ns_root nft list table inet unrelated
expect_refused "launch after unblock" "$script" launch touch "$tmp/ran"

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
