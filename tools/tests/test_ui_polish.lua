-- Unit tests for UI/UX polish: themes, contrast, all 16 localizations, slimmed engines,
-- Settings migration ("Otakio" -> "Anikio" & legacy manga keys), formatting & UI primitives.
local root = arg and arg[1] or "."

local function eq(a, b, msg)
	if a ~= b then
		error((msg or "assertion failed") .. ": expected " .. tostring(b) .. ", got " .. tostring(a), 2)
	end
end

local function assertTrue(v, msg)
	if not v then error(msg or "expected true", 2) end
end

-- Stubs for Vita APIs
Color = {
	new = function(r, g, b, a)
		return { r = r, g = g, b = b, a = a or 255 }
	end,
	getR = function(c) return c.r end,
	getG = function(c) return c.g end,
	getB = function(c) return c.b end,
	getA = function(c) return c.a end
}
Graphics = {
	fillRect = function() end,
	drawLine = function() end,
	fillCircle = function() end,
	drawImage = function() end,
	drawPartialImage = function() end,
	drawImageExtended = function() end,
	drawScaleImage = function() end,
	loadImage = function() return {} end
}
Image = {
	new = function(_, img) return { e = img, Width = 16, Height = 16 } end
}
Console = { write = function() end }
Font = {
	print = function() end,
	getTextWidth = function(_, s) return #tostring(s) * 8 end,
	setPixelSizes = function() end,
	load = function() return 1 end
}
FONT12, FONT13, FONT14, FONT16, FONT20, FONT26, BONT16, BONT30 = 1, 2, 3, 4, 5, 6, 7, 8
Timer = {
	new = function() return { t = 0 } end,
	getTime = function(t) return t.t end,
	reset = function(t) t.t = 0 end
}
FREAD, FWRITE, FCREATE = 1, 2, 3
local fakeSettingsText = [[Settings = {
	Theme = "Otakio",
	Language = "English",
	ReaderDirection = "LEFT",
	WebtoonLR = "PAGE",
	LeftStickDeadZone = 30,
	SaveImageFormat = "jpg",
	PlayerAspect = "Fill",
	SubSize = "Large",
	SubStyle = "Outline",
	ShowPlayerStats = true
}]]
System = {
	doesFileExist = function(p) return p == "ux0:data/anikio/settings.ini" end,
	doesDirExist = function() return true end,
	createDirectory = function() end,
	deleteFile = function() end,
	openFile = function(p) return { path = p } end,
	sizeFile = function() return #fakeSettingsText end,
	readFile = function() return fakeSettingsText end,
	writeFile = function() end,
	closeFile = function() end,
	getLanguage = function() return 1 end
}
RemoveDirectory = function() end
CreateDirectory = function() end
CopyFile = function() end
StringToFile = function() end
SCE_CTRL_CROSS, SCE_CTRL_CIRCLE, SCE_CTRL_SQUARE, SCE_CTRL_TRIANGLE = 1, 2, 4, 8
SCE_CTRL_UP, SCE_CTRL_DOWN, SCE_CTRL_LEFT, SCE_CTRL_RIGHT = 16, 32, 64, 128
SCE_CTRL_LTRIGGER, SCE_CTRL_RTRIGGER, SCE_CTRL_START, SCE_CTRL_SELECT = 256, 512, 1024, 2048

-- Load language system (language.lua calls loadlib("lang_*"))
local origDofile = dofile
dofile = function(path)
	if type(path) == "string" and path:sub(1, 5) == "app0:" then
		path = root .. "/source/" .. path:sub(6)
	end
	return origDofile(path)
end
function loadlib(name)
	return dofile("app0:assets/libs/" .. name .. ".lua")
end

-- 1. Localization tests across all 16 languages
dofile("app0:assets/libs/language.lua")
local expectedLangs = {
	"English", "Russian", "Spanish", "PortugueseBR", "French", "German", "Italian", "Japanese",
	"ChineseSimplified", "ChineseTraditional", "Korean", "Indonesian", "Vietnamese", "Thai", "Turkish", "Polish"
}
local forbiddenPatterns = { "garryth69", "otakio%-extensions", "noboru", "keiyoushi", "mihon", "otakio" }

