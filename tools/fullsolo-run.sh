#!/usr/bin/env bash
# Darktide runs through darktide-devkit's autopilot runner.
#
#   tools/fullsolo-run.sh capture [--label L]
#   tools/fullsolo-run.sh offline [--label L] [--stop-at main_menu|mission|hub|hub_mission] [--duration S]
#                                 [--mission-end quit|complete|run_through|opening|lose] [--after-end quit|main_menu|hub]
#                                 [--select-archetype ARCHETYPE[:K]] [--buy-offer credits|armoury|marks] [--buy-kind weapon|gadget]
#                                 [--create-operative ARCHETYPE]
#                                 [--equip-bought] [--craft OP[,OP...]] [--buy-blessing] [--contracts] [--contract-reroll N]
#                                 [--talents] [--claim-penances] [--buy-cosmetic] [--missions N] [--hub-wait S] [--board-mission] [--board-circumstance]
#                                 [--board-page PAGE] [--board-category common|maelstrom] [--board-campaign CAMPAIGN] [--board-map MAP]
#                                 [--havoc-mission] [--horde-mission] [--horde-first-wave] [--horde-waves N] [--expedition-mission]
#                                 [--expedition-loot] [--havoc-reward] [--exchange-offers]
#                                 [--import-choices import,keep,... --import-capture PATH --save EVIDENCE_DIR]
#                                 [--soloplay-mode normal|expedition] [--kill-enemies] [--side-pickups]
#                                 [--invulnerable] [--timeout S] [--save fresh|EVIDENCE_DIR] [--user-mods] [--allow-lan]
#   tools/fullsolo-run.sh play [--label L] [--save fresh|EVIDENCE_DIR] [--user-mods] [--allow-lan]
#
# capture runs online to the main menu with the probe and keeps its capture. It also loads
# FullSoloSync, as the player tool's online does, so the run logs the build sync's plan for the
# player's own save; the autopilot never answers its popup, so the sync writes nothing.
# offline blocks the game's network with the root-installed copy of
# tools/darktide-netblock.sh, asks tools/darktide-launch.sh (the Steam launch
# prefix) for one blocked launch, and checks that the game landed in the block's
# slice. play does the same for a session a person plays: the runner's --manual
# mode loads no autopilot, sets no timeout and waits until the player quits. In both, --user-mods
# adds the player's own load order after FullSolo's mods, the autopilot and SoloPlay, and
# --allow-lan blocks with the netblock's block-lan instead of block: packets to and from LAN
# addresses pass, for co-op with a second machine on the same network. capture does not block
# and refuses --allow-lan. All keep the console log and move the new probe capture into
# evidence/<date>-<label>/.
# Setup and restoration: docs/validation.md.
#
# offline and play keep a player's own state out of the run: they move mods/FullSoloSave and
# mods/FullSoloOffline, if present, to mods/FullSoloParked, install the run's mods, create the
# save directory with its marker (empty for --save fresh, the default; seeded with the slots of
# an earlier run's EVIDENCE_DIR/save/ otherwise), and on exit copy that save to
# evidence/<date>-<label>/save/, remove the run's save and FullSoloOffline and move the parked
# folders back. An import run also parks FullSoloProbe, stages from a standalone recording, and
# keeps the popup result under evidence/<date>-<label>/import/ without applying it.
# While mods/FullSoloParked exists, offline and play refuse to start. capture does not use a save.
set -euo pipefail

