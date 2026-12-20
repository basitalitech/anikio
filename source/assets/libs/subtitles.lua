---Lightweight WebVTT (.vtt) and SubRip (.srt) subtitle parser & cue lookup for PS Vita.
---Designed for fast, low-RAM rendering via vita2d fonts.
Subtitles = {}

local function trim(s)
	return (s or ""):match("^%s*(.-)%s*$")
end

---Strips UTF-8 BOM and normalizes line endings to LF.
local function normalize(text)
	if type(text) ~= "string" then
		return ""
	end
	if text:sub(1, 3) == "\239\187\191" then
		text = text:sub(4)
	end
	return (text:gsub("\r\n", "\n"):gsub("\r", "\n"))
end

---Parses "HH:MM:SS.mmm", "HH:MM:SS,mmm", or "MM:SS.mmm" into integer milliseconds.
function Subtitles.parseTimestamp(str)
	if type(str) ~= "string" then
		return nil
	end
	str = trim(str)
	local h, m, s, ms = str:match("^(%d+):(%d+):(%d+)[%.,](%d+)$")
	if not h then
		h = 0
		m, s, ms = str:match("^(%d+):(%d+)[%.,](%d+)$")
	end
	if not m then
		return nil
	end
	-- Pad or truncate fractional seconds to 3 digits (ms)
	if #ms == 1 then
		ms = ms .. "00"
	elseif #ms == 2 then
		ms = ms .. "0"
	elseif #ms > 3 then
		ms = ms:sub(1, 3)
	end
	return ((tonumber(h) * 3600 + tonumber(m) * 60 + tonumber(s)) * 1000) + tonumber(ms)
end

local ENTITIES = {
	amp = "&",
	lt = "<",
	gt = ">",
	quot = '"',
	apos = "'",
	nbsp = " "
}

---Strips VTT/SRT inline styling tags and decodes common HTML entities.
function Subtitles.cleanText(raw)
	if type(raw) ~= "string" or raw == "" then
		return ""
	end
	-- Convert <br> / <br/> to newlines first
	local s = raw:gsub("<%s*[bB][rR]%s*/?%s*>", "\n")
	-- Strip ASS-like {\...} tags occasionally embedded in SRT/VTT
	s = s:gsub("{[^}]*}", "")
	-- Strip HTML/VTT tags (<i...>, </b>, <c.yellow>, <00:01:02.000>)
	s = s:gsub("<[^>]+>", "")
	-- Decode named and numeric entities
	s = s:gsub("&([%a]+);", function(name)
		return ENTITIES[name:lower()] or ("&" .. name .. ";")
	end)
	s = s:gsub("&#(%d+);", function(num)
		local code = tonumber(num)
		if code and code >= 32 and code < 127 then
			return string.char(code)
		end
		return ""
	end)
	-- Trim each line and collapse excess blank lines
	local lines = {}
	for line in (s .. "\n"):gmatch("(.-)\n") do
		local t = trim(line)
		if t ~= "" then
			lines[#lines + 1] = t
		end
	end
	return table.concat(lines, "\n")
end

---Parses a WebVTT (.vtt) string into a sorted list of {startMs, endMs, text}.
function Subtitles.parseVTT(text)
	local cues = {}
	local s = normalize(text)
	local pos, len = 1, #s

	local function nextBlock()
		while pos <= len and s:sub(pos, pos) == "\n" do
			pos = pos + 1
		end
		if pos > len then
			return nil
		end
		local sep = s:find("\n\n", pos, true)
		local block
		if sep then
			block = s:sub(pos, sep - 1)
			pos = sep + 2
		else
			block = s:sub(pos)
			pos = len + 1
		end
		return block
	end

	while true do
		local block = nextBlock()
		if not block then
			break
		end
		local lines = {}
		for line in (block .. "\n"):gmatch("(.-)\n") do
			lines[#lines + 1] = line
		end
		local head = trim(lines[1] or "")
		-- Skip header and non-cue blocks
		if head:sub(1, 6) == "WEBVTT" or head:sub(1, 4) == "NOTE" or head:sub(1, 5) == "STYLE" or head:sub(1, 6) == "REGION" then
			-- ignored
		else
			local timeIdx = nil
			for i = 1, math.min(2, #lines) do
				if lines[i]:find("-->", 1, true) then
					timeIdx = i
					break
				end
			end
			if timeIdx then
				local a, b = lines[timeIdx]:match("^%s*([%d:%.,]+)%s*%-%->%s*([%d:%.,]+)")
				local startMs = Subtitles.parseTimestamp(a)
				local endMs = Subtitles.parseTimestamp(b)
				if startMs and endMs and endMs >= startMs then
					local body = {}
					for i = timeIdx + 1, #lines do
						body[#body + 1] = lines[i]
					end
					local clean = Subtitles.cleanText(table.concat(body, "\n"))
					if clean ~= "" then
						cues[#cues + 1] = {startMs = startMs, endMs = endMs, text = clean}
					end
				end
			end
		end
	end

	table.sort(cues, function(a, b)
		if a.startMs ~= b.startMs then
			return a.startMs < b.startMs
		end
		return a.endMs < b.endMs
	end)
	return cues
end

---Parses a SubRip (.srt) string into a sorted list of {startMs, endMs, text}.
function Subtitles.parseSRT(text)
	-- SRT shares the same cue-block structure once WEBVTT headers are absent
	return Subtitles.parseVTT(text)
end

---Auto-detects and parses .vtt or .srt subtitle text.
function Subtitles.parse(text, formatHint)
	local hint = type(formatHint) == "string" and formatHint:lower() or ""
	if hint == "srt" or hint:match("%.srt$") then
		return Subtitles.parseSRT(text)
	end
	return Subtitles.parseVTT(text)
end

---Finds all active cue texts at `positionMs` (applying optional `offsetMs`).
---Uses binary search to stay O(log N) per 60 FPS video frame.
function Subtitles.findAt(cues, positionMs, offsetMs)
	if not cues or #cues == 0 or not positionMs then
		return nil
	end
	local t = positionMs + (offsetMs or 0)
	local lo, hi = 1, #cues
	local idx = 0
	-- Find rightmost cue with startMs <= t
	while lo <= hi do
		local mid = math.floor((lo + hi) / 2)
		if cues[mid].startMs <= t then
			idx = mid
			lo = mid + 1
		else
			hi = mid - 1
		end
	end
	if idx == 0 then
		return nil
	end
	-- Scan backwards over overlapping cues (bounded window of 8 simultaneous cues)
	local active = {}
	local startScan = math.max(1, idx - 7)
	for i = startScan, idx do
		local c = cues[i]
		if c.startMs <= t and t <= c.endMs then
			active[#active + 1] = c.text
		end
	end
	if #active == 0 then
		return nil
	end
	return table.concat(active, "\n")
end

return Subtitles
