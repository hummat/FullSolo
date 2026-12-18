-- DMF options with localization off: title, tooltip and option texts are shown as written
-- (dmf/scripts/mods/dmf/modules/core/options.lua:94-103,293-304).
return {
	name = "FullSolo",
	description = "Choose whether the next start of Darktide plays online or offline. FullSolo's launch option in "
		.. "Steam applies the choice; FullSolo's README describes how to set it up. FullSolo can also save what "
		.. "online missions pay you, for you to share.",
	is_togglable = false,
	options = {
		widgets = {
			{
				setting_id = "next_start",
				type = "dropdown",
				localize = false,
				title = "Next start",
				tooltip = "How Darktide plays when you next start it from Steam with FullSolo's launch option. "
					.. "Online and record your account also saves a recording for new offline data, as FullSolo "
					.. "does by itself after a game update.",
				default_value = "online",
				options = {
					{ text = "Online", value = "online" },
					{ text = "Online and record your account", value = "record" },
					{ text = "Offline", value = "offline" },
				},
			},
			{
				setting_id = "reward_reports",
				type = "checkbox",
				localize = false,
				title = "Save mission reports",
				tooltip = "After each online mission, FullSolo saves what it paid you, without names or ids. Sharing "
					.. "these reports helps FullSolo's offline rewards match online play. FullSolo doesn't send them "
					.. "anywhere: /fullsolo share copies them and opens a GitHub page to paste them into.",
				default_value = false,
			},
		},
	},
}