REPO=$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd)
RUNNER=$(readlink -m "$REPO/../darktide-devkit/tools/autopilot.sh")
GAME=${DARKTIDE_DIR:-$HOME/.local/share/Steam/steamapps/common/Warhammer 40,000 DARKTIDE}
# The runner reads the same variable, so both use one game directory.
export DARKTIDE_DIR=$GAME
# tests/test_run_tools.sh substitutes a stub, as for tools/darktide-launch.sh.
NETBLOCK=${FULLSOLO_NETBLOCK_BIN:-/usr/local/sbin/fullsolo-netblock}
REQUEST=${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/fullsolo-launch.request
SLICE_DIR=/sys/fs/cgroup/user.slice/user-$(id -u).slice/user@$(id -u).service/fullsolo.slice
# The offline adapter's save directory (save.lua) and its marker; Lua cannot create directories.
SAVE_DIR=$GAME/mods/FullSoloSave
SAVE_MARKER=fullsolo-local-save
OFFLINE_DIR=$GAME/mods/FullSoloOffline
PROBE_DIR=$GAME/mods/FullSoloProbe
PARK_DIR=$GAME/mods/FullSoloParked

die() {
	echo "fullsolo-run: $*" >&2
	exit 1
}

usage() {
	sed -n '4,/^#$/s/^# \{0,1\}//p' "$0" >&2
	exit 2
}

# Checks shared by all modes; creates and sets $evidence.
prepare() {
	local label=$1 zip
	shift
	[[ $label =~ ^[A-Za-z0-9._-]+$ ]] || die "invalid label: $label"
	[[ -x $RUNNER ]] || die "missing devkit runner $RUNNER: check out darktide-devkit next to FullSolo"
	[[ -d $GAME/mods ]] || die "missing $GAME/mods: set DARKTIDE_DIR"
	[[ ! -e $REQUEST && ! -L $REQUEST ]] ||
		die "a blocked launch is still requested ($REQUEST): remove it if no run is in progress"
	for zip in "$@"; do
		[[ -f $REPO/build/$zip ]] || die "missing build/$zip: run make package (and make package-offline)"
	done
	evidence=$REPO/evidence/$(date +%F)-$label
	[[ ! -e $evidence ]] || die "$evidence exists: choose another --label"
	mkdir -p "$evidence"
	# Captures older than this file belong to earlier runs.
	touch "$evidence/.launch"
}

install_zips() {
	local zip
	for zip in "$@"; do
		unzip -o -q "$REPO/build/$zip" -d "$GAME/mods"
	done
}

# Runs the devkit runner, keeping its output; sets $runner_status. The runner writes hang captures
# and new crash dumps into the evidence directory.
run_autopilot() {
	runner_status=0
	"$RUNNER" "$@" --evidence-dir "$evidence" 2>&1 | tee "$evidence/autopilot.out" || runner_status=$?
}

# Copies the console log and moves the newest probe capture written since prepare, so that the
# player tool never takes it for the player's own recording.
collect() {
	local log capture
	log=$(sed -n 's/^AUTOPILOT_LOG=//p' "$evidence/autopilot.out" 2>/dev/null | tail -n 1) || true
	if [[ -n $log && -f $log ]]; then
		cp -- "$log" "$evidence/"
		echo "console log: $evidence/${log##*/}"
	else
		echo "console log: none reported by the runner" >&2
	fi
	capture=$(find "$PROBE_DIR" -maxdepth 1 -name 'capture-*.jsonl' \
		-newer "$evidence/.launch" -printf '%T@ %p\n' 2>/dev/null | sort -n | tail -n 1 | cut -d' ' -f2-) || true
	if [[ -n $capture ]]; then
		mv -- "$capture" "$evidence/"
		captured=$evidence/${capture##*/}
		echo "capture: $captured"
	else
		captured=''
		echo "capture: none written during this run" >&2
	fi
}

capture() {
	local label=capture
	while (($#)); do
		case $1 in
			--label) label=${2:?--label needs a value}; shift 2 ;;
			--allow-lan) die "--allow-lan applies only to offline and play: capture runs online, without a block" ;;
			*) usage ;;
		esac
	done
	prepare "$label" FullSoloProbe.zip FullSoloSync.zip
	install_zips FullSoloProbe.zip FullSoloSync.zip
	run_autopilot --mods FullSoloProbe,FullSoloSync,autopilot,SoloPlay --stop-at main_menu
	collect
	[[ -z $captured ]] || echo "extract: python3 tools/extract_local_data.py $captured --out local/data"
	return "$runner_status"
}

slice_populated() {
	[[ -e $SLICE_DIR/cgroup.events ]] && grep -qx 'populated 1' "$SLICE_DIR/cgroup.events"
}

# Refuses a save source the run cannot seed from and a player's state that an interrupted run
# left parked.
check_save() {
	local from=$1
	if [[ $from != fresh ]]; then
		[[ -f $from/save/slot-a.json || -f $from/save/slot-b.json ]] ||
			die "--save $from: no slot-a.json or slot-b.json in $from/save/"
	fi
	[[ ! -e $PARK_DIR && ! -L $PARK_DIR ]] ||
		die "$PARK_DIR exists: an interrupted run left the player's FullSolo state there;" \
			"with the game closed, move them back into $GAME/mods and remove $PARK_DIR"
}

# Moves the player's save and offline data out of the run's way; dies on the first failure, after
# which restore_player moves back what was parked.
park_player() {
	local dir
	for dir in "$SAVE_DIR" "$OFFLINE_DIR" "$@"; do
		[[ -e $dir || -L $dir ]] || continue
		[[ -d $PARK_DIR ]] || mkdir -- "$PARK_DIR" || die "cannot create $PARK_DIR"
		mv -- "$dir" "$PARK_DIR/" || die "cannot move $dir to $PARK_DIR"
		echo "parked $dir in $PARK_DIR until the run ends"
	done
}

# Removes the run's offline mod and, for import runs, its probe. A player's folder whose place
# is taken, such as the save after a failed copy, stays parked, and the next run refuses to start.
restore_player() {
	local failed=0 name
	if ((installed)); then
		rm -rf -- "$OFFLINE_DIR" || failed=1
	fi
	if ((probe_installed)); then
		rm -rf -- "$PROBE_DIR" || failed=1
	fi
	for name in FullSoloSave FullSoloOffline FullSoloProbe; do
		[[ -e $PARK_DIR/$name || -L $PARK_DIR/$name ]] || continue
		if [[ ! -e $GAME/mods/$name && ! -L $GAME/mods/$name ]] && mv -- "$PARK_DIR/$name" "$GAME/mods/"; then
			echo "restored $GAME/mods/$name"
		else
			echo "fullsolo-run: the player's $name stays in $PARK_DIR" >&2
			failed=1
		fi
	done
	((failed)) || [[ ! -d $PARK_DIR ]] || rmdir -- "$PARK_DIR" || failed=1
	return "$failed"
}

# Creates the run's save directory with its marker and seeds it; sets $save_created once the
# directory is the run's own.
create_save() {
	local from=$1 name
	mkdir -- "$SAVE_DIR" || die "cannot create $SAVE_DIR"
	save_created=1
	printf '%s' "$SAVE_MARKER" >"$SAVE_DIR/FULLSOLO_SAVE"
	if [[ $from != fresh ]]; then
		for name in slot-a.json slot-b.json; do
			[[ ! -f $from/save/$name ]] || cp -- "$from/save/$name" "$SAVE_DIR/$name"
		done
	fi
}

# Keeps the run's save as evidence, then removes it; a copy failure keeps the directory.
finish_save() {
	((save_created)) || return 0
	if mkdir -p -- "$evidence/save" && cp -pR -- "$SAVE_DIR/." "$evidence/save/"; then
		rm -rf -- "$SAVE_DIR"
		echo "save: $evidence/save"
	else
		echo "fullsolo-run: could not copy $SAVE_DIR to $evidence/save; left in place" >&2
		return 1
	fi
}

# Runs on every exit of offline and play, including Ctrl-C and runner failure. The block
# stays until the slice is empty: unblock would refuse anyway, and a game still
# running must not get its network back.
finish_offline() {
	local status=$? drops
	set +e
	trap - INT TERM
	rm -f -- "$REQUEST"
	if ((blocked)); then
		if slice_populated; then
			echo "waiting for fullsolo.slice to empty; quit the game. Ctrl-C leaves the block in place:" \
				"then run 'sudo $NETBLOCK unblock' once the game is gone." >&2
			while slice_populated; do sleep 2; done
		fi
		if ((import_attempted)); then
			python3 "$REPO/tools/run_import.py" check "$GAME/mods" "$evidence/import" || status=1
		fi
		# shellcheck disable=SC2024 # the user, not root, writes the evidence files
		sudo -n "$NETBLOCK" status >"$evidence/netblock-status.txt" 2>&1
		if [[ -n $launch_epoch ]]; then
			journalctl -k --no-pager -o short-iso --since="@$launch_epoch" --grep=fullsolo-netblock \
				>"$evidence/netblock-drops.txt" 2>&1
		fi
		# shellcheck disable=SC2024 # the user, not root, writes the evidence files
		if ! sudo -n "$NETBLOCK" unblock >"$evidence/netblock-unblock.txt" 2>&1; then
			cat "$evidence/netblock-unblock.txt" >&2
			echo "fullsolo-run: UNBLOCK FAILED: run 'sudo $NETBLOCK status' and 'sudo $NETBLOCK unblock'" >&2
			status=1
		fi
	fi
	finish_save || status=1
	[[ ! -e $evidence/autopilot.out ]] || collect
	restore_player || status=1
	echo "--- summary ($evidence)"
	grep -h 'autopilot: quitting (' "$evidence/autopilot.out" 2>/dev/null | tail -n 1 ||
		echo "no autopilot quit line"
	grep -h 'counter packets' "$evidence/netblock-status.txt" 2>/dev/null
	if [[ -f $evidence/netblock-drops.txt ]]; then
		drops=$(grep -c 'fullsolo-netblock \(in\|out\):' "$evidence/netblock-drops.txt")
		echo "logged drops: $drops (journalctl -k; $evidence/netblock-drops.txt)"
	fi
	exit "$status"
}

# The user mods of the player's mod_load_order.txt, in its order, comma-separated, without the
# mods play loads itself (FullSoloOffline, FullSoloProbe, SoloPlay), without the autopilot and
# without FullSoloControl, whose launch option leaves a load order without it alone.
user_load_order() {
	local order=$GAME/mods/mod_load_order.txt
	[[ -f $order ]] || die "--user-mods: missing $order"
	awk '!/^[[:space:]]*(--|$)/ {
		sub(/^[[:space:]]+/, ""); sub(/[[:space:]]+$/, "")
		if ($0 !~ /^(FullSoloOffline|FullSoloProbe|FullSoloControl|SoloPlay|autopilot)$/) print
	}' "$order" | paste -sd, -
}

