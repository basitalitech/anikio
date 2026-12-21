---Interface languages. Each one lives in lang_<code>.lua; English is the reference and
---fills any key another language doesn't translate.
Language = {}
for _, code in ipairs({"en", "pt", "es", "fr", "de", "it", "ru", "ja", "zhs", "zht", "ko", "id", "vi", "th", "tr", "pl"}) do
	loadlib("lang_" .. code)
end

local ORDER = {"English", "PortugueseBR", "Spanish", "French", "German", "Italian", "Russian", "Japanese", "ChineseSimplified", "ChineseTraditional", "Korean",
	"Indonesian", "Vietnamese", "Thai", "Turkish", "Polish"}
local NATIVE = {English = "English", PortugueseBR = "Português (Brasil)", Spanish = "Español", French = "Français", German = "Deutsch", Italian = "Italiano", Russian = "Русский", Japanese = "日本語", ChineseSimplified = "简体中文", ChineseTraditional = "繁體中文",
	Korean = "한국어", Indonesian = "Bahasa Indonesia", Vietnamese = "Tiếng Việt", Thai = "ไทย", Turkish = "Türkçe", Polish = "Polski"}
local SYSTEM = {English = "System", PortugueseBR = "Sistema", Spanish = "Sistema", French = "Système", German = "System", Italian = "Sistema", Russian = "Системный", Japanese = "システム", ChineseSimplified = "系统", ChineseTraditional = "系統",
	Korean = "시스템", Indonesian = "Sistem", Vietnamese = "Hệ thống", Thai = "ระบบ", Turkish = "Sistem", Polish = "Systemowy"}

---LanguageNames[lang][lang] is the native name, LanguageNames.English[lang] the English one
LanguageNames = {English = {PortugueseBR = "Portuguese (Brazil)", Spanish = "Spanish", French = "French", German = "German", Italian = "Italian", Russian = "Russian", Japanese = "Japanese", ChineseSimplified = "Chinese (Simplified)", ChineseTraditional = "Chinese (Traditional)",
	Korean = "Korean", Indonesian = "Indonesian", Vietnamese = "Vietnamese", Thai = "Thai", Turkish = "Turkish", Polish = "Polish"}}
for _, name in ipairs(ORDER) do
	LanguageNames[name] = LanguageNames[name] or {}
	LanguageNames[name][name] = NATIVE[name]
	LanguageNames[name].Default = SYSTEM[name]
end
LanguageNames.English.English = "English"

local function fallback(t, ref)
	for k, v in pairs(ref) do
		if type(v) == "table" then
			if type(t[k]) ~= "table" then
				t[k] = {}
			end
			fallback(t[k], v)
		end
	end
	setmetatable(t, {__index = ref})
end

if Language.English and Language.English.ANIKIO and not Language.English.OTAKIO then
	Language.English.OTAKIO = Language.English.ANIKIO
end

for _, name in ipairs(ORDER) do
	if name ~= "English" then
		local t = Language[name]
		if t then
			if t.OTAKIO and not t.ANIKIO then
				t.ANIKIO = t.OTAKIO
			end
			fallback(t, Language.English)
			t.OTAKIO = t.ANIKIO
		end
	end
end

-- PS Vita system language ids (sceAppUtil): 0 Japanese, 1/18 English, 2 French, 3 Spanish, 4 German, 5 Italian, 7/17 Portuguese,
-- 8 Russian, 9 Korean, 10 Chinese (Traditional), 11 Chinese (Simplified), 16 Polish, 19 Turkish (Indonesian, Vietnamese and
-- Thai are not system languages of the Vita: they are picked in More > Language)
local SYSTEM_LANGUAGE = {[0] = "Japanese", [2] = "French", [3] = "Spanish", [4] = "German", [5] = "Italian", [7] = "PortugueseBR", [8] = "Russian", [9] = "Korean", [10] = "ChineseTraditional", [11] = "ChineseSimplified", [16] = "Polish", [17] = "PortugueseBR", [19] = "Turkish"}
local systemName = SYSTEM_LANGUAGE[System.getLanguage()] or "English"
Language.Default = Language[systemName]
LanguageNames.Default = {Default = SYSTEM[systemName] .. " (" .. NATIVE[systemName] .. ")"}
LanguageNames.English.Default = "System"

---Name of the language selected by the system ("Default" resolves to it)
function GetSystemLanguageName()
	return systemName
end
