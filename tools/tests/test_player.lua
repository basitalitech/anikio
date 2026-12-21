-- Unit tests for VideoPlayer & PlayerSheet (with mocked Vita graphics/controls/Player API)
local root = arg and arg[1] or "."

local function eq(a, b, msg)
	if a ~= b then
		error((msg or "assertion failed") .. ": expected " .. tostring(b) .. ", got " .. tostring(a), 2)
	end
end

local function hasText(list, substr, msg)
	for _, s in ipairs(list) do
		if tostring(s):find(substr, 1, true) then
			return
		end
	end
	error((msg or "expected printed text containing") .. " '" .. tostring(substr) .. "', got: " .. table.concat(list, " | "), 2)
end

-- Minimal Vita runtime stubs
SCE_CTRL_CROSS, SCE_CTRL_CIRCLE, SCE_CTRL_SQUARE, SCE_CTRL_TRIANGLE = 1, 2, 4, 8
SCE_CTRL_UP, SCE_CTRL_DOWN, SCE_CTRL_LEFT, SCE_CTRL_RIGHT = 16, 32, 64, 128
SCE_CTRL_LTRIGGER, SCE_CTRL_RTRIGGER, SCE_CTRL_START = 256, 512, 1024

Controls = {
	check = function(pad, btn)
		return math.floor(pad / btn) % 2 == 1
	end
}
Color = { new = function(r, g, b, a) return {r, g, b, a or 255} end }
Graphics = { fillRect = function() end }
local printedTexts = {}
Font = {
	print = function(_, _, _, s) printedTexts[#printedTexts + 1] = tostring(s) end,
	getTextWidth = function(_, s) return #tostring(s) * 8 end
}
FONT13, FONT16, FONT20, FONT26, BONT16 = 1, 2, 3, 4, 5
local timers = {}
Timer = {
	new = function() local t = {t = 0}; timers[#timers + 1] = t; return t end,
	reset = function(x) x.t = 0 end,
	getTime = function(x) return x.t end
}
System = {
	getTime = function() return 21, 35, 0 end,
	getBatteryPercentage = function() return 84 end,
	doesFileExist = function(p) return not tostring(p):find("^uma0:missing", 1, false) end
}
local trackerWatchedCalls = 0
Trackers = {
	onEpisodeWatched = function() trackerWatchedCalls = trackerWatchedCalls + 1 end
}
local mockResumedFromSleep = false
local mockOnline = true
Threads = {
	isOnline = function() return mockOnline end,
	remove = function() end,
	insertTask = function() end
}
Settings = {
	MaxVideoHeight = 720,
	SkipIntroSeconds = 85,
	SeekStepSeconds = 10,
	AutoPlayNext = true
}
MENU, READER, PLAYER = 0, 1, 2
AppMode = MENU

local mockState = "idle"
local mockPos, mockDur = 0, 1440000 -- 24 min episode
local mockVol = 100
local keepAwakeCalls = 0
local openedUrl, openedOpts = nil, nil
Player = {
	open = function(url, opts)
		openedUrl = url
		openedOpts = opts
		mockPos = opts and opts.startMs or 0
		mockState = "playing"
	end,
	play = function() mockState = "playing" end,
	pause = function() mockState = "paused" end,
	close = function() mockState = "idle" end,
	seek = function(ms) mockPos = ms end,
	setVolume = function(v) mockVol = v end,
	keepAwake = function() keepAwakeCalls = keepAwakeCalls + 1 end,
	getState = function() return mockState end,
	getInfo = function()
		local r = mockResumedFromSleep
		mockResumedFromSleep = false
		return { positionMs = mockPos, durationMs = mockDur, bufferedMs = mockPos + 30000, width = 1280, height = 720, vCodec = "h264_vita", fps = 24, resumedFromSleep = r }
	end,
	draw = function() end
}

dofile(root .. "/source/assets/libs/config.lua")
dofile(root .. "/source/assets/libs/subtitles.lua")
dofile(root .. "/source/assets/libs/extractors.lua")
dofile(root .. "/source/assets/libs/playersheet.lua")
dofile(root .. "/source/assets/libs/player.lua")

local eps = {
	{ Name = "Episode 1", WatchedMs = 0, DurationMs = mockDur },
	{ Name = "Episode 2", WatchedMs = 0, DurationMs = mockDur }
}
VideoPlayer.load(eps, 1, {
	streams = {
		{ url = "https://cdn.example/ep1_1080.m3u8", quality = "1080p", server = "S1" },
		{ url = "https://cdn.example/ep1_720.m3u8", quality = "720p", server = "S1", durationMs = mockDur, subtitles = {
			{ label = "English", lang = "en", text = "WEBVTT\n\n00:01:20.000 --> 00:01:30.000\nOpening skipped!\n" }
		}}
	}
})

eq(AppMode, PLAYER, "switches AppMode to PLAYER")
eq(openedUrl, "https://cdn.example/ep1_720.m3u8", "auto-selects Vita-safe 720p stream over 1080p")
eq(openedOpts.durationMs, mockDur, "passes durationMs hint to Player.open")

VideoPlayer.update()
-- Square = Skip Intro (+85s = 85000ms)
VideoPlayer.input(0, SCE_CTRL_SQUARE, {}, {})
eq(mockPos, 85000, "Square skips intro +85s")

-- D-Pad Right = +10s
VideoPlayer.input(0, SCE_CTRL_RIGHT, {}, {})
eq(mockPos, 95000, "D-Pad Right seeks +10s")

-- Custom SeekStepSeconds = 15s
Settings.SeekStepSeconds = 15
VideoPlayer.input(0, SCE_CTRL_LEFT, {}, {})
eq(mockPos, 80000, "D-Pad Left respects Settings.SeekStepSeconds (-15s)")
Settings.SeekStepSeconds = 10

-- Volume control (D-Pad Down / Up)
VideoPlayer.input(0, SCE_CTRL_DOWN, {}, {})
eq(mockVol, 95, "D-Pad Down lowers volume by 5")
VideoPlayer.input(0, SCE_CTRL_UP, {}, {})
eq(mockVol, 100, "D-Pad Up raises volume by 5")

-- Cross pauses playback and stays paused across VideoPlayer.update()
VideoPlayer.input(0, SCE_CTRL_CROSS, {}, {})
eq(mockState, "paused", "Cross pauses playback")
VideoPlayer.update()
eq(mockState, "paused", "stays paused after update")

-- OSD renders Option A time layout (elapsed left, -remaining / total right) + clock/battery + PAUSED badge
printedTexts = {}
VideoPlayer.draw()
hasText(printedTexts, "01:20", "prints elapsed time 01:20")
hasText(printedTexts, "-22:40  /  24:00", "prints remaining and total time (-22:40 / 24:00)")
hasText(printedTexts, "PAUSED", "prints PAUSED indicator")
hasText(printedTexts, "21:35", "prints system clock in top bar")
hasText(printedTexts, "84%", "prints battery percentage in top bar")

-- Start button resumes playback cleanly
VideoPlayer.input(0, SCE_CTRL_START, {}, {})
eq(mockState, "playing", "Start button resumes playback")

-- Keep-awake ticks when playing (advance timers by 6000ms)
for _, t in ipairs(timers) do t.t = 6000 end
VideoPlayer.update()
eq(keepAwakeCalls >= 1, true, "keepAwake called while playing")

-- Preserves known durationMs if native transiently reports 0
local savedDur = mockDur
mockDur = 0
VideoPlayer.input(0, 0, {}, {x = 480, y = 272}) -- tap to show OSD again after 6s auto-hide
VideoPlayer.update()
printedTexts = {}
VideoPlayer.draw()
hasText(printedTexts, "24:00", "preserves known durationMs when native reports 0")
mockDur = savedDur

-- Triangle opens PlayerSheet, Circle closes sheet
VideoPlayer.input(0, SCE_CTRL_TRIANGLE, {}, {})
eq(PlayerSheet.isOpen(), true, "Triangle opens PlayerSheet")
VideoPlayer.input(0, SCE_CTRL_CIRCLE, {}, {})
eq(PlayerSheet.isOpen(), false, "Circle closes PlayerSheet")

-- Seek past 85% and exit -> marks episode Watched
mockPos = math.floor(mockDur * 0.90)
VideoPlayer.update()
VideoPlayer.draw()
VideoPlayer.input(0, SCE_CTRL_CIRCLE, {}, {})
eq(AppMode, MENU, "Circle exits to MENU")
eq(eps[1].Watched, true, "episode auto-marked Watched at >= 85%")
eq(eps[1].WatchedMs, math.floor(mockDur * 0.90), "resume timestamp persisted")
eq(trackerWatchedCalls, 1, "fires Trackers.onEpisodeWatched once when crossing >=85%")

-- Phase 6: Sleep/wake auto-reopens network stream at saved timestamp
local openCalls = 0
local origOpen = Player.open
Player.open = function(url, opts)
	openCalls = openCalls + 1
	return origOpen(url, opts)
end
VideoPlayer.load({ { Name = "Ep 3", WatchedMs = 120000, DurationMs = mockDur } }, 1, {
	streams = { { url = "https://cdn.example/ep3_720.m3u8", quality = "720p", server = "S1" } }
})
eq(openCalls, 1, "initial open count = 1")
mockResumedFromSleep = true
VideoPlayer.update()
eq(openCalls, 2, "reopens network stream cleanly after wake from sleep")

-- Phase 6: Unmounted uma0: local file fails cleanly without calling Player.open
local beforeUma0 = openCalls
VideoPlayer.load({ { Name = "Local Ep", WatchedMs = 0, DurationMs = mockDur } }, 1, {
	streams = { { url = "uma0:missing/ep1.mp4", quality = "Local", server = "Local" } }
})
eq(openCalls, beforeUma0, "does not invoke native Player.open on unmounted uma0: file")
VideoPlayer.close()

print("test_player.lua: ALL PASSED")
