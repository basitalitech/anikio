Settings = {
	Language = "Default",
	Theme = "Anikio",
	Version = Config.VERSION,
	NSFW = false,
	KeyType = "EU",
	HideInOffline = true,
	SkipFontLoad = false,
	ParserLanguage = "DIF",
	LibrarySorting = "Date added",
	ChapterSorting = "1->N",
	RefreshLibAtStart = false,
	SilentDownloads = false,
	UseProxy = false,
	ProxyIP = "192.168.0.1",
	ProxyPort = "8080",
	UseProxyAuth = false,
	ProxyAuth = "login:password",
	ConnectionTime = 10,
	FavouriteParsers = {},
	SaveDataPath = "ux0",
	LoadSummary = true,
	ImageProxy = "Auto",
	AutoBackup = 7, -- days between automatic backups (0: off)
	AutoUpdateExtensions = false,
	CheckExtUpdatesAtStart = true,
	AppAutoUpdate = true,
	AutoDownloadNew = false,
	Incognito = false,
	LibraryFilter = "All",
	Categories = {},
	ExtLanguages = {},
	ExtLangGroups = 2,
	ShowFPS = false,
	UIFontSize = "Normal",
	-- Anikio player defaults (persisted across sessions & PlayerSheet)
	MaxVideoHeight = 720,
	SkipIntroSeconds = 85,
	SeekStepSeconds = 10,
	AutoPlayNext = true,
	PlayerAspect = "Fit",
	SubSize = "Medium",
	SubStyle = "Box",
	NightDimmer = 0,
	ShowPlayerStats = false
}

NSFWLock = System.doesFileExist("ux0:data/anikio/.lock")

local settingsDefaults = table.clone(Settings)

local settings = Settings

local cross = SCE_CTRL_CROSS
local circle = SCE_CTRL_CIRCLE
local writeFile = System.writeFile
local closeFile = System.closeFile
local deleteFile = System.deleteFile
local openFile = System.openFile
local readFile = System.readFile
local sizeFile = System.sizeFile
local doesFileExist = System.doesFileExist
local doesDirExist = System.doesDirExist

---Sets colors from Themes[Settings.Theme] to their values
local function setTheme(name)
	if Themes[name] then
		for k, v in pairs(Themes[name]) do
			_G[k] = v
		end
	end
end

function Settings.toggleFavouriteParser(Parser)
	if Parser and Parser.ID then
		settings.FavouriteParsers[Parser.ID] = not settings.FavouriteParsers[Parser.ID] and true or nil
		ChangeNSFW()
		Settings.save()
	end
end

function Settings.getSaveDrivePath()
	if settings.SaveDataPath == "uma0" and not doesDirExist("uma0:data/anikio") then
		return "ux0"
	else
		return settings.SaveDataPath
	end
end

---Table of all available options (anime-first, no legacy manga controls)
local settingsListTree = {
	"Language",
	"ChangeUI",
	"Library",
	"Catalogs",
	"ExtensionsSettings",
	"MediaServers",
	"Trackers",
	"Reader",
	"Network",
	"Data",
	"Other",
	"About",
	Library = {
		"LibrarySorting",
		"LibraryFilter",
		"ChapterSorting",
		"EditCategories",
		"RefreshLibAtStart",
		"AutoDownloadNew"
	},
	Catalogs = {
		"ShowNSFW",
		"SourceLanguages",
		"HideInOffline",
		"PreferredCatalogLanguage"
	},
	ExtensionsSettings = {
		"ExtensionRepos",
		"CheckExtUpdatesAtStart",
		"AutoUpdateExtensions"
	},
	Reader = {
		"MaxVideoHeight",
		"SkipIntroSeconds",
		"SeekStepSeconds",
		"AutoPlayNext",
		"PlayerAspect",
		"SubSize",
		"SubStyle",
		"ShowPlayerStats",
		"Incognito"
	},
	Network = {
		"ConnectionTime",
		"ImageProxy",
		"Proxy"
	},
	Data = {
		"CreateBackup",
		"AutoBackup",
		"RestoreBackup",
		"SaveDataPath",
		"ClearLibrary",
		"ClearCache",
		"ClearAllCache",
		"ClearChapters",
		"ResetAllSettings"
	},
	Other = {
		"SwapXO",
		"UIFontSize",
		"LoadSummary",
		"SilentDownloads",
		"SkipFontLoading",
		"ShowFPS"
	},
	About = {
		"ShowVersion",
		"AppAutoUpdate",
		"CheckAppUpdate"
	}
}

