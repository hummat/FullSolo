#!/usr/bin/env bash
# Boundary tests for tools/darktide-launch.sh, tools/install-netblock-root.sh and the save
# handling, player parking and runner arguments of tools/fullsolo-run.sh offline and play.
# Needs no Steam, sudo or systemd: the launch prefix runs against stub commands,
# the installer runs as root of an unprivileged user namespace under a
# temporary prefix, and the run tool runs from a temporary checkout against a
# stub runner, netblock, sudo and game directory.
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
want="$user ALL=(root) NOPASSWD: /usr/local/sbin/fullsolo-netblock block, /usr/local/sbin/fullsolo-netblock block-lan, /usr/local/sbin/fullsolo-netblock status, /usr/local/sbin/fullsolo-netblock unblock"
[[ $(grep -v '^#' "$rule") == "$want" ]] ||
	fail "sudoers rule allows other than block, block-lan, status and unblock: $(grep -v '^#' "$rule")"
if ((visudo_ok)); then
	as_root visudo -cf "$rule" >/dev/null 2>&1 || fail "visudo rejects the installed rule"
fi
[[ $(find "$root" -type f | sort) == "$(printf '%s\n' "$rule" "$bin")" ]] ||
	fail "install left extra files: $(find "$root" -type f)"

as_root "$installer" uninstall >/dev/null 2>&1 || fail "uninstall failed"
[[ -z $(find "$root" -type f) ]] || fail "uninstall left files: $(find "$root" -type f)"

# --- Run tool save isolation: a copy of tools/fullsolo-run.sh in a temporary checkout, so the
# runner it derives (../darktide-devkit/tools/autopilot.sh) is a stub.
repo=$tmp/repo
stubs=$tmp/stubs
game_dir=$tmp/game
save=$game_dir/mods/FullSoloSave
mkdir -p "$repo/tools" "$repo/build" "$tmp/darktide-devkit/tools" "$game_dir/mods" "$stubs"
cp tools/{fullsolo-run.sh,run_import.py,fullsolo.py,resync.py,extract_local_data.py,cache_data.py} "$repo/tools/"
touch "$repo/build/FullSoloOffline.zip" "$repo/build/FullSoloProbe.zip" "$repo/build/FullSoloSync.zip"
# The stub netblock records each action, one per line, in $STUB_NETBLOCK_CALLS.
# shellcheck disable=SC2016 # "$1" belongs to the stub
printf '#!/bin/sh\necho "$*" >>"$STUB_NETBLOCK_CALLS"\n[ "$1" != status ] || echo "verdict: blocked"\n' >"$stubs/netblock"
cp "$stubs/netblock" "$repo/tools/darktide-netblock.sh"
# shellcheck disable=SC2016 # "$@" belongs to the stub
printf '#!/bin/sh\n[ "$1" != -n ] || shift\nexec "$@"\n' >"$stubs/sudo"
for name in systemctl journalctl; do printf '#!/bin/sh\nexit 0\n' >"$stubs/$name"; done
# unzip -o -q ZIP -d DIR: the stub installs a mod folder named after the zip.
cat >"$stubs/unzip" <<'EOF'
#!/bin/sh
mod=$5/$(basename "$3" .zip)
mkdir -p "$mod" && : >"$mod/from-zip"
if [ "${mod##*/}" = FullSoloOffline ] && [ -n "$STUB_IMPORT_DATA" ]; then
	cp -R "$STUB_IMPORT_DATA" "$mod/data"
fi
EOF
# The stub game records its arguments and the save and offline data it starts with, then writes a
# slot and a probe capture as the adapter and the probe would. STUB_BREAK makes the run's evidence
# directory unable to take the save.
cat >"$tmp/darktide-devkit/tools/autopilot.sh" <<'EOF'
#!/bin/sh
printf '%s\n' "$@" >"$STUB_ARGS"
mods=$DARKTIDE_DIR/mods
cp -R "$mods/FullSoloSave" "$STUB_SEEN"
[ ! -e "$mods/FullSoloOffline" ] || cp -R "$mods/FullSoloOffline" "$STUB_SEEN.offline"
[ ! -e "$mods/FullSoloProbe/capture-run.jsonl" ] || cp "$mods/FullSoloProbe/capture-run.jsonl" "$STUB_SEEN.probe"
if [ -n "$STUB_IMPORT_OUTCOME" ]; then
	python3 - "$mods/FullSoloOffline/import" "$STUB_IMPORT_OUTCOME" <<'PY' || exit 1
import json
import sys
from pathlib import Path

