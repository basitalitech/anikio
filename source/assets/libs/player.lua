---Anikio full-screen PS Vita Video Player.
---Wraps the native C++ Player.* module (FFmpeg-vita + SceVideodec H.264 HW + OpenSSL TLS 1.3),
---with animated gradient-scrim OSD, wrapped/styled subtitles, circular touch-drag scrubber with
---debounced seek, cumulative seek HUD, visual volume HUD, Netflix-style Auto-Next card,
---keep-awake ticks, sleep/wake & Wi-Fi recovery, and watch-progress persistence.
VideoPlayer = {}

local getTime = System and System.getTime or nil
local getBattery = System and System.getBatteryPercentage or nil
local doesFileExist = System and System.doesFileExist or nil

local STATE = {
	IDLE = "idle",
	RESOLVING = "resolving",
	BUFFERING = "buffering",
	PLAYING = "playing",
	PAUSED = "paused",
	ENDED = "ended",
	ERROR = "error"
}

local episodes = {}
local epIndex = 1
local streams = {}
local streamIdx = 1
local subTracks = {}
local subIdx = 0
local subCues = {}
local subDownloadBuf = nil
local subDownloadFormat = nil
local subDownloadKey = nil
local reconnectAttempts = 0
local reconnectTimer = nil
local pendingSleepResume = false
local MAX_AUTO_RECONNECTS = 2
local RECONNECT_COOLDOWN_MS = 3000

local pendingStreams = nil
local status = STATE.IDLE
local errorMsg = nil
local positionMs = 0
local durationMs = 0
local bufferedMs = 0
local videoW, videoH = 960, 544
local activeVCodec, activeFps = "", 0

local osdVisible = true
local osdAlpha = 1
local osdTimer = nil
local keepAwakeTimer = nil
local autoNextTimer = nil
local autoSaveTimer = nil
local volFeedbackTimer = nil
local seekFeedbackTimer = nil
local lastTapTimer = nil
local holdSeekTimer = nil
local holdSeekInterval = 320
local lastTapX = nil
local autoNextRemaining = 0
local autoNextCanceled = false
local volume = 100
local volFeedbackActive = false
local seekFeedbackText = nil
local seekAccumSec = 0
local seekDir = 1
local scrubbing = false
local scrubPreviewMs = 0

local OSD_TIMEOUT_MS = 4000
local AUTO_SAVE_INTERVAL_MS = 15000
local DOUBLE_TAP_MS = 300
local AUTO_NEXT_SECONDS = 5

local function L()
	local ls = Language and Settings and Language[Settings.Language]
	return (ls and (ls.ANIKIO or ls.OTAKIO)) or {}
end

local function T(key, fallback)
	return L()[key] or fallback
end

local function formatTime(ms)
	ms = math.max(0, math.floor(ms or 0))
	local totalSec = math.floor(ms / 1000)
	local h = math.floor(totalSec / 3600)
	local m = math.floor((totalSec % 3600) / 60)
	local s = totalSec % 60
	if h > 0 then
		return string.format("%d:%02d:%02d", h, m, s)
	end
	return string.format("%02d:%02d", m, s)
end

local function showOsd()
	osdVisible = true
	if osdAlpha < 0.25 then
		osdAlpha = 0.25
	end
	if osdTimer then
		Timer.reset(osdTimer)
	end
end

local function fillRoundRect(x0, y0, x1, y1, r, col)
	if UI and UI.roundRect then
		UI.roundRect(x0, y0, x1, y1, r, col)
	else
		Graphics.fillRect(x0, x1, y0, y1, col)
	end
end

local function drawGradientScrimTop(h, maxAlpha)
	local bands = 8
	local bh = math.ceil(h / bands)
	for i = 0, bands - 1 do
		local t = 1 - (i / bands)
		local a = math.floor(maxAlpha * t * t)
		if a > 0 then
			Graphics.fillRect(0, 960, i * bh, math.min(h, (i + 1) * bh), Color.new(8, 10, 18, a))
		end
	end
end

local function drawGradientScrimBottom(yStart, maxAlpha)
	local h = 544 - yStart
	local bands = 10
	local bh = math.ceil(h / bands)
	for i = 0, bands - 1 do
		local t = (i + 1) / bands
		local a = math.floor(maxAlpha * (0.25 + 0.75 * t * t))
		if a > 0 then
			Graphics.fillRect(0, 960, yStart + i * bh, math.min(544, yStart + (i + 1) * bh), Color.new(8, 10, 18, a))
		end
	end
end

local function computeVideoRect(vw, vh, mode)
	local sw, sh = Config.SCREEN_W or 960, Config.SCREEN_H or 544
	vw = (vw and vw > 0) and vw or sw
	vh = (vh and vh > 0) and vh or sh
	if mode == "Fill" then
		return 0, 0, sw, sh
	end
	local targetAspect
	if mode == "16:9" then
		targetAspect = 16 / 9
	elseif mode == "4:3" then
		targetAspect = 4 / 3
	else
		targetAspect = vw / vh
	end
	local screenAspect = sw / sh
	if targetAspect > screenAspect then
		local h = math.floor(sw / targetAspect)
		return 0, math.floor((sh - h) / 2), sw, h
	else
		local w = math.floor(sh * targetAspect)
		return math.floor((sw - w) / 2), 0, w, sh
	end
end

