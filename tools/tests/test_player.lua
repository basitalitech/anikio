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

-- Phase 7 UI/UX polish tests
-- 1. Cumulative seek feedback pill (+10s + +10s => +20s)
local seekCalls = 0
local origSeek = Player.seek
Player.seek = function(ms)
	seekCalls = seekCalls + 1
	return origSeek(ms)
end
eps[1].WatchedMs = 0
eps[1].Watched = false
VideoPlayer.load(eps, 1, {
	streams = { { url = "https://cdn.example/ep1_720.m3u8", quality = "720p", server = "S1", durationMs = mockDur, subtitles = {
		{ label = "English", lang = "en", text = "WEBVTT\n\n00:00:00.000 --> 00:05:00.000\nThis is a deliberately very long subtitle sentence that should wrap cleanly onto multiple lines inside the Vita 960px screen width without ever clipping off the edges.\n" }
	}}}
})
for _, t in ipairs(timers) do t.t = 0 end
VideoPlayer.update()
VideoPlayer.input(0, SCE_CTRL_RIGHT, {}, {})
VideoPlayer.input(0, SCE_CTRL_RIGHT, {}, {})
printedTexts = {}
VideoPlayer.draw()
hasText(printedTexts, "+20s", "cumulative seek pill shows +20s after two +10s presses")

-- Verify long subtitle wrapped into multiple lines
local subLineCount = 0
for _, s in ipairs(printedTexts) do
	if s:find("deliberately", 1, true) or s:find("multiple lines", 1, true) or s:find("edges", 1, true) then
		subLineCount = subLineCount + 1
	end
end
eq(subLineCount >= 2, true, "long subtitle wraps into multiple lines")

-- 2. Debounced touch scrubber drag preview & single seek on release
local seeksBeforeDrag = seekCalls
-- OSD is visible; scrubber bar hit band is y = 446..479, x = 32..928
VideoPlayer.input(0, 0, {}, { x = 480, y = 462 }) -- touch start on bar
VideoPlayer.input(0, 0, { x = 480, y = 462 }, { x = 600, y = 462 }) -- drag move
eq(seekCalls, seeksBeforeDrag, "scrubber drag does not spam Player.seek while dragging")
VideoPlayer.input(0, 0, { x = 600, y = 462 }, {}) -- touch release
eq(seekCalls, seeksBeforeDrag + 1, "scrubber seeks once on touch release")

-- 3. Auto-Next countdown card: Circle cancels, Cross plays next immediately
Settings.AutoPlayNext = true
mockState = "ended"
VideoPlayer.update()
printedTexts = {}
VideoPlayer.draw()
hasText(printedTexts, "Up Next", "Auto-Next card renders when episode ends")
VideoPlayer.input(0, SCE_CTRL_CIRCLE, {}, {}) -- cancel countdown
eq(AppMode, PLAYER, "Circle cancels Auto-Next without exiting player")
-- Reload ep 1 cleanly to verify Cross on Auto-Next plays ep 2 immediately
VideoPlayer.load(eps, 1, {
	streams = { { url = "https://cdn.example/ep1_720.m3u8", quality = "720p", server = "S1", durationMs = mockDur } }
})
mockState = "ended"
VideoPlayer.update()
VideoPlayer.input(0, SCE_CTRL_CROSS, {}, {})
eq(AppMode, PLAYER, "Cross on Auto-Next stays in PLAYER to load next episode")

-- 4. PlayerSheet persisted settings & in-drawer Episodes jump
local savedCount = 0
Settings.save = function() savedCount = savedCount + 1 end
Settings.PlayerAspect = "Fit"
Settings.SubSize = "Medium"
Settings.SubStyle = "Box"
Settings.ShowPlayerStats = false
VideoPlayer.load(eps, 1, {
	streams = { { url = "https://cdn.example/ep1_720.m3u8", quality = "720p", server = "S1", durationMs = mockDur } }
})
VideoPlayer.input(0, SCE_CTRL_TRIANGLE, {}, {})
eq(PlayerSheet.isOpen(), true, "PlayerSheet opens via Triangle")
-- Navigate to Aspect Ratio (row 6: Server, Subtitles, SubSize, SubStyle, SubSync, Aspect)
for _ = 1, 5 do VideoPlayer.input(0, SCE_CTRL_DOWN, {}, {}) end
VideoPlayer.input(0, SCE_CTRL_RIGHT, {}, {})
eq(Settings.PlayerAspect, "Fill", "PlayerSheet cycles Aspect Ratio and updates Settings.PlayerAspect")
eq(savedCount >= 1, true, "PlayerSheet persists setting change via Settings.save")
-- Navigate down to Stats Overlay (row 8: Dimmer=7, Stats=8) and toggle with Cross
VideoPlayer.input(0, SCE_CTRL_DOWN, {}, {})
VideoPlayer.input(0, SCE_CTRL_DOWN, {}, {})
VideoPlayer.input(0, SCE_CTRL_CROSS, {}, {})
eq(Settings.ShowPlayerStats, true, "PlayerSheet toggles ShowPlayerStats")
VideoPlayer.input(0, SCE_CTRL_CIRCLE, {}, {})
VideoPlayer.close()

-- 5. Unified VideoPlayer.playEpisode helper (offline + online fallback)
ChapterSaver = {
	check = function(ep) return ep.Offline == true end,
	getKey = function(ep) return "OFF_KEY" end
}
EpisodeSaver = {
	getLocalStream = function(ep)
		return { url = "ux0:data/anikio/chapters/OFF_KEY/playlist.m3u8", offline = true, quality = "720p", server = "Offline" }
	end
}
local offlineEps = { { Name = "Ep Offline", Offline = true, DurationMs = mockDur } }
VideoPlayer.playEpisode(offlineEps, 1, { Name = "Test Anime" })
eq(AppMode, PLAYER, "playEpisode enters PLAYER for offline episode")
eq(openedUrl, "ux0:data/anikio/chapters/OFF_KEY/playlist.m3u8", "playEpisode opens local offline stream")
VideoPlayer.close()