pending = Path(sys.argv[1])
offer = json.loads((pending / "pending.json").read_text())
assert len(offer["operatives"]) == 1 and offer["account"]
if sys.argv[2] == "accept":
    (pending / "accept").write_text(offer["id"], encoding="ascii")
else:
    choice = {
        "id": offer["id"],
        "operatives": {offer["operatives"][0]["id"]: sys.argv[2] == "mixed"},
        "account": sys.argv[2] != "mixed",
    }
    (pending / "choice.json").write_text(json.dumps(choice), encoding="utf-8")
PY
fi
printf game >"$mods/FullSoloSave/slot-b.json"
mkdir -p "$mods/FullSoloProbe" && printf capture >"$mods/FullSoloProbe/capture-run.jsonl"
if [ -n "$STUB_BREAK" ]; then
	while [ $# -gt 0 ]; do
		[ "$1" != --evidence-dir ] || : >"$2/save"
		shift
	done
fi
exit "$STUB_STATUS"
EOF
chmod +x "$stubs"/* "$tmp/darktide-devkit/tools/autopilot.sh"
day=$(date +%F)
# run_mode MODE STATUS LABEL [ARGS...]: STATUS is the stub runner's exit status.
run_mode() {
	local mode=$1 status=$2 label=$3
	shift 3
	rm -rf "$tmp/seen" "$tmp/seen.offline" "$tmp/seen.probe" "$tmp/args" "$tmp/netblock-calls"
	env PATH="$stubs:$PATH" FULLSOLO_NETBLOCK_BIN="$stubs/netblock" DARKTIDE_DIR="$game_dir" \
		STUB_NETBLOCK_CALLS="$tmp/netblock-calls" \
		STUB_SEEN="$tmp/seen" STUB_ARGS="$tmp/args" STUB_STATUS="$status" STUB_BREAK="${STUB_BREAK:-}" \
		STUB_IMPORT_DATA="${STUB_IMPORT_DATA:-}" STUB_IMPORT_OUTCOME="${STUB_IMPORT_OUTCOME:-}" \
		"$repo/tools/fullsolo-run.sh" "$mode" --label "$label" "$@" >"$tmp/run.out" 2>&1
}
run_offline() { run_mode offline "$@"; }

run_offline 0 fresh || fail "fresh run failed: $(tail -n 3 "$tmp/run.out")"
[[ $(ls "$tmp/seen") == FULLSOLO_SAVE && $(cat "$tmp/seen/FULLSOLO_SAVE") == fullsolo-local-save ]] ||
	fail "fresh run did not start with only the marker"
[[ $(cat "$repo/evidence/$day-fresh/save/slot-b.json" 2>/dev/null) == game ]] || fail "fresh run save not kept as evidence"
[[ ! -e $save ]] || fail "fresh run left its save directory"
[[ $(cat "$tmp/netblock-calls" 2>/dev/null) == $'block\nstatus\nstatus\nunblock' ]] ||
	fail "offline did not block, check, and unblock: $(cat "$tmp/netblock-calls" 2>/dev/null)"

# --allow-lan blocks with block-lan instead, for offline and play only.
for mode in offline play; do
	run_mode "$mode" 0 "$mode-lan" --allow-lan || fail "$mode --allow-lan failed: $(tail -n 3 "$tmp/run.out")"
	[[ $(cat "$tmp/netblock-calls" 2>/dev/null) == $'block-lan\nstatus\nstatus\nunblock' ]] ||
		fail "$mode --allow-lan did not block with block-lan: $(cat "$tmp/netblock-calls" 2>/dev/null)"
done
run_mode play 0 play-plain || fail "plain play run failed: $(tail -n 3 "$tmp/run.out")"
[[ $(head -n 1 "$tmp/netblock-calls" 2>/dev/null) == block ]] || fail "plain play did not block with block"
run_mode capture 0 capture-lan --allow-lan && fail "capture accepted --allow-lan"
[[ ! -e $tmp/netblock-calls && ! -e $tmp/args && ! -e $repo/evidence/$day-capture-lan ]] ||
	fail "capture with --allow-lan blocked, launched or kept evidence"
grep -q -- '--allow-lan' "$tmp/run.out" || fail "the capture refusal does not name --allow-lan"

run_offline 3 failed && fail "failing runner reported success"
[[ -f $repo/evidence/$day-failed/save/slot-b.json ]] || fail "failed run save not kept as evidence"
[[ ! -e $save ]] || fail "failed run left its save directory"

mkdir -p "$tmp/no-slots/save"
run_offline 0 unseeded --save "$tmp/no-slots" && fail "--save without slots was not refused"
[[ ! -e $save && ! -e $tmp/seen ]] || fail "--save without slots created a save or launched"

run_offline 0 seeded --save "$repo/evidence/$day-fresh" || fail "seeded run failed: $(tail -n 3 "$tmp/run.out")"
[[ $(cat "$tmp/seen/slot-b.json" 2>/dev/null) == game && -f $tmp/seen/FULLSOLO_SAVE && ! -e $tmp/seen/slot-a.json ]] ||
	fail "--save did not seed the slots of the given evidence"
[[ -f $repo/evidence/$day-seeded/save/slot-b.json && ! -e $save ]] || fail "seeded run did not keep and remove its save"

# play: the same blocked launch and save handling, but a manual runner without plan options.
run_mode play 0 play-plan --stop-at mission && fail "play accepted an autopilot plan option"
[[ ! -e $save && ! -e $tmp/seen && ! -e $repo/evidence/$day-play-plan ]] || fail "play with a plan option created a save or launched"
run_mode play 0 play --save "$repo/evidence/$day-fresh" || fail "play run failed: $(tail -n 3 "$tmp/run.out")"
[[ $(head -n 3 "$tmp/args" 2>/dev/null) == $'--manual\n--mods\nFullSoloOffline,FullSoloProbe,SoloPlay' ]] ||
	fail "play did not run the manual runner with FullSoloOffline,FullSoloProbe,SoloPlay: $(head -n 3 "$tmp/args" 2>/dev/null)"
grep -qx -- --pre-launch "$tmp/args" || fail "play did not pass the launch request hook"
grep -qx -- --on-start "$tmp/args" || fail "play did not pass the slice check hook"
[[ $(cat "$tmp/seen/slot-b.json" 2>/dev/null) == game && -f $tmp/seen/FULLSOLO_SAVE ]] || fail "play did not seed its save"
[[ -f $repo/evidence/$day-play/save/slot-b.json && ! -e $save ]] || fail "play did not keep and remove its save"
# --user-mods: the player's load order follows FullSolo's mods, the autopilot and SoloPlay, without
# the mods the run loads itself, comments or padding; names may hold spaces.
printf -- '-- comment\n\nFullSoloProbe\n  SoloPlay\nTertium4Or5\nautopilot\nBetterBots \nLantern of the Omnissiah\n' \
	>"$game_dir/mods/mod_load_order.txt"
run_mode play 0 play-mods --user-mods || fail "play --user-mods failed: $(tail -n 3 "$tmp/run.out")"
want='FullSoloOffline,FullSoloProbe,SoloPlay,Tertium4Or5,BetterBots,Lantern of the Omnissiah'
[[ $(sed -n 3p "$tmp/args" 2>/dev/null) == "$want" ]] ||
	fail "play --user-mods loaded '$(sed -n 3p "$tmp/args" 2>/dev/null)', not '$want'"
run_offline 0 offline-mods --user-mods || fail "offline --user-mods failed: $(tail -n 3 "$tmp/run.out")"
want='FullSoloOffline,FullSoloProbe,autopilot,SoloPlay,Tertium4Or5,BetterBots,Lantern of the Omnissiah'
[[ $(sed -n 2p "$tmp/args" 2>/dev/null) == "$want" ]] ||
	fail "offline --user-mods loaded '$(sed -n 2p "$tmp/args" 2>/dev/null)', not '$want'"
# The hub terminal starts and hub checks reach the runner as given; the usage names them.
run_offline 0 offline-flags --horde-mission --expedition-mission --expedition-loot --havoc-reward \
	--board-campaign spillway --exchange-offers ||
	fail "offline with the hub terminal flags failed: $(tail -n 3 "$tmp/run.out")"
for flag in --horde-mission --expedition-mission --expedition-loot --havoc-reward --board-campaign spillway \
	--exchange-offers; do
	grep -qx -- "$flag" "$tmp/args" || fail "offline did not pass $flag to the runner"
done
[[ $(grep -A1 -x -- --board-campaign "$tmp/args" | tail -n 1) == spillway ]] ||
	fail "offline did not pass --board-campaign's value after it"
run_mode play 0 play-horde --horde-mission && fail "play accepted --horde-mission"
run_offline 0 bogus --bogus && fail "offline accepted an unknown option"
for flag in --horde-mission --expedition-mission --havoc-reward --board-campaign --exchange-offers \
	--board-map --horde-first-wave --horde-waves --expedition-loot --import-choices; do
	grep -q -- "\[$flag" "$tmp/run.out" || fail "the usage does not name $flag"
done

run_offline 0 orthus --stop-at hub_mission --board-mission --board-campaign player-journey --board-map km_enforcer_twins ||
	fail "named Orthus run was refused"
[[ $(grep -A1 -x -- --board-map "$tmp/args" | tail -n 1) == km_enforcer_twins ]] ||
	fail "named Orthus run did not forward its map"
run_offline 0 no-campaign --board-map km_enforcer_twins && fail "--board-map without a campaign was not refused"
[[ ! -e $tmp/seen ]] || fail "invalid --board-map launched"
run_offline 0 mortis --stop-at hub_mission --horde-mission --horde-first-wave ||
	fail "first-wave Mortis run was refused"
grep -qx -- --horde-first-wave "$tmp/args" || fail "first-wave Mortis run did not forward its end condition"
run_offline 0 wrong-end --horde-mission --mission-end complete --horde-first-wave &&
	fail "--horde-first-wave with combat completion was not refused"
[[ ! -e $tmp/seen ]] || fail "incompatible --horde-first-wave launched"
run_offline 0 waves --stop-at hub_mission --horde-mission --horde-waves 3 || fail "three-wave Mortis run was refused"
[[ $(grep -A1 -x -- --horde-waves "$tmp/args" | tail -n 1) == 3 ]] || fail "three-wave Mortis run did not forward its count"
for bad in "--horde-waves 0 --horde-mission" "--horde-waves 3" "--horde-waves 3 --horde-mission --horde-first-wave"; do
	# shellcheck disable=SC2086 # each case is a word list on purpose
	run_offline 0 bad-waves $bad && fail "--horde-waves accepted: $bad"
	[[ ! -e $tmp/seen ]] || fail "invalid --horde-waves launched: $bad"
done

# A player's save and offline data leave the run's way and come back unchanged, also after a
# failing runner; the run's FullSoloOffline and probe capture do not stay behind.
park=$game_dir/mods/FullSoloParked
offline_dir=$game_dir/mods/FullSoloOffline
mkdir -p "$save" "$offline_dir/data"
printf player >"$save/slot-a.json"
printf player >"$offline_dir/data/manifest.json"
cp -R "$save" "$tmp/player-save"
cp -R "$offline_dir" "$tmp/player-offline"
run_offline 3 parked && fail "failing runner with a parked player reported success"
[[ $(ls "$tmp/seen" 2>/dev/null) == FULLSOLO_SAVE ]] || fail "the run started with the player's save"
[[ $(ls "$tmp/seen.offline" 2>/dev/null) == from-zip ]] || fail "the run started with the player's offline data"
diff -r "$tmp/player-save" "$save" >/dev/null || fail "the player's save did not come back unchanged"
diff -r "$tmp/player-offline" "$offline_dir" >/dev/null || fail "the player's offline data did not come back unchanged"
[[ ! -e $park ]] || fail "the run left $park"
[[ $(cat "$repo/evidence/$day-parked/save/slot-b.json" 2>/dev/null) == game ]] || fail "parked run's save not kept as evidence"
[[ -f $repo/evidence/$day-parked/capture-run.jsonl && ! -e $game_dir/mods/FullSoloProbe/capture-run.jsonl ]] ||
	fail "the run's probe capture was not moved into its evidence"

# Use the synthetic player-tool recordings with the actual import stager. Only the game
# writing the popup result, and package unpacking into the temporary checkout, are stubbed.
PYTHONPATH="$repo/tools:$PWD/tests" python3 - "$tmp" <<'PY'
import json
import shutil
import sys
from pathlib import Path

from test_fullsolo import ACCOUNT, GameFolder, extractor, read

root = Path(sys.argv[1])
fixture = GameFolder()
try:
    fixture.setUp()
    fixture.marker.parent.mkdir()
    base = extractor.LOCAL / "run-fixture"
    extractor.extract(fixture.operative_capture("base", batch=True), base)
    (data,) = base.iterdir()
    shutil.copytree(data, root / "import-data")
    shutil.copyfile(fixture.operative_capture("online", batch=True, credits=150), root / "import-recording.jsonl")
    seed = root / "import-seed" / "save"
    seed.mkdir(parents=True)
    (seed / "slot-a.json").write_text(json.dumps({
        "account_sub": ACCOUNT,
        "capture_sha256": read(data / "manifest.json")["capture_sha256"],
        "version": 1,
        "generation": 3,
        "state": {},
    }), encoding="utf-8")
finally:
    fixture.doCleanups()
PY
source="$tmp/import-recording.jsonl"
chmod 400 "$source"
cp "$source" "$tmp/source-before"
probe_dir="$game_dir/mods/FullSoloProbe"
printf online >"$probe_dir/capture-run.jsonl"
printf 100 >"$probe_dir/FULLSOLO_CAPTURE"
cp -R "$probe_dir" "$tmp/player-probe"
import_args=(--save "$tmp/import-seed" --import-capture "$source")

run_offline 0 no-import-source --save "$tmp/import-seed" --import-choices import &&
	fail "--import-choices without a recording was not refused"
run_offline 0 no-import-choices "${import_args[@]}" && fail "--import-capture without choices was not refused"
run_offline 0 no-import-seed --import-capture "$source" --import-choices import &&
	fail "an import on a fresh save was not refused"
run_offline 0 installed-source --save "$tmp/import-seed" --import-capture "$probe_dir/capture-run.jsonl" \
	--import-choices import,keep && fail "an installed recording was not refused"
[[ ! -e $tmp/seen && ! -e $park ]] || fail "invalid import arguments launched or parked the player"

STUB_IMPORT_DATA="$tmp/import-data" run_offline 0 import-unbound --save "$repo/evidence/$day-fresh" \
	--import-capture "$source" --import-choices import,keep && fail "an unbound import seed was not refused"
[[ ! -e $tmp/seen && ! -e $park ]] || fail "unbound import seed launched or left the player parked"

STUB_IMPORT_DATA="$tmp/import-data" run_offline 0 import-count "${import_args[@]}" --import-choices import &&
	fail "a plan missing one offered choice was not refused"
grep -q 'the recording offers 2 import choices; got 1' "$tmp/run.out" || fail "the import choice count refusal was unclear"
[[ ! -e $tmp/seen && ! -e $park ]] || fail "wrong import choice count launched or left the player parked"

STUB_IMPORT_DATA="$tmp/import-data" STUB_IMPORT_OUTCOME=mixed run_offline 0 import-mixed \
	"${import_args[@]}" --import-choices import,keep || fail "matching mixed choices failed: $(tail -n 4 "$tmp/run.out")"
[[ $(grep -A1 -x -- --import-choices "$tmp/args" | tail -n 1) == import,keep &&
	$(grep -A1 -x -- --stop-at "$tmp/args" | tail -n 1) == main_menu ]] ||
	fail "mixed import did not forward the menu plan"
[[ -f $repo/evidence/$day-import-mixed/import/choice.json && ! -e $tmp/seen.probe ]] ||
	fail "mixed import did not preserve the game decision or started with the live probe capture"

STUB_IMPORT_DATA="$tmp/import-data" STUB_IMPORT_OUTCOME=accept run_offline 0 import-accept \
	"${import_args[@]}" --import-choices import,import || fail "matching accept marker failed: $(tail -n 4 "$tmp/run.out")"
[[ -s $repo/evidence/$day-import-accept/import/accept ]] || fail "import accept marker was not kept"

STUB_IMPORT_DATA="$tmp/import-data" STUB_IMPORT_OUTCOME=reversed run_offline 0 import-reversed \
	"${import_args[@]}" --import-choices import,keep && fail "reversed operative and account choices reported success"
grep -q 'the game did not save exactly the requested import choices' "$tmp/run.out" ||
	fail "the reversed choice failure was unclear"
[[ -s $repo/evidence/$day-import-reversed/import/choice.json ]] || fail "wrong import choices were not kept as evidence"

for item in save offline probe; do
	case $item in
		save) installed=$save ;;
		offline) installed=$offline_dir ;;
		probe) installed=$probe_dir ;;
	esac
	diff -r "$tmp/player-$item" "$installed" >/dev/null || fail "import changed the player's $item"
done
cmp -s "$source" "$tmp/source-before" || fail "import changed the source recording"
[[ ! -e $park ]] || fail "import left the player parked"

# A failed copy leaves the run's save in place, so the player's save stays parked and the next run refuses.
STUB_BREAK=1 run_offline 0 broken && fail "run whose save copy failed reported success"
[[ $(cat "$save/slot-b.json" 2>/dev/null) == game ]] || fail "the run's save was not left in place after a failed copy"
diff -r "$tmp/player-save" "$park/FullSoloSave" >/dev/null || fail "the player's save is not parked unchanged after a failed copy"
run_offline 0 leftover && fail "offline with a parked player was not refused"
grep -q 'FullSoloParked exists' "$tmp/run.out" || fail "parked-player refusal unclear: $(tail -n 3 "$tmp/run.out")"
[[ ! -e $tmp/seen && ! -e $repo/evidence/$day-leftover ]] || fail "refused run launched or kept evidence"
diff -r "$tmp/player-save" "$park/FullSoloSave" >/dev/null || fail "refused run changed the parked save"

if ((failures)); then
	echo "run tools: $failures failure(s)" >&2
	exit 1
fi
echo "run tools: ok"