local function checkKeys(ref, tbl, prefix, langName)
	for k, v in pairs(ref) do
		local path = prefix .. "." .. tostring(k)
		if type(v) == "table" then
			assertTrue(type(tbl[k]) == "table", langName .. " missing table " .. path)
			checkKeys(v, tbl[k], path, langName)
		else
			assertTrue(tbl[k] ~= nil, langName .. " missing key " .. path)
			if type(tbl[k]) == "string" then
				local low = tbl[k]:lower()
				for _, pat in ipairs(forbiddenPatterns) do
					if low:find(pat) then
						error(langName .. " contains stale branding (" .. pat .. ") at " .. path .. ": " .. tbl[k])
					end
				end
			end
		end
	end
end

for _, langName in ipairs(expectedLangs) do
	local t = Language[langName]
	assertTrue(t ~= nil, "language loaded: " .. langName)
	assertTrue(type(t.ANIKIO) == "table", langName .. " defines ANIKIO table")
	eq(t.OTAKIO, t.ANIKIO, langName .. " keeps OTAKIO compatibility alias")
	checkKeys(Language.English, t, langName, langName)
end
print("  [ok] 16 languages verified (complete keys, ANIKIO/OTAKIO alias, zero stale branding)")

-- 2. Themes & WCAG contrast verification
dofile("app0:assets/libs/themes.lua")
local expectedThemes = { "Anikio", "Amethyst", "AMOLED", "Dark", "Ocean", "Matcha", "Crimson", "Sakura", "Light" }
local requiredTokens = {
	"COLOR_BACK", "COLOR_RAIL", "COLOR_SURFACE", "COLOR_SURFACE2", "COLOR_PANEL", "COLOR_FONT", "COLOR_SUBFONT",
	"COLOR_DIVIDER", "COLOR_COVER", "COLOR_ACCENT", "COLOR_ACCENT_SOFT", "COLOR_ON_ACCENT",
	"COLOR_DANGER", "COLOR_SUCCESS", "COLOR_WARNING"
}

local function relLum(c)
	local function chan(v)
		local s = (v or 0) / 255
		return s <= 0.03928 and (s / 12.92) or (((s + 0.055) / 1.055) ^ 2.4)
	end
	return 0.2126 * chan(c.r) + 0.7152 * chan(c.g) + 0.0722 * chan(c.b)
end

local function contrastRatio(c1, c2)
	local l1, l2 = relLum(c1), relLum(c2)
	if l1 < l2 then l1, l2 = l2, l1 end
	return (l1 + 0.05) / (l2 + 0.05)
end

for _, name in ipairs(expectedThemes) do
	local th = Themes[name]
	assertTrue(th ~= nil, "theme exists: " .. name)
	for _, tok in ipairs(requiredTokens) do
		assertTrue(th[tok] ~= nil, name .. " defines token " .. tok)
	end
	local crBack = contrastRatio(th.COLOR_FONT, th.COLOR_BACK)
	local crSurf = contrastRatio(th.COLOR_FONT, th.COLOR_SURFACE)
	local crAcc = contrastRatio(th.COLOR_ON_ACCENT, th.COLOR_ACCENT)
	assertTrue(crBack >= 4.5, name .. " FONT/BACK contrast too low: " .. tostring(crBack))
	assertTrue(crSurf >= 4.5, name .. " FONT/SURFACE contrast too low: " .. tostring(crSurf))
	assertTrue(crAcc >= 2.8, name .. " ON_ACCENT/ACCENT contrast too low: " .. tostring(crAcc))
