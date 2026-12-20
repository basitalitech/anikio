---Anikio full-screen PS Vita Video Player.
---Wraps the native C++ Player.* module (FFmpeg-vita + SceVideodec H.264 HW + OpenSSL TLS 1.3),
---with .vtt/.srt subtitle rendering via vita2d fonts, auto-hiding OSD, Skip Intro (+85s),
---keep-awake ticks, and watch-progress persistence.
VideoPlayer = {}

local powerTick = System and System.powerTick or nil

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

local pendingStreams = nil
local status = STATE.IDLE
local errorMsg = nil
local positionMs = 0
local durationMs = 0
local bufferedMs = 0
local videoW, videoH = 960, 544
local activeVCodec, activeFps = "", 0

local osdVisible = true
local osdTimer = nil
local keepAwakeTimer = nil
local autoNextTimer = nil
local autoNextRemaining = 0
local OSD_TIMEOUT_MS = 4000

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
	if osdTimer then
		Timer.reset(osdTimer)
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
end

---Loads a subtitle track by index (supports inline `text` or remote `url` via Threads).
local function loadSubtitleTrack(idx)
	subIdx = idx or 0
	subCues = {}
	subDownloadBuf = nil
	subDownloadFormat = nil
	if subIdx <= 0 or not subTracks[subIdx] then
		return
	end
	local tr = subTracks[subIdx]
	if type(tr.text) == "string" and tr.text ~= "" then
		VideoPlayer.setSubtitleText(tr.text, tr.url or tr.format)
	elseif type(tr.url) == "string" and tr.url ~= "" and Threads and Threads.insertTask then
		subDownloadBuf = { string = "" }
		subDownloadFormat = tr.format or tr.url
		Threads.insertTask("anikio_sub_" .. tostring(tr.url), {
			Type = "StringRequest",
			Link = tr.url,
			Table = subDownloadBuf,
			Index = "string",
			Priority = Threads.HIGH
		})
	end
end

