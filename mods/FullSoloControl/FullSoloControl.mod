return {
	run = function()
		if not rawget(_G, "new_mod") then
			error("FullSoloControl must be lower than Darktide Mod Framework in your mod load order.")
		end

		new_mod("FullSoloControl", {
			mod_script = "FullSoloControl/scripts/mods/FullSoloControl/FullSoloControl",
			mod_data   = "FullSoloControl/scripts/mods/FullSoloControl/FullSoloControl_data",
		})
	end,
	packages = {},
}