---Table of current options
local settingsListCurrentNode = settingsListTree
local settingsListCurrentPath = {}
local settingsListCurrentNodeName = "MainSettingsMenu"
local settingsListCurrentPathNames = {}

local function setSetting(source, settingName, values)
	local newValue = source[settingName]
	if newValue == nil then
		return
	end
	if #values == 0 then
		settings[settingName] = newValue
	end
	for _, v in pairs(values) do
		if newValue == v then
			settings[settingName] = newValue
			return
		end
	end
	if values[newValue] then
		settings[settingName] = newValue
	end
end

local SETTINGS_SAVE_PATH = "ux0:data/anikio/settings.ini"

---Loads settings from `ux0:data/anikio/settings.ini`
function settings.load()
	if doesFileExist(SETTINGS_SAVE_PATH) then
		local fh = openFile(SETTINGS_SAVE_PATH, FREAD)
		local suc = load("local " .. readFile(fh, sizeFile(fh)) .. " return Settings")
		if suc then
			local new = suc()
			if type(new) == "table" then
				setSetting(new, "Language", Language)
				if Language[settings.Language] == nil then
					settings.Language = "Default"
				end
				if NSFWLock then
					setSetting(new, "NSFW", { false })
					if settingsListTree and settingsListTree.Catalogs and settingsListTree.Catalogs[1] then
						table.remove(settingsListTree.Catalogs, 1)
						for k in pairs(Language) do
							Language[k].SETTINGS_DESCRIPTION.Catalogs = nil
						end
					end
				else
					setSetting(new, "NSFW", { true, false })
				end
				setSetting(new, "SkipFontLoad", { true, false })
				setSetting(new, "KeyType", { "JP", "EU" })
				setSetting(new, "HideInOffline", { true, false })
				-- Migrate legacy default "Otakio" theme seamlessly to "Anikio"
				if new.Theme == "Otakio" then
					new.Theme = "Anikio"
				end
				setSetting(new, "Theme", Themes)
				setSetting(new, "ChapterSorting", { "1->N", "N->1" })
				setSetting(new, "RefreshLibAtStart", { true, false })
				setSetting(new, "SilentDownloads", { true, false })
				setSetting(new, "UseProxy", { true, false })
				setSetting(new, "ProxyIP", {})
				setSetting(new, "ProxyPort", {})
				setSetting(new, "UseProxyAuth", { true, false })
				setSetting(new, "ProxyAuth", {})
				setSetting(new, "ConnectionTime", {})
				setSetting(new, "FavouriteParsers", {})
				setSetting(new, "SaveDataPath", { "ux0", "uma0" })
				setSetting(new, "LoadSummary", { true, false })
				setSetting(new, "LibrarySorting", Database.SORT_MODES)
				setSetting(new, "LibraryFilter", Database.FILTERS)
				setSetting(new, "ImageProxy", { "Auto", "Off" })
				setSetting(new, "AutoBackup", { 0, 1, 3, 7 })
				setSetting(new, "AutoUpdateExtensions", { true, false })
				setSetting(new, "CheckExtUpdatesAtStart", { true, false })
				setSetting(new, "AppAutoUpdate", { true, false })
				setSetting(new, "AutoDownloadNew", { true, false })
				setSetting(new, "Incognito", { true, false })
				setSetting(new, "ShowFPS", { true, false })
				setSetting(new, "UIFontSize", UI_TEXT_SIZES)
				setSetting(new, "MaxVideoHeight", { 360, 480, 720 })
				setSetting(new, "SkipIntroSeconds", { 30, 60, 80, 85, 90, 120 })
				setSetting(new, "SeekStepSeconds", { 5, 10, 15, 30 })
				setSetting(new, "AutoPlayNext", { true, false })
				setSetting(new, "PlayerAspect", { "Fit", "Fill", "16:9", "4:3" })
				setSetting(new, "SubSize", { "Small", "Medium", "Large" })
				setSetting(new, "SubStyle", { "Box", "Outline", "Minimal" })
				setSetting(new, "NightDimmer", { 0, 20, 40, 60 })
				setSetting(new, "ShowPlayerStats", { true, false })
				if type(new.ExtLanguages) == "table" then
					local set = {}
					for _, id in ipairs(SOURCE_LANG_GROUPS) do
						if new.ExtLanguages[id] == true then
							set[id] = true
						end
					end
					if set.other and new.ExtLangGroups ~= 2 then
						for _, id in ipairs({"ko", "id", "vi", "th", "tr", "pl"}) do
							set[id] = true
						end
					end
					settings.ExtLanguages = set
				end
				if new.ParserLanguage == "BRA" then
					new.ParserLanguage = "PRT"
				end
				setSetting(new, "ParserLanguage", GetParserLanguages())
				if type(new.Categories) == "table" then
					settings.Categories = new.Categories
				end
			end
		end
		closeFile(fh)
	end
	settings.save()
	if GenPanels then
		GenPanels()
	end
	if Network and Network.setConnectionTime then
		Network.setConnectionTime(settings.ConnectionTime or 10)
	end
	SCE_CTRL_CROSS = settings.KeyType == "JP" and circle or cross
	SCE_CTRL_CIRCLE = settings.KeyType == "JP" and cross or circle
	if not Themes[settings.Theme] then
		settings.Theme = "Anikio"
	end
	setTheme(settings.Theme)
	if FrameStats then
		FrameStats.show = settings.ShowFPS
	end
	if ApplyUIFontSize then
		ApplyUIFontSize(settings.UIFontSize)
	end
