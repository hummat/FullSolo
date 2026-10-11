PROBE_FILES := $(shell find mods/FullSoloProbe -name '*.lua' -o -name '*.mod')

.PHONY: check package

# Parse-only check with the game's Lua dialect, luacheck from the sibling BetterBots checkout, then the redaction and extractor boundary tests.
check:
	@for f in $(PROBE_FILES); do luajit -bl "$$f" >/dev/null || exit 1; done
	../BetterBots/bin/luacheck --config .luacheckrc $(filter %.lua,$(PROBE_FILES)) tests/capture_redaction.lua
	luajit tests/capture_redaction.lua
	python3 -m unittest tests/test_extract_local_data.py

package:
	@mkdir -p build
	@rm -f build/FullSoloProbe.zip
	@cd mods && zip -9 -q -r ../build/FullSoloProbe.zip FullSoloProbe -i '*.lua' '*.mod'
	@unzip -l build/FullSoloProbe.zip
