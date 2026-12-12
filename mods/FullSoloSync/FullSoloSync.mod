return {
	run = function()
		if not rawget(_G, "new_mod") then
			error("FullSoloSync must be lower than Darktide Mod Framework in your mod load order.")
		end

		new_mod("FullSoloSync", {
			mod_script = "FullSoloSync/scripts/mods/FullSoloSync/FullSoloSync",
			mod_data   = "FullSoloSync/scripts/mods/FullSoloSync/FullSoloSync_data",
		})
	end,
	packages = {},
}
