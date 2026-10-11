-- Descriptor-time hook. DML executes this file's top level on the frame before
-- StateTitle.on_enter when FullSoloProbe is listed first in mod_load_order.txt.
-- Mods.file.dofile resolves "./../mods/<path>.lua" (DML binaries/mod_loader get_file_path)
-- and runs it inside pcall, so an early.lua error cannot stop mod loading.
Mods.file.dofile("FullSoloProbe/scripts/mods/FullSoloProbe/early")

return {
	run = function()
		if not rawget(_G, "new_mod") then
			error("FullSoloProbe must be lower than Darktide Mod Framework in your mod load order.")
		end

		new_mod("FullSoloProbe", {
			mod_script = "FullSoloProbe/scripts/mods/FullSoloProbe/FullSoloProbe",
			mod_data   = "FullSoloProbe/scripts/mods/FullSoloProbe/FullSoloProbe_data",
		})
	end,
	packages = {},
}
