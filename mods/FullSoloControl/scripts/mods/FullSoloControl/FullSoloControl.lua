-- FullSoloControl: the player picks how the next start of Darktide plays in FullSolo's mod options or with
-- the chat command /fullsolo, and sees in game what FullSolo did before this start. With FullSolo's launch
-- option, Steam runs `fullsolo.py launch` before each start (tools/fullsolo.py launch): it applies the
-- choice saved in next_start, empties that file and leaves a report in last_start, which this mod shows
-- once and copies to the game log.
-- It also saves mission reward reports (reports.lua) once the player agrees, and copies them for sharing.
local mod = get_mod("FullSoloControl")
local io = Mods.lua.io -- DML binaries/mod_loader:19-33 retains io after the global is removed.
local Reports = Mods.file.dofile("FullSoloControl/scripts/mods/FullSoloControl/reports")
local LogReport = Mods.file.dofile("FullSoloControl/scripts/mods/FullSoloControl/log_report")
local VERSION = Mods.file.dofile("FullSoloControl/scripts/mods/FullSoloControl/version")

-- The game runs in binaries/. tools/fullsolo.py CONTROL, NEXT_START, LAST_START and REPORT_HEADER.
local DIR = "./../mods/FullSoloControl/"
local NEXT_START = DIR .. "next_start"
local LAST_START = DIR .. "last_start"
local REPORT_HEADER = "fullsolo-launch "
local LOAD_ORDER = "./../mods/mod_load_order.txt"
local CAPTURE_MARKER = "./../mods/FullSoloProbe/FULLSOLO_CAPTURE"
local CHOICES = { online = "online", record = "online and record your account", offline = "offline" }
local SETUP = "Set up FullSolo's launch option in Steam as FullSolo's README describes."
-- The reports, one per line, and the player's answer and share progress (Reports.parse_state).
local REPORTS = DIR .. "reward_reports.jsonl"
local REPORTS_STATE = DIR .. "reward_reports"
local REPORTS_SHOWN = "mods/FullSoloControl/reward_reports.jsonl in your Darktide folder"
-- The Google Form players paste their reports into: one paragraph answer, no sign-in.
local SHARE_URL = "https://forms.gle/NnZ8vMqxr3rrCibd6"
-- Google Forms takes about 32,000 characters per answer (reported by users; Google doesn't document a limit).
local SHARE_MAX_BYTES = 20000
-- FullSolo offers to share once this many reports have come since its last offer.
local OFFER_EVERY = 5

-- The problem report /fullsolo log copies (log_report.lua). All FullSolo mods log through the global print, so
-- watching it also catches the adapter's and the sync's lines.
local log_report = LogReport.new({
	name = "FullSolo",
	tags = { "[FullSoloOffline]", "[FullSoloControl]", "[FullSoloSync]", "[FullSoloProbe]" },
	versions = {
		"FullSolo " .. VERSION,
		"Darktide " .. tostring(APPLICATION_SETTINGS.game_version),
		rawget(_G, "FULLSOLO_OFFLINE") and "offline" or "online",
	},
	state_path = DIR .. "last_log",
})
log_report:watch(mod)
local game_print = print
print = function(message, ...)
	log_report:record((tostring(message):gsub("%%%%", "%%")))
	return game_print(message, ...)
end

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

local function show_notices()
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

-- Writes text to an open file and closes it. file:write returns the file and file:close true when they work,
-- and nil and the error otherwise.
local function write_and_close(file, text)
	local wrote, written = pcall(file.write, file, text)
	local closing, closed = pcall(file.close, file)
	return wrote and written ~= nil and closing and closed == true
end

-- Writes text and reads it back (FullSoloOffline save.lua write_verified).
local function write_file(path, text)
	local file = io.open(path, "wb")
	return file ~= nil and write_and_close(file, text) and read_file(path) == text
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

-- The mod options show the saved answer until the operative selection shows the signed-in account's (show_popup).
local reports = Reports.parse_state(read_file(REPORTS_STATE))
mod:set("reward_reports", reports.consent == "yes")

-- The signed-in account, as ProgressionManager._parse_report finds it (progression_manager.lua:205-208), or nil
-- before sign-in, when the player manager holds "no_account_id" (player_manager.lua:11).
local function signed_in_account()
	local ok, account_id = pcall(function()
		return Managers.player:player(Network.peer_id(), 1):account_id()
	end)
	if ok and type(account_id) == "string" and account_id ~= "" and account_id ~= "no_account_id" then
		return account_id
	end
	return nil
end

-- The answer counts only for the account that gave it, so another account on the same game is asked again.
local function consent_of(account_id)
	return account_id ~= nil and reports.account == account_id and reports.consent or nil
end

local function plural(count, noun)
	return count .. " " .. noun .. (count == 1 and "" or "s")
end

local function save_reports_state()
	if write_file(REPORTS_STATE, Reports.format_state(reports)) then
		return true
	end
	notify(
		"FullSolo could not save how far you shared your mission reports: it cannot write " .. REPORTS_STATE .. ".",
		true
	)
	return false
end

-- Saving starts only once the answer is saved, so a start that cannot save it never saves reports unasked.
-- Stopping takes effect at once. Returns whether the answer was saved.
local function set_consent(consent)
	local account_id = signed_in_account()
	if consent == "yes" and not account_id then
		notify("FullSolo can save mission reports only once you are signed in.", true)
		mod:set("reward_reports", false)
		return false
	end
	local previous, previous_account = reports.consent, reports.account
	-- Without an account, stopping applies to the account that answered last.
	reports.consent, reports.account = consent, account_id or reports.account
	local saved = write_file(REPORTS_STATE, Reports.format_state(reports))
	if not saved and consent == "yes" then
		reports.consent, reports.account = previous, previous_account
		notify(
			"FullSolo doesn't save mission reports: it cannot write " .. REPORTS_STATE .. " to keep your answer.",
			true
		)
	elseif not saved then
		notify(
			"FullSolo stopped saving mission reports for this start, but it cannot write "
				.. REPORTS_STATE
				.. ", so it saves them again after a restart.",
			true
		)
	end
	mod:set("reward_reports", reports.consent == "yes")
	log("REPORTS consent=" .. tostring(reports.consent) .. " saved=" .. tostring(saved))
	return saved
end

-- The mechanism manager's mechanism name and data (mechanism_manager.lua:158-160,398-400; the data holds the
-- circumstance and side mission, mechanism_adventure.lua:155-185) and the session the client is connected to
-- (connection_manager.lua:336-342), or nil without them.
local function mechanism()
	local ok, name, data, session_id = pcall(function()
		return Managers.mechanism:mechanism_name(),
			Managers.mechanism:mechanism_data(),
			Managers.connection:session_id()
	end)
	return ok and { name = name, data = data, session_id = session_id } or nil
