-- Unit tests for source/assets/libs/subtitles.lua
local root = arg and arg[1] or "."
local Subtitles = dofile(root .. "/source/assets/libs/subtitles.lua")

local function eq(a, b, msg)
	if a ~= b then
		error((msg or "assertion failed") .. ": expected " .. tostring(b) .. ", got " .. tostring(a), 2)
	end
end

-- 1. Timestamp parsing
eq(Subtitles.parseTimestamp("00:01:02.345"), 62345, "VTT HH:MM:SS.mmm")
eq(Subtitles.parseTimestamp("01:02.5"), 62500, "VTT MM:SS.m")
eq(Subtitles.parseTimestamp("01:00:00,050"), 3600050, "SRT HH:MM:SS,mmm")

-- 2. WebVTT parsing & tag/entity cleaning
local vtt = "\239\187\191WEBVTT\r\n\r\nNOTE ignore this comment\r\n\r\n00:00:01.000 --> 00:00:04.000 align:middle\r\n<i>Hello &amp; welcome!</i>\r\nLine 2\r\n\r\n00:00:03.000 --> 00:00:06.000\r\n<c.yellow>Top Sign</c>\r\n"
local cues = Subtitles.parse(vtt, "vtt")
eq(#cues, 2, "2 VTT cues")
eq(cues[1].text, "Hello & welcome!\nLine 2", "HTML tags stripped & entities decoded")
eq(Subtitles.findAt(cues, 500), nil, "before first cue")
eq(Subtitles.findAt(cues, 2000), "Hello & welcome!\nLine 2", "inside first cue")
eq(Subtitles.findAt(cues, 3500), "Hello & welcome!\nLine 2\nTop Sign", "overlapping cues merged")
eq(Subtitles.findAt(cues, 5000), "Top Sign", "inside second cue only")
eq(Subtitles.findAt(cues, 2500, 1000), "Hello & welcome!\nLine 2\nTop Sign", "offsetMs applied")

-- 3. SRT parsing
local srt = "1\n00:00:10,000 --> 00:00:12,500\n{\\an8}Opening Theme\n\n2\n00:00:15,000 --> 00:00:18,000\nSecond &quot;line&quot;\n"
local scues = Subtitles.parse(srt, "episode1.srt")
eq(#scues, 2, "2 SRT cues")
eq(scues[1].text, "Opening Theme", "ASS override stripped")
eq(scues[2].text, 'Second "line"', "quote entity decoded")
eq(Subtitles.findAt(scues, 11000), "Opening Theme", "SRT cue lookup")

print("test_subtitles.lua: ALL PASSED")
