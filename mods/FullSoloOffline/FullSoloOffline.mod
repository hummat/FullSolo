-- List FIRST, before FullSoloProbe. DML runs the descriptor before StateTitle.on_enter.
-- DML binaries/mod_loader:198-201 returns the executed file's result through a safe call.
Mods.file.dofile("FullSoloOffline/scripts/mods/FullSoloOffline/early")

return {
	run = function()
		print("[FullSoloOffline] descriptor processed; consult HOOK/DATA/STARTUP lines for adapter readiness")
	end,
	packages = {},
}