end

---Saves settings in `ux0:data/anikio/settings.ini`
function settings.save()
	if doesFileExist(SETTINGS_SAVE_PATH) then
		deleteFile(SETTINGS_SAVE_PATH)
	end
	local fh = openFile(SETTINGS_SAVE_PATH, FCREATE)
	local copiedSettings = {}
	for k, v in pairs(settings) do
		if type(v) ~= "function" and k ~= "Version" then
			copiedSettings[k] = v
		end
	end
	local saveSettingsContent = "Settings = " .. table.serialize(copiedSettings)
	writeFile(fh, saveSettingsContent, #saveSettingsContent)
	closeFile(fh)
end

function settings.list()
	return settingsListCurrentNode
end

function settings.isTab(mode)
	return settingsListCurrentNode[mode] ~= nil
end

function settings.setTab(mode)
	if settingsListCurrentNode[mode] then
		settingsListCurrentPath[#settingsListCurrentPath + 1] = settingsListCurrentNode
		settingsListCurrentNode = settingsListCurrentNode[mode]
		settingsListCurrentPathNames[#settingsListCurrentPathNames + 1] = settingsListCurrentNodeName
		settingsListCurrentNodeName = mode
	end
end

function settings.inTab()
	return #settingsListCurrentPath > 0
end

function settings.getTab()
	return settingsListCurrentNodeName
end

function settings.back()
	if #settingsListCurrentPath > 0 then
		settingsListCurrentNode = settingsListCurrentPath[#settingsListCurrentPath]
		settingsListCurrentPath[#settingsListCurrentPath] = nil
		settingsListCurrentNodeName = settingsListCurrentPathNames[#settingsListCurrentPathNames]
		settingsListCurrentPathNames[#settingsListCurrentPathNames] = nil
	end
end

---Applies a theme by name (used by the first-run setup too)
function Settings.applyTheme(name)
	setTheme(name)
end

---"EU" = X confirms, "JP" = O confirms
function Settings.setKeyType(v)
	settings.KeyType = v
	SCE_CTRL_CROSS = v == "JP" and circle or cross
	SCE_CTRL_CIRCLE = v == "JP" and cross or circle
end

---Checklist of the source languages kept active in Extensions and Browse (none ticked = all languages)
function Settings.chooseSourceLanguages(onDone)
	local LS = Language[settings.Language]
	local L = LS.ANIKIO or LS.OTAKIO
	local EN = Language.English.ANIKIO or Language.English.OTAKIO
	local items = {}
	for _, g in ipairs(Screens.EXTENSIONS.langGroups()) do
		local set = settings.ExtLanguages
		items[#items + 1] = {label = L[g.label] or EN[g.label] or g.id, value = g.id,
			checked = type(set) == "table" and set[g.id] == true}
	end
	Dialog.checklist(LS.SETTINGS.SourceLanguages or Language.English.SETTINGS.SourceLanguages, items, function(result)
		local set = {}
		for _, item in ipairs(result) do
			if item.checked then
				set[item.value] = true
			end
		end
		settings.ExtLanguages = set
		Screens.EXTENSIONS.languagesChanged()
		settings.save()
		if onDone then
			onDone()
		end
	end)
end

---Short text of the active source languages ("EN, PT" or "All")
function Settings.sourceLanguagesText()
	local LS = Language[settings.Language]
	local L = LS.ANIKIO or LS.OTAKIO
	local out = {}
	for _, id in ipairs(SOURCE_LANG_GROUPS) do
		if type(settings.ExtLanguages) == "table" and settings.ExtLanguages[id] then
			out[#out + 1] = string.upper(id)
		end
	end
	if #out == 0 then
		return L.ALL or "All"
	end
	return table.concat(out, ", ")
end

---Table with Option Names and their Functions
SettingsFunctions = {
	SourceLanguages = function()
		Settings.chooseSourceLanguages()
	end,
	Language = function()
		local codes = {}
		for k in pairs(Language) do
			if k ~= "Default" and LanguageNames.English[k] then
				codes[#codes + 1] = k
			end
		end
		table.sort(codes)
		table.insert(codes, 1, "Default")
		local items, sel = {}, 1
		for i, k in ipairs(codes) do
			local native = LanguageNames[k] and LanguageNames[k][k] or LanguageNames.English[k]
			items[i] = {label = native, sub = native ~= LanguageNames.English[k] and LanguageNames.English[k] or nil, value = k}
			if k == settings.Language then
				sel = i
			end
		end
		Dialog.choice(Language[settings.Language].SETTINGS.Language, items, sel, function(item)
			settings.Language = item.value
			GenPanels()
			settings.save()
		end)
	end,
	SkipFontLoading = function()
		settings.SkipFontLoad = not settings.SkipFontLoad
	end,
	ChangeUI = function()
		local items, sel = {}, 1
		for i, name in ipairs(GetThemes()) do
			local t = Themes[name]
			items[i] = {label = Language[settings.Language].THEME[name] or name, value = name,
				swatches = {t.COLOR_BACK, t.COLOR_SURFACE2, t.COLOR_ACCENT}}
			if name == settings.Theme then
				sel = i
			end
		end
		-- live preview of the theme under the cursor; Circle goes back to the one in use
		Dialog.choice(Language[settings.Language].SETTINGS.ChangeUI, items, sel, function(item)
			settings.Theme = item.value
			setTheme(settings.Theme)
			settings.save()
		end, {
			onMove = function(item)
				setTheme(item.value)
			end,
			onCancel = function()
				setTheme(settings.Theme)
			end
		})
	end,
	ShowNSFW = function()
		ChangeNSFW()
		settings.NSFW = not settings.NSFW
	end,
	HideInOffline = function()
		settings.HideInOffline = not settings.HideInOffline
	end,
	ClearLibrary = function()
		Database.clear()
		Notifications.push(Language[settings.Language].NOTIFICATIONS.LIBRARY_CLEARED, nil, "success")
	end,
	ClearCache = function()
		Cache.clear()
		Notifications.push(Language[settings.Language].NOTIFICATIONS.CACHE_CLEARED, nil, "success")
	end,
	ClearAllCache = function()
		Cache.clear("all")
		if Network.clearCookies then
			pcall(Network.clearCookies)
		end
		Notifications.push(Language[settings.Language].NOTIFICATIONS.CACHE_CLEARED, nil, "success")
	end,
	ClearChapters = function()
		ChapterSaver.clear()
	end,
	SwapXO = function()
		Settings.setKeyType(table.next(settings.KeyType, { "JP", "EU" }))
	end,
	PreferredCatalogLanguage = function()
		settings.ParserLanguage = table.next(settings.ParserLanguage, GetParserLanguages())
		ChangeNSFW()
	end,
	LibrarySorting = function()
		settings.LibrarySorting = table.next(settings.LibrarySorting, Database.SORT_MODES)
		Database.touch()
	end,
	LibraryFilter = function()
		settings.LibraryFilter = table.next(settings.LibraryFilter or "All", Database.FILTERS)
		Database.touch()
	end,
	EditCategories = function()
		CategoryEditor.open()
	end,
	AutoDownloadNew = function()
		settings.AutoDownloadNew = not settings.AutoDownloadNew
	end,
	ExtensionRepos = function()
		Screens.EXTENSIONS.repoMenu()
	end,
	MediaServers = function()
		if Servers and Servers.menu then
			Servers.menu()
		end
	end,
	Trackers = function()
		if Trackers and Trackers.settingsMenu then
			Trackers.settingsMenu()
		end
	end,
	CheckExtUpdatesAtStart = function()
		settings.CheckExtUpdatesAtStart = not settings.CheckExtUpdatesAtStart
	end,
	AppAutoUpdate = function()
		settings.AppAutoUpdate = not settings.AppAutoUpdate
	end,
	AutoUpdateExtensions = function()
		settings.AutoUpdateExtensions = not settings.AutoUpdateExtensions
	end,
	Incognito = function()
		settings.Incognito = not settings.Incognito
	end,
	MaxVideoHeight = function()
		settings.MaxVideoHeight = table.next(settings.MaxVideoHeight or 720, { 360, 480, 720 })
	end,
	SkipIntroSeconds = function()
		settings.SkipIntroSeconds = table.next(settings.SkipIntroSeconds or 85, { 30, 60, 80, 85, 90, 120 })
	end,
	SeekStepSeconds = function()
		settings.SeekStepSeconds = table.next(settings.SeekStepSeconds or 10, { 5, 10, 15, 30 })
	end,
	AutoPlayNext = function()
		settings.AutoPlayNext = not (settings.AutoPlayNext ~= false)
	end,
	PlayerAspect = function()
		settings.PlayerAspect = table.next(settings.PlayerAspect or "Fit", { "Fit", "Fill", "16:9", "4:3" })
	end,
	SubSize = function()
		settings.SubSize = table.next(settings.SubSize or "Medium", { "Small", "Medium", "Large" })
	end,
	SubStyle = function()
		settings.SubStyle = table.next(settings.SubStyle or "Box", { "Box", "Outline", "Minimal" })
	end,
	ShowPlayerStats = function()
		settings.ShowPlayerStats = not settings.ShowPlayerStats
	end,
	ImageProxy = function()
		settings.ImageProxy = table.next(settings.ImageProxy or "Auto", { "Auto", "Off" })
	end,
	UIFontSize = function()
		settings.UIFontSize = table.next(settings.UIFontSize or "Normal", UI_TEXT_SIZES)
		ApplyUIFontSize(settings.UIFontSize)
	end,
	ShowFPS = function()
		settings.ShowFPS = not settings.ShowFPS
		FrameStats.show = settings.ShowFPS
	end,
	CreateBackup = function()
		Backup.create()
	end,
	AutoBackup = function()
		settings.AutoBackup = table.next(settings.AutoBackup or 7, { 7, 3, 1, 0 })
	end,
	CheckAppUpdate = function()
		AppUpdate.menuAction()
	end,
	RestoreBackup = function()
		Backup.restoreMenu()
	end,
	ChapterSorting = function()
		settings.ChapterSorting = table.next(settings.ChapterSorting, { "1->N", "N->1" })
	end,
	RefreshLibAtStart = function()
		settings.RefreshLibAtStart = not settings.RefreshLibAtStart
	end,
	ResetAllSettings = function()
		local LS = Language[Settings.Language]
		local O = LS.ANIKIO or LS.OTAKIO
		Dialog.confirm(LS.SETTINGS.ResetAllSettings, O.RESET_SETTINGS_Q or "Reset all settings to defaults?", function()
			for k, v in pairs(settingsDefaults) do
				if k ~= "FavouriteParsers" and k ~= "Language" and k ~= "Theme" and k ~= "Categories" then
					settings[k] = v
				end
			end
			Settings.setKeyType(settings.KeyType)
			ApplyUIFontSize(settings.UIFontSize)
			FrameStats.show = settings.ShowFPS
			Settings.save()
			Notifications.push(LS.NOTIFICATIONS.SETTINGS_RESET, nil, "success")
		end)
	end,
	SilentDownloads = function()
		settings.SilentDownloads = not settings.SilentDownloads
	end,
	Proxy = function(selected)
		local LS = Language[settings.Language]
		local O = LS.ANIKIO or LS.OTAKIO
		local items = {
			{label = LS.SETTINGS.UseProxy, sub = settings.UseProxy and O.YES or O.NO, value = "use"},
			{label = O.PROXY_ADDRESS, sub = settings.ProxyIP .. ":" .. settings.ProxyPort, value = "address"},
			{label = LS.SETTINGS.UseProxyAuth, sub = settings.UseProxyAuth and O.YES or O.NO, value = "useauth"},
			{label = LS.SETTINGS.ProxyAuth, sub = settings.ProxyAuth, value = "auth"}
		}
		Dialog.menu(LS.SETTINGS.Proxy, items, function(item, index)
			if item.value == "use" then
				settings.UseProxy = not settings.UseProxy
			elseif item.value == "address" then
				local value = TextInput(O.PROXY_ADDRESS, settings.ProxyIP .. ":" .. settings.ProxyPort, 64, TYPE_LATIN)
				if value then
					local host, port = value:gsub("%s", ""):match("^([^:]+):?(%d*)$")
					if host then
						settings.ProxyIP = host
						settings.ProxyPort = port ~= "" and port or settings.ProxyPort
					end
				end
			elseif item.value == "useauth" then
				settings.UseProxyAuth = not settings.UseProxyAuth
			elseif item.value == "auth" then
				local value = TextInput(LS.SETTINGS.ProxyAuth, settings.ProxyAuth, 128, TYPE_LATIN)
				if value then
					settings.ProxyAuth = value
				end
			end
			settings.save()
			SettingsFunctions.Proxy(index)
		end, selected)
	end,
	ConnectionTime = function()
		local typed = TextInput(Language[settings.Language].SETTINGS.InputValue, settings.ConnectionTime, 128, TYPE_NUMBER)
		local new_time = tonumber(typed)
		if new_time and new_time > 0 then
			settings.ConnectionTime = typed
			Network.setConnectionTime(settings.ConnectionTime or 10)
		end
		Keyboard.clear()
	end,
	SaveDataPath = function()
		settings.SaveDataPath = table.next(settings.SaveDataPath, { "ux0", "uma0" })
	end,
	LoadSummary = function()
		settings.LoadSummary = not settings.LoadSummary
	end
}
