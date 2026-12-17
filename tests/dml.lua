-- The part of DML's global `Mods` that the offline router reads: Mods.file.dofile, as Darktide Mod Loader
-- defines it in binaries/mod_loader (installed file, SHA-256 828a76cd…): get_file_path (:80-102) turns the
-- path into <mod_directory>/<path>.lua, handle_io (:139-176) reports a missing file and returns false,
-- read_or_execute (:104-136) runs the file's chunk with `args` as its `...`, and a raised error is reported
-- and returns false (:150-161); mod_dofile (:198-201) is the safe exec_result variant. The mods directory
-- here is the repository's, as the specs run from its root; DML's notify (:37-46) becomes a print.
local print = print

local function notify(message)
	print(message)
end

local function mod_dofile(local_path, args)
	local file_path = ("mods/" .. local_path .. ".lua"):gsub("\\", "/")
	local file, err_io = io.open(file_path, "r")
	if file == nil then
		notify("[Mod] Error opening '" .. file_path .. "': " .. tostring(err_io))
		return false
	end
	file:close()
	local status, result = pcall(function()
		local handle = assert(io.open(file_path, "r"))
		local source = handle:read("*all")
		handle:close()
		local func = loadstring(source, file_path)
		return func(args)
	end)
	if not status then
		notify("[Mod] Error processing '" .. file_path .. "': " .. tostring(result))
		return false
	end
	return result
end

_G.Mods = { file = { dofile = mod_dofile } }
