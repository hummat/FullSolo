std = "lua51+luajit"
max_line_length = 160

read_globals = {
	"Application",
	"Backend",
	"CLASS",
	"Crashify",
	"GameParameters",
	"IS_WINDOWS",
	"Managers",
	"Metadata",
	"Mods",
	"Steam",
	"cjson",
	"get_mod",
	"new_mod",
}

-- The offline adapter replaces methods on engine classes.
globals = { "CLASSES" }

-- The router test installs verified engine members as fakes.
files["tests/offline_router.lua"] = {
	globals = { "Backend", "CLASSES", "Mods", "cjson", "print" },
}

-- The client contract test sets the engine globals the decompiled modules read.
files["tests/offline_clients.lua"] = {
	globals = { "Application", "BUILD", "DevParameters", "Log", "Managers" },
}