end

-- The session of the last report saved at this start, so a report the game parses twice is saved once.
local last_session_id = nil

local function save_report(eor, account_id)
	-- A new GUID for the report's id, as the game makes one for each backend request (state_game.lua:207).
	local made, guid = pcall(function()
		return Application.guid()
	end)
	local built, reason =
		Reports.build(eor, account_id, APPLICATION_SETTINGS.game_version, mechanism(), Reports.report_id(made and guid))
	if not built then
		log("REPORT skipped: " .. reason)
		return
	end
	if eor.sessionId ~= nil and eor.sessionId == last_session_id then
		log("REPORT skipped: already saved")
		return
	end
	local file = io.open(REPORTS, "ab")
	if not (file and write_and_close(file, cjson.encode(built) .. "\n")) then
		notify("FullSolo could not save this mission's report: it cannot write " .. REPORTS .. ".", true)
		return
	end
	last_session_id = eor.sessionId
	local waiting = math.max(0, Reports.count(read_file(REPORTS) or "") - reports.shared)
	log("REPORT saved mission=" .. tostring(built.mission.missionName) .. " waiting=" .. waiting)
	notify("FullSolo saved what this mission paid you. Reports not shared yet: " .. waiting .. ".")
end

-- The client's end-of-round report of an online mission (progression_manager.lua:71-108). Dummy reports, which
-- SoloPlay and other local sessions get (:168-192, :1262-1394), and offline starts hold FullSolo's or the game's
-- own numbers, not what Fatshark's servers paid.
mod:hook_safe("ProgressionManager", "_parse_report", function(self, eor)
	if rawget(_G, "FULLSOLO_OFFLINE") or self._session_report_is_dummy then
		return
	end
	local account_id = signed_in_account()
	if consent_of(account_id) ~= "yes" then
		return
	end
	local ok, err = pcall(save_report, eor, account_id)
	if not ok then
		log("REPORT error " .. tostring(err))
	end
end)

