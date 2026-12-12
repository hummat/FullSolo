PROBE_FILES := $(shell find mods/FullSoloProbe -name '*.lua' -o -name '*.mod')
SYNC_FILES := $(shell find mods/FullSoloSync -name '*.lua' -o -name '*.mod')
CONTROL_FILES := $(shell find mods/FullSoloControl -name '*.lua' -o -name '*.mod')
OFFLINE_FILES := $(shell find mods/FullSoloOffline -path mods/FullSoloOffline/data -prune -o \( -name '*.lua' -o -name '*.mod' \) -print)
LUA_FILES := $(filter %.lua,$(PROBE_FILES) $(SYNC_FILES) $(CONTROL_FILES) $(OFFLINE_FILES)) $(wildcard tests/*.lua)
SH_FILES := tools/darktide-netblock.sh tools/darktide-launch.sh tools/install-netblock-root.sh tools/fullsolo-run.sh \
	tests/test_netblock.sh tests/test_run_tools.sh
OFFLINE_DATA ?= local/data/f16a67477a19
LUACHECK ?= luacheck
# busted on LuaJIT, the game's Lua: Arch's lua51-busted, else a busted on PATH (CI installs it for LuaJIT).
BUSTED_LUAJIT := $(firstword $(wildcard /usr/lib/luarocks/rocks-5.1/busted/*/bin/busted))
BUSTED ?= $(if $(BUSTED_LUAJIT),luajit $(BUSTED_LUAJIT),busted)
DARKTIDE_SOURCE ?= ../Darktide-Source-Code

.PHONY: format format-check lint lsp-check type test check check-ci engine-check check-netblock package \
	package-offline package-windows

format:
	stylua $(LUA_FILES)
	uv run ruff format .

format-check:
	stylua --check $(LUA_FILES)
	uv run ruff format --check .

# The mods parse as LuaJIT, the game's Lua, before luacheck, ruff and shellcheck.
lint:
	@for f in $(PROBE_FILES) $(SYNC_FILES) $(CONTROL_FILES) $(OFFLINE_FILES); do luajit -e "assert(loadfile('$$f'))" || exit 1; done
	$(LUACHECK) $(LUA_FILES)
	uv run ruff check .
	shellcheck $(SH_FILES)

lsp-check:
	@mkdir -p build/luals-log
	lua-language-server --configpath=.luarc.json --check=. --check_format=pretty --logpath=build/luals-log

type:
	uv run pyright

test:
	$(BUSTED)
	uv run pytest

check: format lint lsp-check type test engine-check

check-ci: format-check lint lsp-check type test engine-check

# Engine contracts against the decompiled source in DARKTIDE_SOURCE: hook targets, module paths and the reviewed
# request inventory (tools/engine_check.py), then the game's own backend clients driven through the router.
engine-check:
	python3 tools/engine_check.py --source $(DARKTIDE_SOURCE)
	DARKTIDE_SOURCE=$(DARKTIDE_SOURCE) luajit tests/offline_clients.lua

# Runs the Linux network block in a private user+network namespace (starts and stops a test user slice), then the launch-prefix and root-installer tests in a user namespace.
check-netblock:
	bash tests/test_netblock.sh
	bash tests/test_run_tools.sh

package:
	@mkdir -p build
	@rm -f build/FullSoloProbe.zip build/FullSoloSync.zip build/FullSoloControl.zip
	@cd mods && zip -9 -q -r ../build/FullSoloProbe.zip FullSoloProbe -i '*.lua' '*.mod'
	@cd mods && zip -9 -q -r ../build/FullSoloSync.zip FullSoloSync -i '*.lua' '*.mod'
	@cd mods && zip -9 -q -r ../build/FullSoloControl.zip FullSoloControl -i '*.lua' '*.mod'
	@unzip -l build/FullSoloProbe.zip
	@unzip -l build/FullSoloSync.zip
	@unzip -l build/FullSoloControl.zip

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

# FullSolo at HEAD with python.org's embeddable Python and the two launchers (tools/package_windows.py --help);
# PACKAGE_WINDOWS_ARGS=--worktree packages uncommitted edits of tracked files.
package-windows:
	python3 tools/package_windows.py $(PACKAGE_WINDOWS_ARGS)
