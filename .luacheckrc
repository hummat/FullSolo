std = "lua51+luajit"
max_line_length = 120

read_globals = {
	"APPLICATION_SETTINGS",
	"Application",
	"Backend",
	"CLASS",
	"Clipboard",
	"Crashify",
	"GameParameters",
	"IS_WINDOWS",
	"Localize",
	"Managers",
	"Metadata",
	"Mods",
	"Network",
	"Steam",
	"cjson",
	"get_mod",
	"new_mod",
}

-- The offline adapter replaces methods on engine classes.
globals = { "CLASSES" }

-- FullSoloControl wraps the global print to collect FullSolo's log lines.
files["mods/FullSoloControl/scripts/mods/FullSoloControl/FullSoloControl.lua"] = { globals = { "print" } }

-- busted's globals in the specs.
files["tests/**"] = { std = "+busted" }

-- The early.lua test replaces cjson.decode with a fake.
files["tests/offline_router_early_spec.lua"] = {
	std = "+busted",
	globals = { "cjson" },
}

-- The client contract test sets the engine globals the decompiled modules read.
files["tests/offline_clients.lua"] = {
	globals = { "Application", "BUILD", "DevParameters", "Log", "Managers" },
}