# blocked_run offline|play [OPTIONS]: the blocked launch shared by both modes. Only offline
# takes autopilot plan options; play runs the runner's --manual mode for a person to play.
blocked_run() {
	local mode=$1 label=$1 save=fresh args=() pre on_start user_mods=0 mods extra
	local import_choices='' import_capture='' stop_at='' mods_path probe_to_park=()
	local board_map='' board_campaign='' horde_first_wave=0 horde_waves='' horde_mission=0 mission_end=quit
	local block_action=block
	shift
	while (($#)); do
		case $1 in
			--label) label=${2:?--label needs a value}; shift 2 ;;
			--save) save=${2:?--save needs a value}; shift 2 ;;
			--import-capture)
				[[ $mode == offline ]] || usage
				import_capture=${2:?--import-capture needs a value}
				shift 2
				;;
			--stop-at | --duration | --mission-end | --after-end | --timeout | --select-archetype | --buy-offer | \
				--buy-kind | --create-operative | --missions | --hub-wait | --craft | --contract-reroll | --soloplay-mode | --board-page | \
				--board-category | --board-campaign | --board-map | --import-choices | --horde-waves)
				[[ $mode == offline ]] || usage
				args+=("$1" "${2:?$1 needs a value}")
				case $1 in
					--stop-at) stop_at=$2 ;;
					--horde-waves) horde_waves=$2 ;;
					--mission-end) mission_end=$2 ;;
					--board-campaign) board_campaign=$2 ;;
					--board-map) board_map=$2 ;;
					--import-choices) import_choices=$2 ;;
				esac
				shift 2
				;;
			--invulnerable | --equip-bought | --buy-blessing | --talents | --claim-penances | --contracts | --buy-cosmetic | \
				--board-mission | --board-circumstance | --havoc-mission | --kill-enemies | --side-pickups | \
				--horde-mission | --horde-first-wave | --expedition-mission | --expedition-loot | --havoc-reward | \
				--exchange-offers)
				[[ $mode == offline ]] || usage
				args+=("$1")
				case $1 in
					--horde-mission) horde_mission=1 ;;
					--horde-first-wave) horde_first_wave=1 ;;
				esac
				shift
				;;
			--user-mods)
				user_mods=1
				shift
				;;
			--allow-lan)
				block_action=block-lan
				shift
				;;
			*) usage ;;
		esac
	done
	if [[ -n $board_map ]]; then
		[[ $board_map =~ ^[a-z0-9_]+$ && -n $board_campaign ]] ||
			die "--board-map takes a lowercase internal map ID and needs --board-campaign"
	fi
	if ((horde_first_wave)); then
		[[ $horde_mission == 1 && $mission_end == quit ]] ||
			die "--horde-first-wave needs --horde-mission and --mission-end quit"
	fi
	if [[ -n $horde_waves ]]; then
		[[ $horde_waves =~ ^[1-9][0-9]*$ && $horde_mission == 1 && $mission_end == quit && $horde_first_wave == 0 ]] ||
			die "--horde-waves takes a wave count and needs --horde-mission and --mission-end quit, without --horde-first-wave"
	fi
	if [[ -n $import_choices || -n $import_capture ]]; then
		[[ -n $import_choices && -n $import_capture && $save != fresh ]] ||
			die "--import-choices and --import-capture must be used together with --save EVIDENCE_DIR"
		[[ $import_choices =~ ^(import|keep)(,(import|keep))*$ ]] ||
			die "--import-choices takes a comma-separated list of import or keep"
		[[ -z $stop_at || $stop_at == main_menu ]] || die "--import-choices needs --stop-at main_menu"
		((!user_mods)) || die "--import-choices cannot load --user-mods"
		[[ -n $stop_at ]] || args+=(--stop-at main_menu)
		[[ -f $import_capture && -r $import_capture ]] || die "--import-capture must be a readable recording file"
		import_capture=$(readlink -f -- "$import_capture")
		mods_path=$(readlink -f -- "$GAME/mods")
		[[ $import_capture != "$mods_path/"* ]] ||
			die "--import-capture must be a standalone recording outside the installed mods"
		probe_to_park=("$PROBE_DIR")
	fi
	# shellcheck disable=SC2054 # the commas belong to the --mods value
	if [[ $mode == play ]]; then
		mods=FullSoloOffline,FullSoloProbe,SoloPlay
	else
		mods=FullSoloOffline,FullSoloProbe,autopilot,SoloPlay
	fi
	if ((user_mods)); then
		extra=$(user_load_order)
		[[ -z $extra ]] || mods+=,$extra
	fi
	if [[ $mode == play ]]; then
		args=(--manual --mods "$mods")
	else
		args=(--mods "$mods" "${args[@]}")
	fi
	cmp -s "$NETBLOCK" "$REPO/tools/darktide-netblock.sh" ||
		die "$NETBLOCK is missing or differs from tools/darktide-netblock.sh: run 'sudo $REPO/tools/install-netblock-root.sh install'"
	check_save "$save"
	prepare "$label" FullSoloOffline.zip FullSoloProbe.zip

	blocked=0 launch_epoch='' save_created=0 installed=0 probe_installed=0 import_attempted=0
	trap finish_offline EXIT
	trap 'exit 130' INT
	trap 'exit 143' TERM
	park_player "${probe_to_park[@]}"
	installed=1
	probe_installed=${#probe_to_park[@]}
	install_zips FullSoloOffline.zip FullSoloProbe.zip
	create_save "$save"
	if [[ -n $import_choices ]]; then
		python3 "$REPO/tools/run_import.py" stage "$GAME/mods" "$evidence/import" "$import_capture" "$import_choices"
	fi
	systemctl --user start fullsolo.slice
	# From here on finish_offline unblocks, even when block fails halfway.
	blocked=1
	# shellcheck disable=SC2024 # the user, not root, writes the evidence files
	sudo -n "$NETBLOCK" "$block_action" >"$evidence/netblock-block.txt" 2>&1 ||
		die "$block_action failed: $(tail -n 3 "$evidence/netblock-block.txt")"
	[[ $block_action != block-lan ]] || echo "allow-lan: packets to and from LAN addresses pass the block"
	# shellcheck disable=SC2024 # the user, not root, writes the evidence files
	sudo -n "$NETBLOCK" status >"$evidence/netblock-status-before.txt" 2>&1 || true
	grep -qx 'verdict: blocked' "$evidence/netblock-status-before.txt" ||
		die "status does not report 'verdict: blocked'; not launching"

	# The request is written atomically and read once by tools/darktide-launch.sh.
	# shellcheck disable=SC2016 # expanded by the runner's bash -c
	printf -v pre 'umask 077 && t=$(mktemp %q.XXXXXX) && printf netblock >"$t" && mv -f "$t" %q' \
		"$REQUEST" "$REQUEST"
	# shellcheck disable=SC2016 # expanded by the runner's bash -c
	on_start='grep -q /fullsolo.slice/ "/proc/$AUTOPILOT_GAME_PID/cgroup" ||
		{ echo "fullsolo-run: game pid $AUTOPILOT_GAME_PID is not in fullsolo.slice" >&2; exit 1; }'
	launch_epoch=$(date +%s)
	[[ $mode != play ]] ||
		echo "play: the game starts under the block; play the session, then quit through the game's own menu"
	[[ -z $import_choices ]] || import_attempted=1
	run_autopilot "${args[@]}" --pre-launch "$pre" --on-start "$on_start"
	return "$runner_status"
}

mode=${1:-}
shift || true
case $mode in
	capture) capture "$@" ;;
	offline | play) blocked_run "$mode" "$@" ;;
	*) usage ;;
esac
