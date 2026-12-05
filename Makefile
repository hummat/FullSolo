PROBE_FILES := $(shell find mods/FullSoloProbe -name '*.lua' -o -name '*.mod')
OFFLINE_FILES := $(shell find mods/FullSoloOffline -path mods/FullSoloOffline/data -prune -o \( -name '*.lua' -o -name '*.mod' \) -print)
OFFLINE_DATA ?= local/data/f16a67477a19

.PHONY: check check-netblock package package-offline

# Parse-only check with the game's Lua dialect, luacheck from the sibling BetterBots checkout, shellcheck, then the redaction, router, stores, save, crafting, rewards, penances, extractor, records and re-sync tests.
check:
	@for f in $(PROBE_FILES) $(OFFLINE_FILES); do luajit -bl "$$f" >/dev/null || exit 1; done
	../BetterBots/bin/luacheck --config .luacheckrc $(filter %.lua,$(PROBE_FILES) $(OFFLINE_FILES)) tests/capture_redaction.lua tests/offline_router.lua tests/offline_stores.lua tests/offline_save.lua tests/offline_crafting.lua tests/offline_rewards.lua tests/offline_penances.lua
	shellcheck tools/darktide-netblock.sh tools/darktide-launch.sh tools/install-netblock-root.sh tools/fullsolo-run.sh tests/test_netblock.sh tests/test_run_tools.sh
	luajit tests/capture_redaction.lua
	luajit tests/offline_router.lua
	luajit tests/offline_stores.lua
	luajit tests/offline_save.lua
	luajit tests/offline_crafting.lua
	luajit tests/offline_rewards.lua
	luajit tests/offline_penances.lua
	python3 -m unittest tests/test_extract_local_data.py tests/test_records.py tests/test_resync.py tests/test_fullsolo.py

# Runs the Linux network block in a private user+network namespace (starts and stops a test user slice), then the launch-prefix and root-installer tests in a user namespace.
check-netblock:
	bash tests/test_netblock.sh
	bash tests/test_run_tools.sh

package:
	@mkdir -p build
	@rm -f build/FullSoloProbe.zip
	@cd mods && zip -9 -q -r ../build/FullSoloProbe.zip FullSoloProbe -i '*.lua' '*.mod'
	@unzip -l build/FullSoloProbe.zip

# JSON stays in ignored storage; stage it only in the temporary packaging tree.
package-offline:
	@test -f "$(OFFLINE_DATA)/manifest.json" || { echo "Missing extracted data manifest" >&2; exit 1; }
	@mkdir -p build
	@rm -f build/FullSoloOffline.zip
	@set -eu; stage=$$(mktemp -d); trap 'rm -rf "$$stage"' EXIT HUP INT TERM; \
		mkdir -p "$$stage/FullSoloOffline/data"; \
		(cd mods && find FullSoloOffline -path FullSoloOffline/data -prune -o \
			-type f \( -name '*.lua' -o -name '*.mod' \) -exec cp --parents '{}' "$$stage/" \;); \
		cp "$(OFFLINE_DATA)"/*.json "$$stage/FullSoloOffline/data/"; \
		(cd "$$stage" && zip -9 -q -r "$(abspath build/FullSoloOffline.zip)" FullSoloOffline)
