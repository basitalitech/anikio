---HLS (.m3u8) master & media playlist parser with PS Vita H.264 variant selection.
HLS = {}

local function trim(s)
	return (s or ""):match("^%s*(.-)%s*$")
end

---Resolves `rel` against `baseUrl` (handles absolute, //, /root, and relative paths).
function HLS.resolveUrl(baseUrl, rel)
	rel = trim(rel)
	if rel == "" then
		return ""
	end
	if rel:match("^https?://") then
		return rel
	end
	if not baseUrl or baseUrl == "" then
		return rel
	end
	local scheme, host = baseUrl:match("^(https?)://([^/%?#]+)")
	if not scheme then
		return rel
	end
	if rel:sub(1, 2) == "//" then
		return scheme .. ":" .. rel
	end
	if rel:sub(1, 1) == "/" then
		return scheme .. "://" .. host .. rel
	end
	-- strip query/fragment and last path segment
	local cleanBase = baseUrl:gsub("[#%?].*$", "")
	local dir = cleanBase:match("^(https?://.*/)") or (scheme .. "://" .. host .. "/")
	return dir .. rel
end

---Parses comma-separated KEY=VALUE attributes (respecting quoted values).
local function parseAttrs(str)
	local attrs = {}
	local i, n = 1, #str
	while i <= n do
		while i <= n and (str:sub(i, i) == "," or str:sub(i, i) == " ") do
			i = i + 1
		end
		local ks, ke = str:find("^[A-Za-z0-9_%-]+=", i)
		if not ks then
			break
		end
		local key = str:sub(ks, ke - 1):upper()
		i = ke + 1
		local val
		if str:sub(i, i) == '"' then
			local q = str:find('"', i + 1, true)
			if q then
				val = str:sub(i + 1, q - 1)
				i = q + 1
			else
				val = str:sub(i + 1)
				i = n + 1
			end
		else
			local c = str:find(",", i, true)
			if c then
				val = trim(str:sub(i, c - 1))
				i = c + 1
			else
				val = trim(str:sub(i))
				i = n + 1
			end
		end
		attrs[key] = val
	end
	return attrs
end

---Returns true if a CODECS string is safe for PS Vita hardware decode (H.264 8-bit + AAC/MP3).
---Rejects HEVC (hvc1/hev1), AV1 (av01), VP9 (vp09), and H.264 High 10-bit (avc1.6e*).
function HLS.isVitaSafeCodec(codecs)
	if not codecs or codecs == "" then
		return true -- unknown codecs are assumed H.264 on web anime hosts
	end
	local low = codecs:lower()
	if low:find("hvc1", 1, true) or low:find("hev1", 1, true) or low:find("av01", 1, true) or low:find("vp09", 1, true) or low:find("vp9", 1, true) then
		return false
	end
	-- avc1.6eXXXX = High 10 Profile (Hi10P, 10-bit) -> unsupported by SceVideodec
	if low:find("avc1%.6e") then
		return false
	end
	return true
end

---Returns true if `text` looks like an HLS master playlist (contains #EXT-X-STREAM-INF).
function HLS.isMaster(text)
	return type(text) == "string" and text:find("#EXT-X-STREAM-INF", 1, true) ~= nil
end

---Parses an HLS master playlist into { variants = {...}, audio = {...}, subtitles = {...} }.
function HLS.parseMaster(text, baseUrl)
	local variants, audio, subtitles = {}, {}, {}
	local pending = nil
	for raw in (text or ""):gmatch("[^\r\n]+") do
		local line = trim(raw)
		if line == "" then
			-- skip blank lines
		elseif line:sub(1, 13) == "#EXT-X-MEDIA:" then
			local a = parseAttrs(line:sub(14))
			local t = (a.TYPE or ""):upper()
			local entry = {
				groupId = a["GROUP-ID"],
				name = a.NAME or a.LANGUAGE or "Track",
				lang = a.LANGUAGE or "",
				default = (a.DEFAULT or ""):upper() == "YES",
				uri = a.URI and HLS.resolveUrl(baseUrl, a.URI) or nil
			}
			if t == "AUDIO" then
				audio[#audio + 1] = entry
			elseif t == "SUBTITLES" then
				subtitles[#subtitles + 1] = entry
			end
		elseif line:sub(1, 18) == "#EXT-X-STREAM-INF:" then
			local a = parseAttrs(line:sub(19))
			local w, h = 0, 0
			if a.RESOLUTION then
				local rw, rh = a.RESOLUTION:match("(%d+)x(%d+)")
				w, h = tonumber(rw) or 0, tonumber(rh) or 0
			end
			pending = {
				bandwidth = tonumber(a.BANDWIDTH) or 0,
				width = w,
				height = h,
				codecs = a.CODECS or "",
				vitaSafe = HLS.isVitaSafeCodec(a.CODECS),
				audioGroup = a.AUDIO,
				subGroup = a.SUBTITLES,
				name = a.NAME or (h > 0 and (h .. "p") or nil)
			}
		elseif line:sub(1, 1) ~= "#" and pending then
			pending.url = HLS.resolveUrl(baseUrl, line)
			if not pending.name then
				pending.name = pending.height > 0 and (pending.height .. "p") or (math.floor(pending.bandwidth / 1000) .. "k")
			end
			variants[#variants + 1] = pending
			pending = nil
		end
	end
	table.sort(variants, function(a, b)
		if a.height ~= b.height then
			return a.height > b.height
		end
		return a.bandwidth > b.bandwidth
	end)
	return {variants = variants, audio = audio, subtitles = subtitles}
end

---Picks the best PS Vita-safe variant at or below `maxHeight` (default 720).
---If all safe variants exceed `maxHeight`, picks the lowest-resolution safe one.
function HLS.pickBestVariant(variants, maxHeight)
	maxHeight = maxHeight or (Config and Config.MAX_VIDEO_HEIGHT) or 720
	if not variants or #variants == 0 then
		return nil
	end
	local safe = {}
	for _, v in ipairs(variants) do
		if v.vitaSafe ~= false then
			safe[#safe + 1] = v
		end
	end
	local pool = #safe > 0 and safe or variants
	local best = nil
	for _, v in ipairs(pool) do
		local h = v.height or 0
		if h <= maxHeight then
			if not best or h > (best.height or 0) or (h == (best.height or 0) and (v.bandwidth or 0) > (best.bandwidth or 0)) then
				best = v
			end
		end
	end
	if best then
		return best
	end
	-- All variants exceed maxHeight: choose lowest height (or lowest bandwidth)
	best = pool[1]
	for i = 2, #pool do
		local v = pool[i]
		if (v.height or 0) < (best.height or 0) or ((v.height or 0) == (best.height or 0) and (v.bandwidth or 0) < (best.bandwidth or 0)) then
			best = v
		end
	end
	return best
end

---Parses an HLS media playlist into { segments = {...}, durationMs, targetDuration, endList, initMap }.
function HLS.parseMedia(text, baseUrl)
	local segments = {}
	local totalSec = 0
	local targetDuration = 0
	local endList = false
	local initMap = nil
	local currentKey = nil
	local pendingDur = nil
	local seq = 0

	for raw in (text or ""):gmatch("[^\r\n]+") do
		local line = trim(raw)
		if line == "" then
			-- skip
		elseif line:sub(1, 22) == "#EXT-X-TARGETDURATION:" then
			targetDuration = tonumber(line:sub(23)) or 0
		elseif line:sub(1, 22) == "#EXT-X-MEDIA-SEQUENCE:" then
			seq = tonumber(line:sub(23)) or 0
		elseif line:sub(1, 11) == "#EXT-X-KEY:" then
			local a = parseAttrs(line:sub(12))
			if (a.METHOD or "NONE"):upper() == "NONE" then
				currentKey = nil
			else
				currentKey = {
					method = a.METHOD,
					uri = a.URI and HLS.resolveUrl(baseUrl, a.URI) or nil,
					iv = a.IV
				}
			end
		elseif line:sub(1, 11) == "#EXT-X-MAP:" then
			local a = parseAttrs(line:sub(12))
			if a.URI then
				initMap = HLS.resolveUrl(baseUrl, a.URI)
			end
		elseif line == "#EXT-X-ENDLIST" then
			endList = true
		elseif line:sub(1, 8) == "#EXTINF:" then
			pendingDur = tonumber(line:sub(9):match("^([%d%.]+)")) or 0
		elseif line:sub(1, 1) ~= "#" and pendingDur ~= nil then
			segments[#segments + 1] = {
				url = HLS.resolveUrl(baseUrl, line),
				duration = pendingDur,
				seq = seq + #segments,
				key = currentKey
			}
			totalSec = totalSec + pendingDur
			pendingDur = nil
		end
	end

	return {
		segments = segments,
		durationMs = math.floor(totalSec * 1000 + 0.5),
		targetDuration = targetDuration,
		endList = endList,
		initMap = initMap
	}
end

return HLS
