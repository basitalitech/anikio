-- Unit tests for VideoPlayer & PlayerSheet (with mocked Vita graphics/controls/Player API)
local root = arg and arg[1] or "."

local function eq(a, b, msg)
	if a ~= b then
		error((msg or "assertion failed") .. ": expected " .. tostring(b) .. ", got " .. tostring(a), 2)
	end
end

-- Minimal Vita runtime stubs
SCE_CTRL_CROSS, SCE_CTRL_CIRCLE, SCE_CTRL_SQUARE, SCE_CTRL_TRIANGLE = 1, 2, 4, 8
SCE_CTRL_UP, SCE_CTRL_DOWN, SCE_CTRL_LEFT, SCE_CTRL_RIGHT = 16, 32, 64, 128
SCE_CTRL_LTRIGGER, SCE_CTRL_RTRIGGER = 256, 512

Controls = {
	check = function(pad, btn)
		return math.floor(pad / btn) % 2 == 1
	end
}
Color = { new = function(r, g, b, a) return {r, g, b, a or 255} end }
Graphics = { fillRect = function() end }
Font = { print = function() end, getTextWidth = function(_, s) return #tostring(s) * 8 end }
FONT13, FONT16, FONT20, FONT26, BONT16 = 1, 2, 3, 4, 5
Timer = { new = function() return {t = 0} end, reset = function(x) x.t = 0 end, getTime = function(x) return x.t end }
System = { powerTick = function() end }
MENU, READER, PLAYER = 0, 1, 2
AppMode = MENU

local mockState = "idle"
local mockPos, mockDur = 0, 1440000 -- 24 min episode
local openedUrl = nil
Player = {
	open = function(url, opts)
		openedUrl = url
		mockPos = opts and opts.startMs or 0
		mockState = "playing"
	end,
	play = function() mockState = "playing" end,
	pause = function() mockState = "paused" end,
	close = function() mockState = "idle" end,
	seek = function(ms) mockPos = ms end,
	getState = function() return mockState end,
	getInfo = function() return { positionMs = mockPos, durationMs = mockDur, bufferedMs = mockPos + 30000, width = 1280, height = 720 } end,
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
		{ url = "https://cdn.example/ep1_720.m3u8", quality = "720p", server = "S1", subtitles = {
			{ label = "English", lang = "en", text = "WEBVTT\n\n00:01:20.000 --> 00:01:30.000\nOpening skipped!\n" }
		}}
	}
})

eq(AppMode, PLAYER, "switches AppMode to PLAYER")
eq(openedUrl, "https://cdn.example/ep1_720.m3u8", "auto-selects Vita-safe 720p stream over 1080p")

VideoPlayer.update()
-- Square = Skip Intro (+85s = 85000ms)
VideoPlayer.input(0, SCE_CTRL_SQUARE, {}, {})
eq(mockPos, 85000, "Square skips intro +85s")

-- D-Pad Right = +10s
VideoPlayer.input(0, SCE_CTRL_RIGHT, {}, {})
eq(mockPos, 95000, "D-Pad Right seeks +10s")

-- Cross = Pause
VideoPlayer.input(0, SCE_CTRL_CROSS, {}, {})
eq(mockState, "paused", "Cross pauses playback")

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

print("test_player.lua: ALL PASSED")
