---Anikio shared extension utilities (language code mapping, search decoding, image/metadata helpers).
Engines = {}

local gsub, find, match, sub = string.gsub, string.find, string.match, (string.rawsub or string.sub)
local concat = table.concat

---ISO language code -> Anikio catalog language code
local LANG_MAP = {
	all = "DIF", en = "ENG", ru = "RUS", es = "ESP", ["es-419"] = "ESP", pt = "PRT", ["pt-BR"] = "BRA", ["pt-br"] = "BRA",
	fr = "FRA", ja = "JAP", tr = "TUR", it = "ITA", vi = "VIE", de = "DEU", pl = "POL", id = "IDN", zh = "CHN",
	["zh-Hans"] = "CHN", ["zh-Hant"] = "CHN", ro = "ROU", ko = "KOR", ar = "ARA", th = "THA", uk = "UKR", ["in"] = "IDN",
	fil = "FIL", my = "MYA", bg = "BUL", cs = "CES", hu = "HUN", nl = "NLD", ms = "MSA", fa = "FAS", hi = "HIN"
}

function Engines.toParserLang(iso)
	return LANG_MAP[iso or "all"] or string.upper(iso or "DIF")
end

---Undo ParserManager's search escaping and return plain text
function Engines.decodeSearch(s)
	s = tostring(s or "")
	s = gsub(s, "%%%%", "%%")
	s = gsub(s, "+", " ")
	s = gsub(s, "%%(%x%x)", function(h)
		return string.char(tonumber(h, 16))
	end)
	return s
end

local function trim(s)
	return (gsub(gsub(s or "", "^%s+", ""), "%s+$", ""))
end

local function srcsetBest(srcset)
	local best, bestW = nil, -1
	for item in string.gmatch(srcset or "", "[^,]+") do
		local url, w = match(trim(item), "^(%S+)%s*(%d*)")
		w = tonumber(w) or 0
		if url and w >= bestW then
			best, bestW = url, w
		end
	end
	return best
end

---Jsoup-like image attribute resolution for HTML poster/cover elements
function Engines.imageFromElement(el)
	if not el then
		return nil
	end
	local attrs = {"data-src", "data-lazy-src", "data-lzl-src", "data-cfsrc", "data-original"}
	for _, a in ipairs(attrs) do
		if el:hasAttr(a) and el:attr(a) ~= "" then
			return el:attr("abs:" .. a)
		end
	end
	if el:hasAttr("srcset") and el:attr("srcset") ~= "" then
		local best = srcsetBest(el:attr("srcset"))
		if best then
			return Html.absUrl(el:attr("abs:src") ~= "" and el:attr("abs:src") or "", best)
		end
	end
	local src = el:attr("abs:src")
	if find(src, "^data:") then
		return nil
	end
	return src
end

---Formats anime metadata (studio, director, status, genres) above a synopsis
function Engines.buildInfo(info, description)
	local lines = {}
	local LS = Language and Settings and Language[Settings.Language]
	local L = (LS and (LS.ANIKIO or LS.OTAKIO)) or {}
	if info.Author and info.Author ~= "" then
		lines[#lines + 1] = (L.AUTHOR or "Studio") .. ": " .. info.Author
	end
	if info.Artist and info.Artist ~= "" and info.Artist ~= info.Author then
		lines[#lines + 1] = (L.ARTIST or "Director") .. ": " .. info.Artist
	end
	if info.Status and info.Status ~= "" then
		lines[#lines + 1] = (L.STATUS or "Status") .. ": " .. info.Status
	end
	if info.Genres and #info.Genres > 0 then
		lines[#lines + 1] = (L.GENRES or "Genres") .. ": " .. concat(info.Genres, ", ")
	end
	local head = concat(lines, "\n")
	description = trim(description or "")
	if head ~= "" and description ~= "" then
		return head .. "\n\n" .. description
	end
	return head ~= "" and head or description
end