-- 6. Top-bar vertical three-dots Opts tap + left-side Server picker + paginated Episodes
local printedFonts = {}
local origFontPrint = Font.print
Font.print = function(f, x, y, s, c)
	printedFonts[tostring(s)] = f
	return origFontPrint(f, x, y, s, c)
end
local bigEps = {}
for i = 1, 250 do
	bigEps[i] = { Name = "Episode " .. i, WatchedMs = 0, DurationMs = mockDur }
end
VideoPlayer.load(bigEps, 1, {
	streams = {
		{ url = "https://cdn.example/s1_720.m3u8", quality = "720p", server = "MegaCloud", subOrDub = "sub" },
		{ url = "https://cdn.example/s2_720.m3u8", quality = "720p", server = "VidStream", subOrDub = "sub" }
	}
})
VideoPlayer.draw()
-- Tap top-bar vertical three-dots Opts button (x=926, y=28)
VideoPlayer.input(0, 0, {}, { x = 926, y = 28 })
eq(PlayerSheet.isOpen(), true, "top-bar three-dots button opens PlayerSheet")
eq(PlayerSheet.getView(), "options", "opens in options view")
printedTexts = {}
printedFonts = {}
VideoPlayer.draw()
eq(printedFonts["Player Options"], FONT26, "Player Options title uses enlarged FONT26")

-- Pressing Cross on row 1 (Server / Quality) opens left-side servers list instead of directly switching
local urlBefore = openedUrl
VideoPlayer.input(0, SCE_CTRL_CROSS, {}, {})
eq(PlayerSheet.getView(), "servers", "selecting Server/Quality opens server list instead of immediately switching")
eq(openedUrl, urlBefore, "stream URL unchanged until user chooses from server list")
printedTexts = {}
VideoPlayer.draw()
hasText(printedTexts, "MegaCloud", "server list displays MegaCloud")
hasText(printedTexts, "VidStream", "server list displays VidStream")

-- Select second server (Down + Cross)
VideoPlayer.input(0, SCE_CTRL_DOWN, {}, {})
VideoPlayer.input(0, SCE_CTRL_CROSS, {}, {})
eq(PlayerSheet.isOpen(), false, "choosing server closes server list")
eq(openedUrl, "https://cdn.example/s2_720.m3u8", "switches to chosen server VidStream")

-- Open PlayerSheet -> Episodes (last row = 9) and verify pagination on 250 episodes
VideoPlayer.input(0, SCE_CTRL_TRIANGLE, {}, {})
for _ = 1, 8 do VideoPlayer.input(0, SCE_CTRL_DOWN, {}, {}) end
VideoPlayer.input(0, SCE_CTRL_CROSS, {}, {})
eq(PlayerSheet.getView(), "episodes", "opens Episodes view")
printedTexts = {}
VideoPlayer.draw()
hasText(printedTexts, "1–100  (1/3)", "paginates 250 episodes starting at page 1 (1-100)")
VideoPlayer.input(0, SCE_CTRL_RIGHT, {}, {})
printedTexts = {}
VideoPlayer.draw()
hasText(printedTexts, "101–200  (2/3)", "D-Pad Right switches to page 2 (101-200)")
VideoPlayer.input(0, SCE_CTRL_TRIANGLE, {}, {})
VideoPlayer.close()
Font.print = origFontPrint

-- 7. Hard >720p guard (no freeze on 1080p + toast warning) & no provider text in top bar
local toasts = {}
Notifications = {
	push = function(msg) toasts[#toasts + 1] = tostring(msg) end
}
local opensBefore1080 = openCalls
VideoPlayer.load({ { Name = "Ep 1080", WatchedMs = 0, DurationMs = mockDur } }, 1, {
	streams = { { url = "https://cdn.example/ep_1080.m3u8", quality = "1080p", server = "MegaCloud" } }
})
eq(openCalls, opensBefore1080, "1080p-only stream does not call Player.open")
hasText(toasts, "720p", "1080p stream triggers up-to-720p toast warning")
VideoPlayer.close()

-- Choosing a 1080p stream inside PlayerSheet Server picker warns and keeps current 720p stream
toasts = {}
VideoPlayer.load(eps, 1, {
	streams = {
		{ url = "https://cdn.example/s1_720.m3u8", quality = "720p", server = "MegaCloud" },
		{ url = "https://cdn.example/s2_1080.m3u8", quality = "1080p", server = "UltraHD" }
	}
})
printedTexts = {}
VideoPlayer.draw()
for _, s in ipairs(printedTexts) do
	if s:find("MegaCloud", 1, true) then
		error("provider details should be hidden from player top bar, got: " .. s)
	end
end
VideoPlayer.input(0, SCE_CTRL_TRIANGLE, {}, {})
VideoPlayer.input(0, SCE_CTRL_CROSS, {}, {}) -- opens servers over Player Options sidebar
VideoPlayer.input(0, SCE_CTRL_DOWN, {}, {}) -- move to 1080p UltraHD
VideoPlayer.input(0, SCE_CTRL_CROSS, {}, {}) -- attempt select 1080p
eq(openedUrl, "https://cdn.example/s1_720.m3u8", "keeps 720p stream when user clicks 1080p in server list")
hasText(toasts, "720p", "selecting 1080p in server list shows up-to-720p toast")
VideoPlayer.input(0, SCE_CTRL_TRIANGLE, {}, {})
VideoPlayer.close()

print("test_player.lua: ALL PASSED")