-- At most one popup per online start, at the operative selection: the question whether to save reports until
-- the signed-in account answers it, then an offer to share once OFFER_EVERY reports have come since the last
-- offer. Sharing adds a popup that asks whether the player submitted the form.
local popup_due = not rawget(_G, "FULLSOLO_OFFLINE") and installed_mode() ~= "offline"
local popup_id = nil

local function open_popup(kind, context)
	-- ui_manager.lua:1472-1512 queues the popup and hands its id to the callback.
	local ok, err = pcall(Managers.event.trigger, Managers.event, "event_show_ui_popup", context, function(id)
		popup_id = id
	end)
	log("REPORTS popup=" .. kind .. (ok and "" or " error " .. tostring(err)))
end

local function option(text, callback, hotkey)
	-- Options take unlocalized text with no_localization (constant_element_popup_handler.lua:513-522).
	return {
		text = text,
		no_localization = true,
		close_on_pressed = true,
		hotkey = hotkey,
		callback = function()
			popup_id = nil
			callback()
		end,
	}
end

-- Asks whether the player submitted the copied reports. Only Submitted counts them as shared, so the next share
-- offers them again until then.
local function confirm_shared(count, total)
	open_popup("confirm", {
		title_text_unlocalized = "FullSolo: did you submit your reports?",
		description_text_unlocalized = "Switch to your web browser, paste the "
			.. plural(count, "mission report")
			.. " into the form and submit it, then choose Submitted. If you choose Not yet, FullSolo offers the same "
			.. "reports next time.",
		options = {
			option("Submitted", function()
				reports.shared = reports.shared + count
				reports.offered = math.max(reports.offered, total)
				save_reports_state()
				log("REPORTS submitted=" .. count)
			end),
			option("Not yet", function() end, "back"),
		},
	})
end

-- Copies the reports not shared yet, as many as fit into one form, and opens the form. The player pastes the
-- reports and submits the form; FullSolo sends them nowhere.
local function share()
	-- A second share would replace the copied reports while the first one's confirmation still waits.
	if popup_id then
		notify("Answer FullSolo's open popup first.")
		return
	end
	local text = read_file(REPORTS) or ""
	local total = Reports.count(text)
	if reports.shared > total then
		-- The player emptied or replaced the file.
		reports.shared = 0
	end
	local batch, count, left = Reports.batch(text, reports.shared, SHARE_MAX_BYTES)
	if count == 0 and left > 0 then
		notify(
			"FullSolo cannot share line "
				.. reports.shared + 1
				.. " of "
				.. REPORTS_SHOWN
				.. ": it is too long for the form. Delete that line to share the reports after it.",
			true
		)
		return
	elseif count == 0 then
		notify("FullSolo has no new mission reports to share.")
		return
	end
	-- The game's text inputs copy with Clipboard.put and read its result (text_input_pass_templates.lua:411-417).
	local ok, copied = pcall(Clipboard.put, batch)
	if not (ok and copied) then
		notify("FullSolo could not copy the reports. They are in " .. REPORTS_SHOWN .. ".", true)
		return
	end
	-- The system browser, as the game opens pages without the Steam overlay (web_browser.lua:6-12). In the overlay
	-- the form took the paste but did nothing on Send, and Steam's browser log showed the page's dialogs cancelled.
	local opened = pcall(function()
		Application.open_url_in_browser(SHARE_URL)
	end)
	log("REPORTS copied=" .. count .. " left=" .. left .. " browser=" .. tostring(opened))
	notify(
		"FullSolo copied "
			.. plural(count, "mission report")
			.. " and opened the form in your web browser, behind the game. Switch to it with Alt+Tab, paste the "
			.. "reports and submit the form. If no browser opened, the form is at "
			.. SHARE_URL
			.. "."
			.. (left > 0 and " " .. left .. " more go with the next share." or "")
	)
	if not popup_id then
		confirm_shared(count, total)
	end
end