---Word-wraps `text` into lines fitting `maxW` pixels using `font`.
local function wrapLines(font, text, maxW)
	local out = {}
	for raw in (tostring(text or "") .. "\n"):gmatch("(.-)\n") do
		if raw == "" then
			-- skip empty lines
		elseif Font.getTextWidth(font, raw) <= maxW then
			out[#out + 1] = raw
		else
			local cur = ""
			for word in raw:gmatch("%S+") do
				local cand = cur == "" and word or (cur .. " " .. word)
				if cur ~= "" and Font.getTextWidth(font, cand) > maxW then
					out[#out + 1] = cur
					cur = word
				else
					cur = cand
				end
			end
			if cur ~= "" then
				out[#out + 1] = cur
			end
		end
	end
	return out
end

---Loads subtitle text (direct text or already fetched) into active cue table.
function VideoPlayer.setSubtitleText(text, formatHint)
	if type(text) == "string" and text ~= "" then
		subCues = Subtitles.parse(text, formatHint)
	else
		subCues = {}
	end
end

---Saves current playback position (and marks watched when >= 85% complete).
local function saveProgress()
	local ep = episodes[epIndex]
	if not ep then
		return
	end
	ep.WatchedMs = positionMs
	if durationMs > 0 then
		ep.DurationMs = durationMs
		local ratio = positionMs / durationMs
		if ratio >= (Config.WATCHED_THRESHOLD or 0.85) then
			ep.Watched = true
		end
	end
	if Cache and Cache.saveEpisodeProgress then
		pcall(Cache.saveEpisodeProgress, ep, positionMs, durationMs, ep.Watched)
	end
	if Servers and Servers.reportProgress then
		pcall(Servers.reportProgress, ep, positionMs, durationMs, ep.Watched)
	end
	if ep.Watched and not ep._trackerSynced and Trackers and Trackers.onEpisodeWatched then
		ep._trackerSynced = true
		pcall(Trackers.onEpisodeWatched, ep)
	end
end

local function cancelPendingSubtitle()
	if subDownloadKey and Threads and Threads.remove then
		pcall(Threads.remove, subDownloadKey)
	end
	subDownloadKey = nil
	subDownloadBuf = nil
	subDownloadFormat = nil
end

local function loadSubtitleTrack(idx)
	cancelPendingSubtitle()
	subIdx = idx or 0
	subCues = {}
	if subIdx <= 0 or not subTracks[subIdx] then
		return
	end
	local tr = subTracks[subIdx]
	if type(tr.text) == "string" and tr.text ~= "" then
		VideoPlayer.setSubtitleText(tr.text, tr.url or tr.format)
	elseif type(tr.url) == "string" and tr.url ~= "" and Threads and Threads.insertTask then
		subDownloadBuf = { string = "" }
		subDownloadFormat = tr.format or tr.url
		subDownloadKey = "anikio_sub_" .. tostring(tr.url)
		Threads.insertTask(subDownloadKey, {
			Type = "StringRequest",
			Link = tr.url,
			Table = subDownloadBuf,
			Index = "string",
			Priority = Threads.HIGH
		})
	end
end

local MAX_SUPPORTED_HEIGHT = 720

local function streamHeight(s)
	if type(s) ~= "table" then
		return 0
	end
	if tonumber(s.height) and tonumber(s.height) > 0 then
		return tonumber(s.height)
	end
	if Extractors and Extractors.parseHeight and s.quality then
		local h = Extractors.parseHeight(s.quality)
		if h and h > 0 then
			return h
		end
	end
	local u = tostring(s.url or ""):lower()
	local uh = tonumber(u:match("[/_%-%.](2160)p") or u:match("[/_%-%.](1440)p") or u:match("[/_%-%.](1080)p"))
	return uh or 0
end

local function notifyAbove720p()
	if Notifications and Notifications.push then
		Notifications.push("Anikio only supports up to 720p yet", 2600, "warn")
	end
end

local function isNetworkStream(s)
	return type(s) == "table" and type(s.url) == "string" and s.url:match("^https?://") ~= nil
end

local function openCurrentStream(resumeMs, keepReconnectCount)
	local s = streams[streamIdx]
	if not s or not s.url then
		status = STATE.ERROR
		errorMsg = T("NO_PAGES", "No playable video stream available")
		showOsd()
		return
	end
	local sh = streamHeight(s)
	if sh > MAX_SUPPORTED_HEIGHT then
		notifyAbove720p()
		status = STATE.ERROR
		errorMsg = "Anikio only supports up to 720p yet (" .. tostring(sh) .. "p is not supported)."
		showOsd()
		return
	end
	if not keepReconnectCount then
		reconnectAttempts = 0
	end
	pendingSleepResume = false
	if type(s.url) == "string" and s.url:find("^uma0:") and doesFileExist and not doesFileExist(s.url) then
		status = STATE.ERROR
		errorMsg = "External storage (uma0:) is not mounted"
		showOsd()
		return
	end
	subTracks = s.subtitles or {}
	loadSubtitleTrack(#subTracks > 0 and 1 or 0)

	local ep = episodes[epIndex]
	if s.durationMs and s.durationMs > 0 then
		durationMs = s.durationMs
	elseif ep and ep.DurationMs and ep.DurationMs > 0 and durationMs <= 0 then
		durationMs = ep.DurationMs
	end

	errorMsg = nil
	status = STATE.BUFFERING
	showOsd()

	if Player and Player.open then
		if ExtLog then pcall(ExtLog, "player open: " .. tostring(s.url)) end
		local ok, err = pcall(Player.open, s.url, {
			headers = s.headers or {},
			startMs = resumeMs or 0,
			durationMs = durationMs or 0,
			maxHeight = (Settings and Settings.MaxVideoHeight) or Config.MAX_VIDEO_HEIGHT or 720,
			hwAccel = true
		})
		if not ok then
			status = STATE.ERROR
			errorMsg = "Player open failed: " .. tostring(err)
			if ExtLog then pcall(ExtLog, errorMsg) end
		elseif Player.setVolume then
			pcall(Player.setVolume, volume)
		end
	else
		status = STATE.ERROR
		errorMsg = "Native FFmpeg-vita engine required (build engine/ with VitaSDK)"
	end
end

---Unified playback launcher used by Details, Library (SELECT), History (Resume), and Updates.
---Prefers local offline download, then pre-resolved `ep.Streams`, then async `ParserManager.getEpisodeStreams`.
function VideoPlayer.playEpisode(epList, index, anime)
	if type(epList) ~= "table" or #epList == 0 then
		return false
	end
	local idx = math.max(1, math.min(#epList, index or 1))
	local ep = epList[idx]
	if not ep then
		return false
	end
	anime = anime or ep.Manga
	if anime then
		ep.Manga = ep.Manga or anime
		if Catalogs and Catalogs.shrink then
			pcall(Catalogs.shrink)
		end
		if Cache and Cache.addManga then
			pcall(Cache.addManga, anime, epList)
		end
		if Cache and Cache.makeHistory then
			pcall(Cache.makeHistory, anime)
		end
	end

	local offlineStream = EpisodeSaver and EpisodeSaver.getLocalStream and EpisodeSaver.getLocalStream(ep) or nil
	if offlineStream then
		VideoPlayer.load(epList, idx, {streams = {offlineStream}})
		return true
	end
	if type(ep.Streams) == "table" and #ep.Streams > 0 then
		VideoPlayer.load(epList, idx, {streams = ep.Streams})
		return true
	end
	local parser = anime and GetParserByID and GetParserByID(anime.ParserID)
	if parser and parser.getEpisodeStreams and ParserManager and ParserManager.getEpisodeStreams then
		local pending = {}
		ParserManager.getEpisodeStreams(ep, pending, true)
		VideoPlayer.load(epList, idx, {pendingStreams = pending})
		return true
	end
	if type(ep.Link) == "string" and (ep.Link:match("^https?://") or ep.Link:match("^[a-zA-Z0-9]+:")) then
		local low = ep.Link:lower()
		local fmt = low:find("%.m3u8") and "hls" or low:match("%.([a-z0-9]+)%??$") or "mp4"
		VideoPlayer.load(epList, idx, {streams = {{url = ep.Link, format = fmt, server = "Direct"}}})
		return true
	end
	if Notifications and Notifications.push then
		Notifications.push(T("NO_PAGES", "No playable streams found for this episode"), 2000, "warn")
	end
	return false
end

---Opens the video player with a list of episodes and optional pre-resolved or async streams.
function VideoPlayer.load(epList, index, opts)
	opts = opts or {}
	episodes = epList or {}
	epIndex = math.max(1, math.min(#episodes, index or 1))
	streams = Extractors.sortStreams(opts.streams or {}, (Settings and Settings.MaxVideoHeight) or Config.MAX_VIDEO_HEIGHT or 720)
	pendingStreams = opts.pendingStreams
	streamIdx = 1
	local ep = episodes[epIndex]
	local saved = ep and Cache and Cache.getEpisodeProgress and Cache.getEpisodeProgress(ep) or nil
	positionMs = opts.startMs or (saved and not saved.watched and saved.posMs) or (ep and ep.WatchedMs) or 0
	durationMs = (saved and saved.durMs) or (ep and ep.DurationMs) or 0
	bufferedMs = 0
	autoNextRemaining = 0
	autoNextCanceled = false
	scrubbing = false
	scrubPreviewMs = positionMs
	osdVisible = true
	osdAlpha = 1

	osdTimer = osdTimer or Timer.new()
	keepAwakeTimer = keepAwakeTimer or Timer.new()
	autoNextTimer = autoNextTimer or Timer.new()
	autoSaveTimer = autoSaveTimer or Timer.new()
	volFeedbackTimer = volFeedbackTimer or Timer.new()
	seekFeedbackTimer = seekFeedbackTimer or Timer.new()
	lastTapTimer = lastTapTimer or Timer.new()
	reconnectTimer = reconnectTimer or Timer.new()
	holdSeekTimer = holdSeekTimer or Timer.new()

	reconnectAttempts = 0
	pendingSleepResume = false
	lastTapX = nil
	volFeedbackActive = false
	seekFeedbackText = nil
	seekAccumSec = 0
	holdSeekInterval = 320
	Timer.reset(autoSaveTimer)
	Timer.reset(osdTimer)

	-- Reclaim cover textures so SceVideodec has maximum headroom
	if Textures and Textures.reclaim then
		pcall(Textures.reclaim, math.huge)
	end

	AppMode = PLAYER
	if Panel and Panel.hide then
		Panel.hide()
	end
	if pendingStreams then
		status = STATE.RESOLVING
		errorMsg = nil
		showOsd()
	else
		openCurrentStream(positionMs)
	end
end

function VideoPlayer.close()
	saveProgress()
	cancelPendingSubtitle()
	if PlayerSheet.isOpen() then
		PlayerSheet.close()
	end
	if Player and Player.close then
		pcall(Player.close)
	end
	status = STATE.IDLE
	subCues = {}
	subTracks = {}
	reconnectAttempts = 0
	pendingSleepResume = false
	scrubbing = false
	autoNextRemaining = 0
	autoNextCanceled = false
	collectgarbage("collect")
	AppMode = MENU
end

local function seekBy(deltaMs)
	local target = math.max(0, positionMs + deltaMs)
	if durationMs > 0 then
		target = math.min(durationMs, target)
	end
	positionMs = target
	if Player and Player.seek then
		pcall(Player.seek, target)
	end
	local sec = math.floor(deltaMs / 1000)
	local newDir = sec >= 0 and 1 or -1
	if seekFeedbackText and seekDir == newDir and seekFeedbackTimer and Timer.getTime(seekFeedbackTimer) < 950 then
		seekAccumSec = seekAccumSec + sec
	else
		seekAccumSec = sec
	end
	seekDir = newDir
	seekFeedbackText = (seekAccumSec >= 0 and ("+" .. seekAccumSec .. "s") or (seekAccumSec .. "s"))
	if seekFeedbackTimer then
		Timer.reset(seekFeedbackTimer)
	end
	showOsd()
end

local function adjustVolume(delta)
	volume = math.max(0, math.min(100, volume + delta))
	if Player and Player.setVolume then
		pcall(Player.setVolume, volume)
	end
	volFeedbackActive = true
	if volFeedbackTimer then
		Timer.reset(volFeedbackTimer)
	end
end

local function togglePlayPause()
	if status == STATE.PLAYING or status == STATE.BUFFERING then
		status = STATE.PAUSED
		if Player and Player.pause then
			pcall(Player.pause)
		end
	elseif status == STATE.PAUSED then
		status = STATE.PLAYING
		if Player and Player.play then
			pcall(Player.play)
		end
	elseif status == STATE.ERROR then
		openCurrentStream(positionMs)
	end
	showOsd()
end

local function jumpToEpisode(targetIdx)
	if targetIdx < 1 or targetIdx > #episodes or targetIdx == epIndex then
		return
	end
	saveProgress()
	cancelPendingSubtitle()
	if Player and Player.close then
		pcall(Player.close)
	end
	subCues = {}
	collectgarbage("collect")
	epIndex = targetIdx
	local ep = episodes[epIndex]
	local saved = ep and Cache and Cache.getEpisodeProgress and Cache.getEpisodeProgress(ep) or nil
	positionMs = (saved and not saved.watched and saved.posMs) or (ep and ep.WatchedMs) or 0
	durationMs = (saved and saved.durMs) or (ep and ep.DurationMs) or 0
	autoNextRemaining = 0
	autoNextCanceled = false
	scrubbing = false
	local offlineStream = EpisodeSaver and EpisodeSaver.getLocalStream and EpisodeSaver.getLocalStream(ep) or nil
	if offlineStream then
		streams = {offlineStream}
		streamIdx = 1
		pendingStreams = nil
		openCurrentStream(positionMs)
	elseif ep.Streams then
		streams = Extractors.sortStreams(ep.Streams, (Settings and Settings.MaxVideoHeight) or Config.MAX_VIDEO_HEIGHT or 720)
		streamIdx = 1
		pendingStreams = nil
		openCurrentStream(positionMs)
	elseif ParserManager and ParserManager.getEpisodeStreams then
		pendingStreams = {}
		ParserManager.getEpisodeStreams(ep, pendingStreams, true)
		status = STATE.RESOLVING
		errorMsg = nil
		showOsd()
	else
		status = STATE.RESOLVING
		showOsd()
	end
end

local function stepEpisode(delta)
	jumpToEpisode(epIndex + delta)
end

local function onSheetAction(action, val)
	if action == "stream" then
		local cand = streams[val]
		if streamHeight(cand) > MAX_SUPPORTED_HEIGHT then
			notifyAbove720p()
			return
		end
		streamIdx = val
		openCurrentStream(positionMs)
	elseif action == "subtitle" then
		loadSubtitleTrack(val)
	elseif action == "episode" then
		jumpToEpisode(val)
	end
end

local function sheetConfig()
	return {
		streams = streams,
		streamIdx = streamIdx,
		subTracks = subTracks,
		subIdx = subIdx,
		episodes = episodes,
		epIndex = epIndex
	}
end

local function openOptionsSheet()
	PlayerSheet.open(sheetConfig(), onSheetAction)
end

-- Equal-sized finger-friendly transport buttons centered on the bottom OSD control row
local function transportButtons()
	local stepSec = (Settings and Settings.SeekStepSeconds) or Config.SEEK_STEP_SECONDS or 10
	local skipSec = (Settings and Settings.SkipIntroSeconds) or Config.SKIP_INTRO_SECONDS or 85
	local BTN_W = 84
	local BTN_H = 40
	local btns = {}
	if epIndex > 1 then
		btns[#btns + 1] = {id = "prev", label = "|‹", w = BTN_W}
	end
	btns[#btns + 1] = {id = "rew", label = "-" .. stepSec .. "s", w = BTN_W}
	btns[#btns + 1] = {id = "play", label = (status == STATE.PAUSED) and "Play" or "Pause", w = BTN_W, primary = true}
	btns[#btns + 1] = {id = "fwd", label = "+" .. stepSec .. "s", w = BTN_W}
	btns[#btns + 1] = {id = "skip", label = "+" .. skipSec .. "s", w = BTN_W, accent = true}
	if epIndex < #episodes then
		btns[#btns + 1] = {id = "next", label = "›|", w = BTN_W}
	end
	local gap = 10
	local totalW = #btns * BTN_W + math.max(0, #btns - 1) * gap
	local x = math.floor(480 - totalW / 2)
	for _, b in ipairs(btns) do
		b.x0, b.x1, b.y0, b.y1 = x, x + BTN_W, 468, 468 + BTN_H
		x = x + BTN_W + gap
	end
	return btns
end

local function runTransport(id)
	local stepSec = (Settings and Settings.SeekStepSeconds) or Config.SEEK_STEP_SECONDS or 10
	local skipSec = (Settings and Settings.SkipIntroSeconds) or Config.SKIP_INTRO_SECONDS or 85
	if id == "prev" then
		stepEpisode(-1)
	elseif id == "rew" then
		seekBy(-stepSec * 1000)
	elseif id == "play" then
		togglePlayPause()
	elseif id == "fwd" then
		seekBy(stepSec * 1000)
	elseif id == "skip" then
		seekBy(skipSec * 1000)
	elseif id == "next" then
		stepEpisode(1)
	end
end

function VideoPlayer.input(oldPad, pad, oldTouch, touch)
	if PlayerSheet.isOpen() then
		PlayerSheet.input(oldPad, pad, oldTouch, touch)
		return
	end

	local function pressed(btn)
		return Controls.check(pad, btn) and not Controls.check(oldPad, btn)
	end

	-- Auto-Next countdown card intercepts Cross (Play Now) and Circle (Cancel countdown)
	if autoNextRemaining > 0 then
		if pressed(SCE_CTRL_CROSS) then
			stepEpisode(1)
			return
		elseif pressed(SCE_CTRL_CIRCLE) then
			autoNextRemaining = 0
			autoNextCanceled = true
			showOsd()
			return
		end
	end

	if pressed(SCE_CTRL_CIRCLE) then
		VideoPlayer.close()
		return
	elseif pressed(SCE_CTRL_TRIANGLE) then
		openOptionsSheet()
		return
	elseif pressed(SCE_CTRL_CROSS) or (SCE_CTRL_START and pressed(SCE_CTRL_START)) then
		togglePlayPause()
	elseif pressed(SCE_CTRL_UP) then
		adjustVolume(5)
	elseif pressed(SCE_CTRL_DOWN) then
		adjustVolume(-5)
	elseif pressed(SCE_CTRL_SQUARE) then
		seekBy(((Settings and Settings.SkipIntroSeconds) or Config.SKIP_INTRO_SECONDS or 85) * 1000)
	elseif pressed(SCE_CTRL_LTRIGGER) then
		stepEpisode(-1)
	elseif pressed(SCE_CTRL_RTRIGGER) then
		stepEpisode(1)
	end

	-- D-Pad Left / Right with smooth hold-to-seek acceleration
	local leftHeld = Controls.check(pad, SCE_CTRL_LEFT)
	local rightHeld = Controls.check(pad, SCE_CTRL_RIGHT)
	if leftHeld or rightHeld then
		local fresh = pressed(SCE_CTRL_LEFT) or pressed(SCE_CTRL_RIGHT)
		if fresh or (holdSeekTimer and Timer.getTime(holdSeekTimer) >= holdSeekInterval) then
			local stepSec = (Settings and Settings.SeekStepSeconds) or Config.SEEK_STEP_SECONDS or 10
			seekBy((rightHeld and stepSec or -stepSec) * 1000)
			holdSeekInterval = fresh and 320 or math.max(110, math.floor(holdSeekInterval * 0.72))
			if holdSeekTimer then
				Timer.reset(holdSeekTimer)
			end
		end
	else
		holdSeekInterval = 320
	end

	-- Touch: debounced scrubber drag, Auto-Next card tap, top-bar Opts & Server pill, transport buttons, double-tap seek, or OSD toggle
	if touch and touch.x then
		local isNew = not (oldTouch and oldTouch.x)
		-- Touch on Auto-Next card (bottom-right: x=608..936, y=300..412)
		if isNew and autoNextRemaining > 0 and touch.x >= 608 and touch.x <= 936 and touch.y >= 300 and touch.y <= 412 then
			if touch.x < 780 then
				stepEpisode(1)
			else
				autoNextRemaining = 0
				autoNextCanceled = true
				showOsd()
			end
			return
		end
		-- Top bar: flat vertical three-dots Options button (right edge)
		if isNew and osdVisible and touch.y >= 4 and touch.y <= 56 and touch.x >= 902 and touch.x <= 954 then
			openOptionsSheet()
			return
		end
		-- Scrubber drag: update preview smoothly, commit seek on lift
		if (scrubbing or (osdVisible and isNew and touch.y >= 428 and touch.y <= 462 and touch.x >= 32 and touch.x <= 928)) and durationMs > 0 then
			scrubbing = true
			local ratio = math.max(0, math.min(1, (touch.x - 40) / 880))
			scrubPreviewMs = math.floor(durationMs * ratio)
			showOsd()
			return
		end
		if isNew then
			-- Tappable equal-sized transport controls when OSD is visible
			if osdVisible and touch.y >= 464 and touch.y <= 512 then
				for _, b in ipairs(transportButtons()) do
					if touch.x >= b.x0 and touch.x <= b.x1 then
						runTransport(b.id)
						return
					end
				end
			end
			local stepSec = (Settings and Settings.SeekStepSeconds) or Config.SEEK_STEP_SECONDS or 10
			local dt = lastTapTimer and Timer.getTime(lastTapTimer) or 9999
			if lastTapX and dt <= DOUBLE_TAP_MS and touch.y >= 64 and touch.y <= 436 then
				if touch.x < 240 and lastTapX < 240 then
					seekBy(-stepSec * 1000)
					lastTapX = nil
					return
				elseif touch.x > 720 and lastTapX > 720 then
					seekBy(stepSec * 1000)
					lastTapX = nil
					return
				end
			end
			lastTapX = touch.x
			if lastTapTimer then
				Timer.reset(lastTapTimer)
			end
			osdVisible = not osdVisible
			if osdVisible and osdTimer then
				Timer.reset(osdTimer)
			end
		end
	elseif scrubbing then
		-- Finger lifted after scrubbing: commit a single clean seek
		scrubbing = false
		positionMs = scrubPreviewMs
		if Player and Player.seek then
			pcall(Player.seek, positionMs)
		end
		showOsd()
	end
end

function VideoPlayer.update()
	if PlayerSheet.update then
		PlayerSheet.update()
	end

	-- Apply remote subtitle once Threads finishes downloading it
	if subDownloadBuf and type(subDownloadBuf.string) == "string" and subDownloadBuf.string ~= "" then
		VideoPlayer.setSubtitleText(subDownloadBuf.string, subDownloadFormat)
		subDownloadBuf = nil
	end

	-- Check if async ParserManager.getEpisodeStreams finished resolving
	if status == STATE.RESOLVING and pendingStreams and pendingStreams.Done then
		streams = Extractors.sortStreams(pendingStreams, (Settings and Settings.MaxVideoHeight) or Config.MAX_VIDEO_HEIGHT or 720)
		pendingStreams = nil
		streamIdx = 1
		openCurrentStream(positionMs)
	end

	-- Sync state from native FFmpeg-vita Player when present
	if Player and Player.getState and status ~= STATE.IDLE and status ~= STATE.RESOLVING then
		local prevStatus = status
		local ok, st = pcall(Player.getState)
		if ok and st then
			status = st
		end
		if Player.getInfo then
			local okInfo, info = pcall(Player.getInfo)
			if okInfo and type(info) == "table" then
				if not scrubbing and info.positionMs and (info.positionMs > 0 or positionMs == 0) then
					positionMs = info.positionMs
				end
				if info.durationMs and info.durationMs > 0 then
					durationMs = info.durationMs
				end
				if info.bufferedMs and info.bufferedMs >= 0 then
					bufferedMs = info.bufferedMs
				end
				if info.width and info.width > 0 then
					videoW, videoH = info.width, info.height
					if info.height and info.height > MAX_SUPPORTED_HEIGHT then
						if Player and Player.close then
							pcall(Player.close)
						end
						notifyAbove720p()
						status = STATE.ERROR
						errorMsg = "Anikio only supports up to 720p yet (" .. tostring(info.height) .. "p is not supported)."
						showOsd()
						return
					end
				end
				if info.vCodec and info.vCodec ~= "" then
					activeVCodec = info.vCodec
				end
				if info.fps then
					activeFps = info.fps
				end
				if info.error and info.error ~= "" then
					errorMsg = info.error
				end
				if info.resumedFromSleep then
					saveProgress()
					if isNetworkStream(streams[streamIdx]) then
						pendingSleepResume = true
						if reconnectTimer then
							Timer.reset(reconnectTimer)
						end
					end
				end
			end
		end
		if status == STATE.PLAYING then
			reconnectAttempts = 0
		end
		if status ~= prevStatus and ExtLog then
			pcall(ExtLog, "player state: " .. tostring(prevStatus) .. " -> " .. tostring(status) .. (errorMsg and (" (" .. tostring(errorMsg) .. ")") or ""))
		end
	end

	-- Sleep/wake or Wi-Fi drop recovery for network streams
	local curStream = streams[streamIdx]
	local online = not (Threads and Threads.isOnline) or Threads.isOnline()
	if pendingSleepResume and isNetworkStream(curStream) and online then
		pendingSleepResume = false
		if ExtLog then pcall(ExtLog, "player: reopening stream after sleep at " .. tostring(positionMs) .. "ms") end
		openCurrentStream(positionMs, true)
	elseif status == STATE.ERROR and isNetworkStream(curStream) and reconnectAttempts < MAX_AUTO_RECONNECTS and online then
		if not reconnectTimer or Timer.getTime(reconnectTimer) >= RECONNECT_COOLDOWN_MS then
			reconnectAttempts = reconnectAttempts + 1
			if reconnectTimer then
				Timer.reset(reconnectTimer)
			end
			if ExtLog then pcall(ExtLog, "player: auto-reconnect attempt " .. tostring(reconnectAttempts) .. " at " .. tostring(positionMs) .. "ms") end
			openCurrentStream(positionMs, true)
		end
	end

	-- Keep Vita screen & OLED awake during active playback
	if (status == STATE.PLAYING or status == STATE.BUFFERING) and Player and Player.keepAwake and keepAwakeTimer and Timer.getTime(keepAwakeTimer) >= 5000 then
		Timer.reset(keepAwakeTimer)
		pcall(Player.keepAwake)
	end

	-- Periodic watch-progress persistence
	if status == STATE.PLAYING and autoSaveTimer and Timer.getTime(autoSaveTimer) >= AUTO_SAVE_INTERVAL_MS then
		Timer.reset(autoSaveTimer)
		saveProgress()
	end

	-- Expire transient volume / seek feedback pills
	if volFeedbackActive and volFeedbackTimer and Timer.getTime(volFeedbackTimer) >= 1500 then
		volFeedbackActive = false
	end
	if seekFeedbackText and seekFeedbackTimer and Timer.getTime(seekFeedbackTimer) >= 950 then
		seekFeedbackText = nil
		seekAccumSec = 0
	end

	-- Auto-hide OSD while playing (never while scrubbing or sheet is open)
	if osdVisible and not scrubbing and status == STATE.PLAYING and not PlayerSheet.isOpen() and osdTimer and Timer.getTime(osdTimer) >= OSD_TIMEOUT_MS then
		osdVisible = false
	end

	-- Smooth OSD fade
	if osdVisible then
		osdAlpha = math.min(1, osdAlpha + (1 - osdAlpha) * 0.28 + 0.04)
	else
		osdAlpha = math.max(0, osdAlpha - osdAlpha * 0.25 - 0.03)
	end

	-- Auto-play next episode countdown on EOF
	if status == STATE.ENDED and not autoNextCanceled and epIndex < #episodes and (not Settings or Settings.AutoPlayNext ~= false) then
		if autoNextRemaining == 0 then
			autoNextRemaining = AUTO_NEXT_SECONDS
			if autoNextTimer then
				Timer.reset(autoNextTimer)
			end
			showOsd()
		elseif autoNextTimer and Timer.getTime(autoNextTimer) >= 1000 then
			Timer.reset(autoNextTimer)
			autoNextRemaining = autoNextRemaining - 1
			if autoNextRemaining <= 0 then
				stepEpisode(1)
			end
		end
	end
end

local function drawSubtitles()
	if #subCues == 0 then
		return
	end
	local cueText = Subtitles.findAt(subCues, positionMs, PlayerSheet.getSubOffsetMs())
	if not cueText or cueText == "" then
		return
	end
	local sz = PlayerSheet.getSubSize()
	local style = PlayerSheet.getSubStyle and PlayerSheet.getSubStyle() or "Box"
	local font = (sz == "Large" and FONT26) or (sz == "Small" and FONT16) or FONT20
	local lineH = (sz == "Large" and 32) or (sz == "Small" and 22) or 26
	local lines = wrapLines(font, cueText, 820)
	if #lines == 0 then
		return
	end
	local baseY = math.floor(506 - 96 * osdAlpha) - (#lines * lineH)
	local white = Color.new(255, 255, 255)
	local shadow = Color.new(0, 0, 0, 225)
	for i, line in ipairs(lines) do
		local w = Font.getTextWidth(font, line)
		local x = math.floor((960 - w) / 2)
		local y = baseY + (i - 1) * lineH
		if style == "Outline" then
			Font.print(font, x - 1, y, line, shadow)
			Font.print(font, x + 1, y, line, shadow)
			Font.print(font, x, y - 1, line, shadow)
			Font.print(font, x, y + 1, line, shadow)
			Font.print(font, x + 2, y + 2, line, Color.new(0, 0, 0, 140))
		else
			local bgA = style == "Minimal" and 115 or 185
			fillRoundRect(x - 12, y - 2, x + w + 12, y + lineH - 2, 7, Color.new(8, 10, 18, bgA))
		end
		Font.print(font, x, y, line, white)
	end
end

local function drawBatteryIcon(x, y, pct, alpha)
	local bw, bh = 28, 16
	local border = Color.new(210, 220, 240, math.floor(225 * alpha))
	if Graphics.fillEmptyRect then
		Graphics.fillEmptyRect(x, x + bw, y, y + bh, border)
	else
		Graphics.fillRect(x, x + bw, y, y + bh, Color.new(50, 56, 76, math.floor(200 * alpha)))
	end
	Graphics.fillRect(x + bw, x + bw + 3, y + 4, y + bh - 4, border)
	local fillCol
	if pct <= 15 then
		fillCol = Color.new(245, 86, 108, math.floor(255 * alpha))
	elseif pct <= 35 then
		fillCol = Color.new(255, 186, 74, math.floor(255 * alpha))
	else
		fillCol = Color.new(68, 212, 146, math.floor(255 * alpha))
	end
	local fw = math.max(2, math.floor((bw - 4) * math.max(0, math.min(100, pct)) / 100))
	Graphics.fillRect(x + 2, x + 2 + fw, y + 2, y + bh - 2, fillCol)
end

local function drawVerticalDotsIcon(cx, cy, color)
	for _, dy in ipairs({-7, 0, 7}) do
		if Graphics.fillCircle then
			Graphics.fillCircle(cx, cy + dy, 2, color)
		else
			Graphics.fillRect(cx - 2, cx + 2, cy + dy - 2, cy + dy + 2, color)
		end
	end
end

local function drawAutoNextCard()
	if autoNextRemaining <= 0 or epIndex >= #episodes then
		return
	end
	local nextEp = episodes[epIndex + 1]
	local x0, y0, x1, y1 = 608, 300, 936, 412
	local accent = COLOR_ACCENT or Color.new(64, 156, 255)
	local surface = COLOR_SURFACE or Color.new(24, 29, 48)
	local surface2 = COLOR_SURFACE2 or Color.new(36, 44, 72)
	local divider = COLOR_DIVIDER or Color.new(56, 66, 96)
	fillRoundRect(x0 - 1, y0 - 1, x1 + 1, y1 + 1, 15, divider)
	fillRoundRect(x0, y0, x1, y1, 14, surface)

	local header = T("PLAYER_UP_NEXT", "Up Next") .. " · " .. autoNextRemaining .. "s"
	Font.print(FONT13 or FONT16, x0 + 16, y0 + 12, header, accent)
	local nextName = nextEp and nextEp.Name or ("Episode " .. (epIndex + 1))
	if UI and UI.text then
		UI.text(BONT16 or FONT16, x0 + 16, y0 + 32, nextName, COLOR_FONT or Color.new(240, 244, 255), x1 - x0 - 32)
	else
		Font.print(BONT16 or FONT16, x0 + 16, y0 + 32, nextName, COLOR_FONT or Color.new(240, 244, 255))
	end

	-- Countdown progress bar
	local frac = math.max(0, math.min(1, (AUTO_NEXT_SECONDS - autoNextRemaining + 1) / AUTO_NEXT_SECONDS))
	if UI and UI.progress then
		UI.progress(x0 + 16, y0 + 62, x1 - 16, 5, frac, surface2, accent)
	else
		Graphics.fillRect(x0 + 16, x1 - 16, y0 + 62, y0 + 67, surface2)
		Graphics.fillRect(x0 + 16, x0 + 16 + math.floor((x1 - x0 - 32) * frac), y0 + 62, y0 + 67, accent)
	end

	-- Action buttons: Play Now (Cross) & Cancel (Circle)
	fillRoundRect(x0 + 16, y0 + 78, x0 + 162, y0 + 112, 10, accent)
	local playTxt = T("PLAYER_PLAY_NOW", "Play Now")
	if UI and UI.textCenterButtons then
		UI.textCenterButtons(FONT16, x0 + 89, y0 + 84, "✕ " .. playTxt, COLOR_ON_ACCENT or Color.new(255, 255, 255))
	else
		Font.print(FONT16, x0 + 40, y0 + 84, playTxt, Color.new(255, 255, 255))
	end

	fillRoundRect(x0 + 172, y0 + 78, x1 - 16, y0 + 112, 10, surface2)
	local cancelTxt = (Language and Settings and Language[Settings.Language] and Language[Settings.Language].PANEL.CANCEL) or "Cancel"
	if UI and UI.textCenterButtons then
		UI.textCenterButtons(FONT16, x0 + 242, y0 + 84, "○ " .. cancelTxt, COLOR_FONT or Color.new(220, 228, 245))
	else
		Font.print(FONT16, x0 + 206, y0 + 84, cancelTxt, Color.new(220, 228, 245))
	end
end

function VideoPlayer.draw()
	Graphics.fillRect(0, 960, 0, 544, Color.new(0, 0, 0))

	-- Draw video frame from native engine
	if Player and Player.draw then
		local vx, vy, vw, vh = computeVideoRect(videoW, videoH, PlayerSheet.getAspectMode())
		pcall(Player.draw, vx, vy, vw, vh)
	end

	-- Optional night dimmer overlay
	local dim = PlayerSheet.getDimAlpha()
	if dim > 0 then
		Graphics.fillRect(0, 960, 0, 544, Color.new(0, 0, 0, dim))
	end

	drawSubtitles()

	local accent = COLOR_ACCENT or Color.new(64, 156, 255)
	local onAccent = COLOR_ON_ACCENT or Color.new(255, 255, 255)
	local successCol = COLOR_SUCCESS or Color.new(68, 212, 146)
	local dangerCol = COLOR_DANGER or Color.new(245, 86, 108)

	-- Center status / loading / pause / error overlays
	if status == "opening" or status == STATE.BUFFERING or status == STATE.RESOLVING then
		local msg = status == STATE.RESOLVING and T("DL_RESOLVING", "Resolving stream...") or (status == "opening" and "Opening stream..." or "Buffering...")
		local w = Font.getTextWidth(FONT20, msg)
		local hasSpin = UI and UI.spinner ~= nil
		local boxW = w + (hasSpin and 74 or 44)
		local x0 = math.floor(480 - boxW / 2)
		fillRoundRect(x0, 244, x0 + boxW, 300, 14, Color.new(16, 20, 34, 225))
		if hasSpin then
			UI.spinner(x0 + 28, 272, 10, accent)
			Font.print(FONT20, x0 + 52, 260, msg, Color.new(240, 244, 255))
		else
			Font.print(FONT20, x0 + 22, 260, msg, Color.new(240, 244, 255))
		end
	elseif status == STATE.PAUSED and not PlayerSheet.isOpen() then
		local msg = "PAUSED"
		local w = Font.getTextWidth(FONT20, msg)
		fillRoundRect(480 - w / 2 - 34, 242, 480 + w / 2 + 34, 302, 16, Color.new(12, 16, 28, 215))
		Font.print(FONT20, math.floor(480 - w / 2), 260, msg, Color.new(240, 244, 255))
	elseif status == STATE.ERROR then
		local msg = errorMsg or "Playback error"
		local x0, y0, x1, y1 = 120, 192, 840, 352
		fillRoundRect(x0 - 1, y0 - 1, x1 + 1, y1 + 1, 17, Color.new(90, 40, 55, 240))
		fillRoundRect(x0, y0, x1, y1, 16, Color.new(22, 18, 30, 242))
		Graphics.fillRect(x0 + 12, x0 + 16, y0 + 20, y0 + 48, dangerCol)
		Font.print(BONT16 or FONT20, x0 + 28, y0 + 22, "Playback Error", dangerCol)
		local errLines = wrapLines(FONT16, msg, x1 - x0 - 56)
		for i = 1, math.min(3, #errLines) do
			Font.print(FONT16, x0 + 28, y0 + 54 + (i - 1) * 22, errLines[i], Color.new(235, 238, 248))
		end
		local hintLine = "✕ " .. T("PLAYER_RETRY", "Retry") .. "   △ " .. T("PLAYER_SWITCH_SERVER", "Switch Server") .. "   ○ " .. ((Language and Settings and Language[Settings.Language] and Language[Settings.Language].PANEL.BACK) or "Back")
		if UI and UI.textCenterButtons then
			UI.textCenterButtons(FONT13 or FONT16, 480, y1 - 30, hintLine, Color.new(178, 188, 215))
		else
			Font.print(FONT13 or FONT16, x0 + 28, y1 - 30, hintLine, Color.new(178, 188, 215))
		end
	end

	-- Visual Volume HUD
	if volFeedbackActive then
		local vx0, vy0, vx1, vy1 = 360, 74, 600, 120
		fillRoundRect(vx0, vy0, vx1, vy1, 12, Color.new(14, 18, 32, 220))
		Font.print(FONT13 or FONT16, vx0 + 16, vy0 + 8, "Volume", Color.new(180, 192, 220))
		local pctStr = tostring(volume) .. "%"
		Font.print(BONT16 or FONT16, vx1 - 16 - Font.getTextWidth(BONT16 or FONT16, pctStr), vy0 + 6, pctStr, Color.new(240, 244, 255))
		if UI and UI.progress then
			UI.progress(vx0 + 16, vy0 + 32, vx1 - 16, 6, volume / 100, Color.new(48, 56, 82), accent)
		else
			Graphics.fillRect(vx0 + 16, vx1 - 16, vy0 + 32, vy0 + 38, Color.new(48, 56, 82))
			Graphics.fillRect(vx0 + 16, vx0 + 16 + math.floor((vx1 - vx0 - 32) * volume / 100), vy0 + 32, vy0 + 38, accent)
		end
	end

	-- Cumulative Seek feedback pill (left for rewind, right for forward)
	if seekFeedbackText then
		local cx = seekDir < 0 and 160 or 800
		local fw = Font.getTextWidth(FONT20, seekFeedbackText)
		fillRoundRect(cx - fw / 2 - 22, 246, cx + fw / 2 + 22, 294, 24, Color.new(14, 18, 32, 215))
		Font.print(FONT20, math.floor(cx - fw / 2), 258, seekFeedbackText, Color.new(242, 246, 255))
	end

	-- Auto-hide animated OSD
	if osdAlpha > 0.02 then
		local a = osdAlpha
		local ep = episodes[epIndex]
		local epTitle = ep and ep.Name or ("Episode " .. epIndex)
		local seriesTitle = ep and ep.Manga and ep.Manga.Name or nil

		-- Top gradient scrim
		drawGradientScrimTop(76, math.floor(210 * a))

		-- Right side of top bar (vertically center-aligned on cy = 28)
		local rx = 944
		local whiteA = Color.new(245, 248, 255, math.floor(255 * a))
		local subA = Color.new(178, 192, 224, math.floor(245 * a))
		local pillBg = Color.new(28, 34, 56, math.floor(215 * a))

		-- Flat vertical three-dots Options icon at far right of top bar
		local optW = 32
		rx = rx - optW
		drawVerticalDotsIcon(rx + math.floor(optW / 2), 28, whiteA)
		rx = rx - 14

		if getBattery then
			local okB, pct = pcall(getBattery)
			if okB and pct then
				local bStr = tostring(pct) .. "%"
				local bw = Font.getTextWidth(FONT16, bStr)
				rx = rx - bw
				Font.print(FONT16, rx, 20, bStr, whiteA)
				rx = rx - 36
				drawBatteryIcon(rx, 20, pct, a)
				rx = rx - 16
			end
		end
		if getTime then
			local okT, h, mn = pcall(getTime)
			if okT and h and mn then
				local tStr = string.format("%02d:%02d", h, mn)
				local tw = Font.getTextWidth(FONT16, tStr)
				rx = rx - tw
				Font.print(FONT16, rx, 20, tStr, whiteA)
				rx = rx - 14
			end
		end

		-- Optional technical stats pill (only when enabled in PlayerSheet / Settings)
		if PlayerSheet.getShowStats and PlayerSheet.getShowStats() and (activeVCodec ~= "" or activeFps > 0) then
			local parts = {}
			if activeVCodec ~= "" then parts[#parts + 1] = activeVCodec end
			if activeFps > 0 then parts[#parts + 1] = activeFps .. " fps" end
			local statStr = table.concat(parts, " · ")
			local sw = Font.getTextWidth(FONT13 or FONT16, statStr) + 18
			rx = rx - sw
			fillRoundRect(rx, 17, rx + sw, 39, 11, pillBg)
			Font.print(FONT13 or FONT16, rx + 9, 21, statStr, subA)
			rx = rx - 10
		end

		-- Left side of top bar: Series sub-label + Episode title (ellipsized cleanly to rx)
		local titleMaxW = math.max(180, rx - 24)
		if seriesTitle and seriesTitle ~= "" and seriesTitle ~= epTitle then
			if UI and UI.text then
				UI.text(FONT13 or FONT16, 24, 8, seriesTitle, subA, titleMaxW)
				UI.text(BONT16 or FONT20, 24, 26, epTitle, whiteA, titleMaxW)
			else
				Font.print(FONT13 or FONT16, 24, 8, seriesTitle, subA)
				Font.print(BONT16 or FONT20, 24, 26, epTitle, whiteA)
			end
		else
			if UI and UI.text then
				UI.text(BONT16 or FONT20, 24, 17, epTitle, whiteA, titleMaxW)
			else
				Font.print(BONT16 or FONT20, 24, 17, epTitle, whiteA)
			end
		end

		-- Bottom gradient scrim
		drawGradientScrimBottom(412, math.floor(225 * a))

		-- Rounded scrubber track + buffered fill + played fill + circular thumb
		local bx0, bx1, by, bh = 40, 920, 446, 7
		local displayPosMs = scrubbing and scrubPreviewMs or positionMs
		fillRoundRect(bx0, by, bx1, by + bh, 3, Color.new(70, 78, 102, math.floor(200 * a)))
		if durationMs > 0 then
			local bufFrac = math.max(0, math.min(1, bufferedMs / durationMs))
			local posFrac = math.max(0, math.min(1, displayPosMs / durationMs))
			local posX = bx0 + math.floor(880 * posFrac)
			if bufFrac > 0 then
				fillRoundRect(bx0, by, bx0 + math.max(bh, math.floor(880 * bufFrac)), by + bh, 3, Color.new(124, 138, 176, math.floor(200 * a)))
			end
			if posFrac > 0 then
				local acR, acG, acB = 64, 156, 255
				if Color and Color.getR and accent then
					acR, acG, acB = Color.getR(accent), Color.getG(accent), Color.getB(accent)
				end
				fillRoundRect(bx0, by, math.max(bx0 + bh, posX), by + bh, 3, Color.new(acR, acG, acB, math.floor(255 * a)))
			end
			local thumbR = scrubbing and 9 or 6
			if Graphics.fillCircle then
				if scrubbing then
					Graphics.fillCircle(posX, by + 3, thumbR + 4, Color.new(64, 156, 255, math.floor(90 * a)))
				end
				Graphics.fillCircle(posX, by + 3, thumbR, whiteA)
			else
				Graphics.fillRect(math.max(bx0, posX - 5), math.min(bx1, posX + 5), by - 3, by + 10, whiteA)
			end
			-- Floating timestamp bubble while touch-scrubbing
			if scrubbing then
				local previewStr = formatTime(scrubPreviewMs)
				local pw = Font.getTextWidth(BONT16 or FONT16, previewStr) + 20
				local px0 = math.max(24, math.min(936 - pw, math.floor(posX - pw / 2)))
				fillRoundRect(px0, by - 38, px0 + pw, by - 10, 10, Color.new(16, 20, 36, 235))
				Font.print(BONT16 or FONT16, px0 + 10, by - 34, previewStr, Color.new(245, 248, 255))
			end
		end

		-- Option A time row: elapsed left, centered equal-size touch controls, -remaining / total right
		local elapsedStr = formatTime(displayPosMs)
		Font.print(FONT16, 40, 480, elapsedStr, whiteA)

		-- Flat equal-sized transport buttons centered on the bottom gradient scrim
		local btnFont = BONT16 or FONT16
		for _, b in ipairs(transportButtons()) do
			local fg = whiteA
			if b.primary then
				local acR, acG, acB = 64, 156, 255
				if Color and Color.getR and accent then
					acR, acG, acB = Color.getR(accent), Color.getG(accent), Color.getB(accent)
				end
				fg = Color.new(acR, acG, acB, math.floor(255 * a))
			elseif b.accent then
				fg = Color.new(150, 210, 255, math.floor(255 * a))
			end
			local tw = Font.getTextWidth(btnFont, b.label)
			Font.print(btnFont, math.floor((b.x0 + b.x1 - tw) / 2), b.y0 + 10, b.label, fg)
		end

		local rightTimeStr
		if durationMs > 0 then
			local remainingMs = math.max(0, durationMs - displayPosMs)
			rightTimeStr = "-" .. formatTime(remainingMs) .. "  /  " .. formatTime(durationMs)
		else
			rightTimeStr = "--:--"
		end
		local rtw = Font.getTextWidth(FONT16, rightTimeStr)
		Font.print(FONT16, 920 - rtw, 480, rightTimeStr, Color.new(210, 220, 240, math.floor(255 * a)))

		-- Bottom control hints with Vita button icons
		local stepSec = (Settings and Settings.SeekStepSeconds) or Config.SEEK_STEP_SECONDS or 10
		local skipSec = (Settings and Settings.SkipIntroSeconds) or Config.SKIP_INTRO_SECONDS or 85
		local epHint = #episodes > 1 and "   (L)(R) Ep" or ""
		local hint = string.format("✕/START Play/Pause   ◀▶ ±%ds   ▲▼ Vol   □ +%ds   △ Options%s   ○ Back", stepSec, skipSec, epHint)
		local hintCol = Color.new(172, 184, 214, math.floor(240 * a))
		if UI and UI.textCenterButtons and ButtonsIcons then
			UI.textCenterButtons(FONT13 or FONT16, 480, 518, hint, hintCol)
		else
			local hw = Font.getTextWidth(FONT13 or FONT16, hint)
			Font.print(FONT13 or FONT16, math.max(24, math.floor((960 - hw) / 2)), 518, hint, hintCol)
		end
	end

	drawAutoNextCard()
	PlayerSheet.draw()
end

return VideoPlayer