end
for k, v in pairs(Themes.Anikio) do _G[k] = v end
eq(GetThemes()[1], "Anikio", "GetThemes()[1] is Anikio")
eq(#GetThemes(), 9, "GetThemes() returns 9 themes")
print("  [ok] 9 themes verified (all tokens present & contrast ratios pass)")

-- 3. Slimmed Engines helpers
dofile("app0:assets/libs/engines.lua")
eq(Engines.toParserLang("en"), "ENG", "toParserLang('en') -> ENG")
eq(Engines.toParserLang("ja"), "JAP", "toParserLang('ja') -> JAP")
eq(Engines.toParserLang("pt-BR"), "BRA", "toParserLang('pt-BR') -> BRA")
eq(Engines.toParserLang(nil), "DIF", "toParserLang(nil) -> DIF")
eq(Engines.decodeSearch("solo+leveling%20s2"), "solo leveling s2", "decodeSearch decodes + and %xx")
local built = Engines.buildInfo({ Author = "Madhouse", Status = "Ongoing", Genres = { "Fantasy", "Adventure" } }, "Journey beyond.")
assertTrue(built:find("Studio: Madhouse", 1, true) ~= nil, "buildInfo includes Studio")
assertTrue(built:find("Fantasy, Adventure", 1, true) ~= nil, "buildInfo includes Genres")
assertTrue(built:find("Journey beyond.", 1, true) ~= nil, "buildInfo includes description")
print("  [ok] slimmed engines.lua helpers verified")

-- 4. Formatting & UI helpers
string.rawsub = string.sub
dofile("app0:assets/libs/utils.lua")
dofile("app0:assets/libs/globals.lua")
for k, v in pairs(Themes.Anikio) do _G[k] = v end
dofile("app0:assets/libs/ui.lua")
eq(FormatDurationSec(0), "00:00", "FormatDurationSec(0)")
eq(FormatDurationSec(65), "01:05", "FormatDurationSec(65)")
eq(FormatDurationSec(3661), "1:01:01", "FormatDurationSec(3661)")
eq(FormatDurationMs(95000), "01:35", "FormatDurationMs(95000)")
eq(BytesToStr(512), "512 B", "BytesToStr(512)")
eq(BytesToStr(1536), "1.5 KB", "BytesToStr(1536)")
eq(BytesToStr(5 * 1024 * 1024), "5.0 MB", "BytesToStr(5 MB)")
local anime = CreateAnime("Frieren", "/frieren", "https://img/f.jpg", "TEST", "/frieren")
eq(anime.Name, "Frieren", "CreateAnime creates anime record")
eq(UI.ellipsize(FONT16, "Hello", 200), "Hello", "UI.ellipsize keeps short string")
local trimmed = UI.ellipsize(FONT16, "A very long anime title that exceeds the limit", 80)
assertTrue(trimmed:find("…", 1, true) ~= nil or trimmed:find("...", 1, true) ~= nil, "UI.ellipsize trims long string: " .. tostring(trimmed))
-- Ensure new UI drawing helpers run cleanly without throwing
UI.progress(10, 10, 200, 6, 0.5)
UI.progressIndeterminate(10, 20, 200, 6, 500)
local pw = UI.pill(10, 30, "720p", COLOR_ACCENT, COLOR_ON_ACCENT, FONT12)
assertTrue(pw > 32, "UI.pill returns positive pill width")
print("  [ok] globals formatting & UI primitives verified")

-- 5. Settings migration: "Otakio" -> "Anikio" & legacy manga keys safely ignored
dofile("app0:assets/libs/config.lua")
Database = { SORT_MODES = { "Date added", "A-Z", "Z-A", "Unread", "Last read", "Latest chapter" }, FILTERS = { "All", "Unread", "Downloaded", "Completed" } }
GetParserLanguages = function() return { "DIF", "ENG", "JAP" } end
Notifications = { push = function() end }
Dialog = { confirm = function() end }
Threads = { update = function() end }
Net = { setTimeout = function() end, setProxy = function() end }
CatalogModes = { setLanguage = function() end }
dofile("app0:assets/libs/settings.lua")
Settings.load()
eq(Settings.Theme, "Anikio", "Settings.load migrates saved Theme = 'Otakio' to 'Anikio'")
eq(Settings.PlayerAspect, "Fill", "Settings.load restores PlayerAspect")
eq(Settings.SubSize, "Large", "Settings.load restores SubSize")
eq(Settings.SubStyle, "Outline", "Settings.load restores SubStyle")
eq(Settings.ShowPlayerStats, true, "Settings.load restores ShowPlayerStats")
eq(Settings.ReaderDirection, nil, "Settings.load drops legacy ReaderDirection")
eq(Settings.WebtoonLR, nil, "Settings.load drops legacy WebtoonLR")
eq(Settings.LeftStickDeadZone, nil, "Settings.load drops legacy LeftStickDeadZone")
print("  [ok] Settings migration & legacy key cleanup verified")

print("test_ui_polish.lua: ALL PASSED")