local function popup_context(kind)
	if kind == "ask" then
		return {
			title_text_unlocalized = "FullSolo: save what online missions pay you?",
			description_text_unlocalized = "FullSolo's offline rewards are fitted to what online missions paid, "
				.. "and many difficulties and modes still have too few examples.\n\nIf you agree, FullSolo saves a "
				.. "short report after each online mission: the mission, difficulty, circumstance, result, team size "
				.. "and game version, and the experience, currency, mastery, items and Havoc rank it gave you. It "
				.. "leaves out names, your account's ids and its totals.\n\nFullSolo doesn't send the reports "
				.. "anywhere. When it offers to share them, or when you type /fullsolo share, it copies them and "
				.. "opens a web form to paste them into. You can't take back reports you have submitted. You can "
				.. "change your answer in Mod Options, FullSolo.",
			options = {
				option("Save reports", function()
					set_consent("yes")
				end),
				option("No thanks", function()
					set_consent("no")
				end, "back"),
			},
		}
	end
	local total = Reports.count(read_file(REPORTS) or "")
	local function offered()
		reports.offered = math.max(reports.offered, total)
	end
	return {
		title_text_unlocalized = "FullSolo: share your mission reports?",
		description_text_unlocalized = "FullSolo saved "
			.. plural(total - reports.shared, "mission report")
			.. " you haven't shared. Share copies them and opens a web form; paste them into it and submit it."
			.. "\n\nThe reports are in "
			.. REPORTS_SHOWN
			.. ".",
		options = {
			option("Share", share),
			option("Not now", function()
				offered()
				save_reports_state()
			end, "back"),
			option("Stop saving reports", function()
				offered()
				set_consent("no")
			end),
		},
	}
end

-- Waits until the main menu view is up with no popup or news view over it (ui_manager.lua:687-693,
-- 1464-1470; main_menu_background_view.lua:39 opens main_menu_view; main_menu_view.lua:602-610 news).
local function show_popup()
	local ui = Managers.ui
	if
		not popup_due
		or not ui
		or ui:handling_popups()
		or not ui:view_active("main_menu_view")
		or ui:is_view_closing("main_menu_view")
		or ui:view_active("news_view")
	then
		return
	end
	popup_due = false
	local account_id = signed_in_account()
	if not account_id then
		return
	end
	local consent = consent_of(account_id)
	mod:set("reward_reports", consent == "yes")
	local total = Reports.count(read_file(REPORTS) or "")
	if consent == nil then
		open_popup("ask", popup_context("ask"))
	elseif consent == "yes" and total > reports.shared and total - reports.offered >= OFFER_EVERY then
		open_popup("share", popup_context("share"))
	end
end

-- A popup left open outlives the main menu (state_main_menu.lua:610-635; ui_manager.lua:1522-1526). Unanswered,
-- it comes again at the next start.
mod:hook_safe("StateMainMenu", "on_exit", function()
	if popup_id then
		Managers.event:trigger("event_remove_ui_popup", popup_id)
		popup_id = nil
		log("REPORTS popup removed: the main menu closed")
	end
end)

mod.update = function()
	show_notices()
	show_popup()
end

-- DMF calls this when the player changes a setting in the mod options (dmf settings.lua DMFMod:set).
mod.on_setting_changed = function(setting_id)
	if setting_id == "next_start" and mod:get("next_start") ~= next_start then
		choose(mod:get("next_start"))
	elseif setting_id == "reward_reports" then
		local consent = mod:get("reward_reports") and "yes" or "no"
		if consent ~= consent_of(signed_in_account()) and set_consent(consent) then
			notify(
				consent == "yes" and "FullSolo saves what your online missions pay you."
					or "FullSolo stopped saving mission reports. The saved ones stay in " .. REPORTS_SHOWN .. "."
			)
		end
	end
end

mod:command(
	"fullsolo",
	"Shows how the next start plays; /fullsolo online, record or offline changes it; /fullsolo share copies "
		.. "your mission reports and opens the form to share them; /fullsolo log copies a log report to paste into "
		.. "a bug report.",
	function(choice)
		if choice == "log" then
			local copied, message = log_report:share()
			notify(message, not copied)
			return
		end
		if choice == "share" then
			share()
			return
		end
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