---Starts playback of the currently selected stream candidate.
local function openCurrentStream(resumeMs)
	local s = streams[streamIdx]
	if not s or not s.url then
		status = STATE.ERROR
		errorMsg = "No playable video stream available"
		showOsd()
		return
	end
	subTracks = s.subtitles or {}
	loadSubtitleTrack(#subTracks > 0 and 1 or 0)

	errorMsg = nil
	status = STATE.BUFFERING
	showOsd()

	if Player and Player.open then
		if ExtLog then pcall(ExtLog, "player open: " .. tostring(s.url)) end
		local ok, err = pcall(Player.open, s.url, {
			headers = s.headers or {},
			startMs = resumeMs or 0,
			maxHeight = Config.MAX_VIDEO_HEIGHT or 720,
			hwAccel = true
		})
		if not ok then
			status = STATE.ERROR
			errorMsg = "Player open failed: " .. tostring(err)
			if ExtLog then pcall(ExtLog, errorMsg) end
		end
	else
		status = STATE.ERROR
		errorMsg = "Native FFmpeg-vita engine required (build engine/ with VitaSDK)"
	end
end

---Opens the video player with a list of episodes and optional pre-resolved or async streams.
function VideoPlayer.load(epList, index, opts)
	opts = opts or {}
	episodes = epList or {}
	epIndex = math.max(1, math.min(#episodes, index or 1))
	streams = Extractors.sortStreams(opts.streams or {}, Config.MAX_VIDEO_HEIGHT or 720)
	pendingStreams = opts.pendingStreams
	streamIdx = 1
	local ep = episodes[epIndex]
	local saved = ep and Cache and Cache.getEpisodeProgress and Cache.getEpisodeProgress(ep) or nil
	positionMs = opts.startMs or (saved and not saved.watched and saved.posMs) or (ep and ep.WatchedMs) or 0
	durationMs = (saved and saved.durMs) or (ep and ep.DurationMs) or 0
	bufferedMs = 0
	autoNextRemaining = 0

	if not osdTimer then
		osdTimer = Timer.new()
	end
	if not keepAwakeTimer then
		keepAwakeTimer = Timer.new()
	end
	if not autoNextTimer then
		autoNextTimer = Timer.new()
	end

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
	if PlayerSheet.isOpen() then
		PlayerSheet.close()
	end
	if Player and Player.close then
		pcall(Player.close)
	end
	status = STATE.IDLE
	subCues = {}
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
	showOsd()
end

local function togglePlayPause()
	if status == STATE.PLAYING then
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

local function stepEpisode(delta)
	local nextIdx = epIndex + delta
	if nextIdx < 1 or nextIdx > #episodes then
		return
	end
	saveProgress()
	epIndex = nextIdx
	positionMs = episodes[epIndex].WatchedMs or 0
	durationMs = episodes[epIndex].DurationMs or 0
	autoNextRemaining = 0
	if episodes[epIndex].Streams then
		streams = Extractors.sortStreams(episodes[epIndex].Streams, Config.MAX_VIDEO_HEIGHT or 720)
		streamIdx = 1
		pendingStreams = nil
		openCurrentStream(positionMs)
	elseif ParserManager and ParserManager.getEpisodeStreams then
		pendingStreams = {}
		ParserManager.getEpisodeStreams(episodes[epIndex], pendingStreams, true)
		status = STATE.RESOLVING
		errorMsg = nil
		showOsd()
	else
		status = STATE.RESOLVING
		showOsd()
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

	if pressed(SCE_CTRL_CIRCLE) then
		VideoPlayer.close()
		return
	elseif pressed(SCE_CTRL_TRIANGLE) then
		PlayerSheet.open({
			streams = streams,
			streamIdx = streamIdx,
			subTracks = subTracks,
			subIdx = subIdx
		}, function(action, val)
			if action == "stream" then
				streamIdx = val
				openCurrentStream(positionMs)
			elseif action == "subtitle" then
				loadSubtitleTrack(val)
			end
		end)
		return
	elseif pressed(SCE_CTRL_CROSS) then
		togglePlayPause()
	elseif pressed(SCE_CTRL_LEFT) then
		seekBy(-(Config.SEEK_STEP_SECONDS or 10) * 1000)
	elseif pressed(SCE_CTRL_RIGHT) then
		seekBy((Config.SEEK_STEP_SECONDS or 10) * 1000)
	elseif pressed(SCE_CTRL_SQUARE) then
		-- Skip Intro (+85s default, configurable via Settings.SkipIntroSeconds)
		seekBy(((Settings and Settings.SkipIntroSeconds) or Config.SKIP_INTRO_SECONDS or 85) * 1000)
	elseif pressed(SCE_CTRL_LTRIGGER) then
		stepEpisode(-1)
	elseif pressed(SCE_CTRL_RTRIGGER) then
		stepEpisode(1)
	end

	-- Touch: scrubber drag in bottom bar or tap to toggle OSD
	if touch and touch.x then
		local isNew = not (oldTouch and oldTouch.x)
		if osdVisible and touch.y >= 460 and touch.y <= 515 and touch.x >= 40 and touch.x <= 920 and durationMs > 0 then
			local ratio = math.max(0, math.min(1, (touch.x - 40) / 880))
			positionMs = math.floor(durationMs * ratio)
			if Player and Player.seek then
				pcall(Player.seek, positionMs)
			end
			showOsd()
		elseif isNew then
			osdVisible = not osdVisible
			if osdVisible and osdTimer then
				Timer.reset(osdTimer)
			end
		end
	end
end

function VideoPlayer.update()
	-- Apply remote subtitle once Threads finishes downloading it
	if subDownloadBuf and type(subDownloadBuf.string) == "string" and subDownloadBuf.string ~= "" then
		VideoPlayer.setSubtitleText(subDownloadBuf.string, subDownloadFormat)
		subDownloadBuf = nil
	end

	-- Check if async ParserManager.getEpisodeStreams finished resolving
	if status == STATE.RESOLVING and pendingStreams and pendingStreams.Done then
		streams = Extractors.sortStreams(pendingStreams, Config.MAX_VIDEO_HEIGHT or 720)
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
				positionMs = info.positionMs or positionMs
				durationMs = info.durationMs or durationMs
				bufferedMs = info.bufferedMs or bufferedMs
				if info.width and info.width > 0 then
					videoW, videoH = info.width, info.height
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
			end
		end
		if status ~= prevStatus and ExtLog then
			pcall(ExtLog, "player state: " .. tostring(prevStatus) .. " -> " .. tostring(status) .. (errorMsg and (" (" .. tostring(errorMsg) .. ")") or ""))
		end
	end

	-- Keep Vita screen awake during active playback
	if status == STATE.PLAYING and powerTick and keepAwakeTimer and Timer.getTime(keepAwakeTimer) >= 15000 then
		Timer.reset(keepAwakeTimer)
		pcall(powerTick)
	end

	-- Auto-hide OSD while playing
	if osdVisible and status == STATE.PLAYING and not PlayerSheet.isOpen() and osdTimer and Timer.getTime(osdTimer) >= OSD_TIMEOUT_MS then
		osdVisible = false
	end

	-- Auto-play next episode countdown on EOF (respects Settings.AutoPlayNext)
	if status == STATE.ENDED and epIndex < #episodes and (not Settings or Settings.AutoPlayNext ~= false) then
		if autoNextRemaining == 0 then
			autoNextRemaining = 5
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
	local font = (sz == "Large" and FONT26) or (sz == "Small" and FONT16) or FONT20
	local lineH = (sz == "Large" and 32) or (sz == "Small" and 22) or 26
	local lines = {}
	for line in (cueText .. "\n"):gmatch("(.-)\n") do
		lines[#lines + 1] = line
	end
	local baseY = (osdVisible and 430 or 504) - (#lines * lineH)
	for i, line in ipairs(lines) do
		local w = Font.getTextWidth(font, line)
		local x = math.floor((960 - w) / 2)
		local y = baseY + (i - 1) * lineH
		Graphics.fillRect(x - 10, x + w + 10, y - 2, y + lineH - 2, Color.new(0, 0, 0, 175))
		Font.print(font, x, y, line, Color.new(255, 255, 255))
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

	-- Center status / error banner
	if status == "opening" or status == STATE.BUFFERING or status == STATE.RESOLVING then
		local msg = status == STATE.RESOLVING and "Resolving stream..." or (status == "opening" and "Opening stream..." or "Buffering...")
		local w = Font.getTextWidth(FONT20, msg)
		Graphics.fillRect(480 - w / 2 - 20, 480 + w / 2 + 20, 248, 296, Color.new(16, 18, 30, 220))
		Font.print(FONT20, 480 - w / 2, 260, msg, Color.new(240, 244, 255))
	elseif status == STATE.ERROR then
		local msg = errorMsg or "Playback error"
		Graphics.fillRect(100, 860, 210, 330, Color.new(28, 16, 24, 235))
		Font.print(BONT16 or FONT20, 130, 232, "Playback Error", Color.new(255, 110, 120))
		Font.print(FONT16, 130, 264, msg, Color.new(235, 235, 245))
		Font.print(FONT13 or FONT16, 130, 298, "Cross: Retry   Triangle: Switch Server   Circle: Back", Color.new(170, 178, 200))
	end

	-- Auto-hide OSD (top title bar + bottom scrubber & hints)
	if osdVisible then
		local ep = episodes[epIndex]
		local title = ep and ep.Name or ("Episode " .. epIndex)
		Graphics.fillRect(0, 960, 0, 56, Color.new(10, 12, 22, 195))
		Font.print(BONT16 or FONT20, 24, 16, title, Color.new(245, 248, 255))
		local curStream = streams[streamIdx]
		if curStream then
			local badge = (curStream.server or "") .. " " .. (curStream.quality or "")
			if activeVCodec ~= "" then
				badge = badge .. " · " .. activeVCodec
			end
			if activeFps > 0 then
				badge = badge .. " · " .. activeFps .. " fps"
			end
			local bw = Font.getTextWidth(FONT16, badge)
			Font.print(FONT16, 936 - bw, 18, badge, Color.new(140, 200, 255))
		end

		Graphics.fillRect(0, 960, 444, 544, Color.new(10, 12, 22, 205))
		-- Progress bar track
		local bx0, bx1, by = 40, 920, 476
		Graphics.fillRect(bx0, bx1, by, by + 6, Color.new(70, 76, 98))
		if durationMs > 0 then
			local bufFrac = math.max(0, math.min(1, bufferedMs / durationMs))
			local posFrac = math.max(0, math.min(1, positionMs / durationMs))
			Graphics.fillRect(bx0, bx0 + math.floor(880 * bufFrac), by, by + 6, Color.new(115, 128, 165))
			Graphics.fillRect(bx0, bx0 + math.floor(880 * posFrac), by, by + 6, Color.new(56, 152, 255))
		end
		local timeStr = formatTime(positionMs) .. " / " .. formatTime(durationMs)
		Font.print(FONT16, 40, 494, timeStr, Color.new(235, 240, 255))
		local stateLabel = status == STATE.PAUSED and "PAUSED" or (autoNextRemaining > 0 and ("Next episode in " .. autoNextRemaining .. "s") or "PLAYING")
		Font.print(FONT16, 220, 494, stateLabel, Color.new(160, 195, 255))
		local hint = "X: Play/Pause  D-Pad: ±10s  Square: +85s  Triangle: Options  O: Back"
		local hw = Font.getTextWidth(FONT13 or FONT16, hint)
		Font.print(FONT13 or FONT16, 920 - hw, 496, hint, Color.new(175, 182, 204))
	end

	PlayerSheet.draw()
end

return VideoPlayer
