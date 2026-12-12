-- FullSoloControl: the player picks how the next start of Darktide plays in FullSolo's mod options or with
-- the chat command /fullsolo, and sees in game what FullSolo did before this start. With FullSolo's launch
-- option, Steam runs `fullsolo.py launch` before each start (tools/fullsolo.py launch): it applies the
-- choice saved in next_start, empties that file and leaves a report in last_start, which this mod shows
-- once and copies to the game log.
local mod = get_mod("FullSoloControl")
local io = Mods.lua.io -- DML binaries/mod_loader:19-33 retains io after the global is removed.

-- The game runs in binaries/. tools/fullsolo.py CONTROL, NEXT_START, LAST_START and REPORT_HEADER.
local DIR = "./../mods/FullSoloControl/"
local NEXT_START = DIR .. "next_start"
local LAST_START = DIR .. "last_start"
local REPORT_HEADER = "fullsolo-launch "
local LOAD_ORDER = "./../mods/mod_load_order.txt"
local CAPTURE_MARKER = "./../mods/FullSoloProbe/FULLSOLO_CAPTURE"
local CHOICES = { online = "online", record = "online and record your account", offline = "offline" }
local SETUP = "Set up FullSolo's launch option in Steam as FullSolo's README describes."

local function log(message)
	-- Game print treats its argument as a format string (foundation/utilities/log.lua:277-281).
	print((("[FullSoloControl] " .. message):gsub("%%", "%%%%")))
end

-- A notice waits until the notification feed has registered for the event (event_manager.lua:10-20,60-67),
-- so one from startup shows at the title screen. "default" shows plain text, "alert" data.text in red
-- (constant_element_notification_feed.lua:500-557).
local notices = {}
local function notify(text, failed)
	log((failed and "ERROR " or "NOTICE ") .. text)
	notices[#notices + 1] = { text = text, failed = failed }
end

mod.update = function()
	local events = notices[1] and Managers.event and Managers.event._events
	if not (events and events.event_add_notification_message) then
		return
	end
	local pending = notices
	notices = {}
	for _, notice in ipairs(pending) do
		if notice.failed then
			pcall(Managers.event.trigger, Managers.event, "event_add_notification_message", "alert", {
				text = notice.text,
			})
		else
			pcall(Managers.event.trigger, Managers.event, "event_add_notification_message", "default", notice.text)
		end
	end
end

local function read_file(path)
	local file = io.open(path, "rb")
	if not file then
		return nil
	end
	local ok, bytes = pcall(file.read, file, "*a")
	pcall(file.close, file)
	return ok and bytes or nil
end

-- Writes text and reads it back (FullSoloOffline save.lua write_verified).
local function write_file(path, text)
	local file = io.open(path, "wb")
	if not file then
		return false
	end
	local written = pcall(file.write, file, text)
	local closed = pcall(file.close, file)
	return written and closed and read_file(path) == text
end

-- How the next start plays without a choice, as tools/fullsolo.py sets it up: offline when FullSoloOffline
-- loads first, otherwise online, recording while the probe's capture marker is there.
local function installed_mode()
	for line in (read_file(LOAD_ORDER) or ""):gmatch("[^\r\n]+") do
		local name = line:match("^%s*(.-)%s*$")
		if name ~= "" and name:sub(1, 2) ~= "--" then
			if name == "FullSoloOffline" then
				return "offline"
			end
			break
		end
	end
	return read_file(CAPTURE_MARKER) and "record" or "online"
end

-- The report the launch option wrote for this start. A start without the launch option finds none, since the
-- report is emptied once read.
local report = read_file(LAST_START) or ""
local launched = report:sub(1, #REPORT_HEADER) == REPORT_HEADER
if launched then
	write_file(LAST_START, "")
	local kind, notice, details = report:sub(#REPORT_HEADER + 1):match("^(%a+)\n([^\n]*)\n?(.*)$")
	for line in (details or ""):gmatch("[^\r\n]+") do
		log("LAUNCH " .. line)
	end
	if notice and notice ~= "" then
		notify(notice, kind ~= "ok")
	end
end

-- The launch option empties next_start before it applies the choice, so a choice still there was not applied.
local pending = (read_file(NEXT_START) or ""):match("^%s*(.-)%s*$")
if pending ~= "" and not launched then
	notify(
		"FullSolo did not switch this start to "
			.. (CHOICES[pending] or pending)
			.. ": Steam started Darktide without FullSolo's launch option. "
			.. SETUP,
		true
	)
end
local next_start = CHOICES[pending] and pending or installed_mode()
mod:set("next_start", next_start)
log("START launch_option=" .. tostring(launched) .. " next_start=" .. next_start)

local function choose(choice)
	if not CHOICES[choice] then
		notify(
			"FullSolo knows no next start called " .. tostring(choice) .. ": choose online, record or offline.",
			true
		)
		mod:set("next_start", next_start)
		return
	end
	-- A start plays the installed way without a choice, so choosing that way cancels an earlier choice.
	local saved = choice == installed_mode() and "" or choice
	if not write_file(NEXT_START, saved) then
		notify("FullSolo could not save your choice: it cannot write " .. NEXT_START .. ".", true)
		mod:set("next_start", next_start)
		return
	end
	next_start = choice
	mod:set("next_start", choice)
	if saved == "" then
		notify("FullSolo: the next start plays " .. CHOICES[choice] .. ".")
	elseif launched then
		notify("FullSolo: the next start plays " .. CHOICES[choice] .. ". Quit Darktide and start it again from Steam.")
	else
		notify(
			"FullSolo: the next start plays "
				.. CHOICES[choice]
				.. " only if Steam starts Darktide with FullSolo's launch option, which this start did not use. "
				.. SETUP,
			true
		)
	end
end

-- DMF calls this when the player changes the dropdown in the mod options (dmf settings.lua DMFMod:set).
mod.on_setting_changed = function(setting_id)
	if setting_id == "next_start" and mod:get("next_start") ~= next_start then
		choose(mod:get("next_start"))
	end
end

mod:command(
	"fullsolo",
	"Shows how the next start plays; /fullsolo online, record or offline changes it.",
	function(choice)
		if choice == nil then
			mod:echo(
				"%s",
				"FullSolo: the next start plays "
					.. CHOICES[next_start]
					.. (launched and "." or ". This start did not use FullSolo's launch option. " .. SETUP)
			)
			return
		end
		choose(choice)
	end
)
