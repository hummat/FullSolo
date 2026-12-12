-- DMF options with localization off: title, tooltip and option texts are shown as written
-- (dmf/scripts/mods/dmf/modules/core/options.lua:94-103,293-304).
return {
	name = "FullSolo",
	description = "Choose whether the next start of Darktide plays online or offline. FullSolo's launch option in "
		.. "Steam applies the choice; FullSolo's README describes how to set it up.",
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
		},
	},
}
