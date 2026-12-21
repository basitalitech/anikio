---Anikio Video Player quick settings drawer (Triangle while watching an episode).
---Themed animated right-side drawer for stream server/quality, subtitles (track/size/style/sync),
---aspect ratio, night dimmer, stats overlay, and in-player episode switching.
PlayerSheet = {}

local open = false
local view = "options" -- "options" | "episodes"
local cursor = 1
local epCursor = 1
local epScroll = 0
local slideAlpha = 0
local onAction = nil

local ASPECT_MODES = {"Fit", "Fill", "16:9", "4:3"}
local SUB_SIZES = {"Small", "Medium", "Large"}
local SUB_STYLES = {"Box", "Outline", "Minimal"}
local DIM_LEVELS = {0, 20, 40, 60}

local state = {
	streams = {},
	streamIdx = 1,
	subTracks = {},
	subIdx = 0, -- 0 = Off
	episodes = {},
	epIndex = 1,
	subSizeIdx = 2,
	subStyleIdx = 1,
	subOffsetMs = 0,
	aspectIdx = 1,
	dimIdx = 1,
	showStats = false
}

local function L()
	local ls = Language and Settings and Language[Settings.Language]
	return (ls and (ls.ANIKIO or ls.OTAKIO)) or {}
end

local function T(key, fallback)
	return L()[key] or fallback
end

local function indexOf(list, value, defaultIdx)
	for i, v in ipairs(list) do
		if v == value then
			return i
		end
	end
	return defaultIdx or 1
end

local function syncFromSettings()
	if type(Settings) ~= "table" then
		return
	end
	if Settings.PlayerAspect then
		state.aspectIdx = indexOf(ASPECT_MODES, Settings.PlayerAspect, state.aspectIdx)
	end
	if Settings.SubSize then
		state.subSizeIdx = indexOf(SUB_SIZES, Settings.SubSize, state.subSizeIdx)
	end
	if Settings.SubStyle then
		state.subStyleIdx = indexOf(SUB_STYLES, Settings.SubStyle, state.subStyleIdx)
	end
	if Settings.NightDimmer ~= nil then
		state.dimIdx = indexOf(DIM_LEVELS, Settings.NightDimmer, state.dimIdx)
	end
	if Settings.ShowPlayerStats ~= nil then
		state.showStats = Settings.ShowPlayerStats == true
	end
end

local function persistSettings()
	if type(Settings) ~= "table" then
		return
	end
	Settings.PlayerAspect = ASPECT_MODES[state.aspectIdx] or "Fit"
	Settings.SubSize = SUB_SIZES[state.subSizeIdx] or "Medium"
	Settings.SubStyle = SUB_STYLES[state.subStyleIdx] or "Box"
	Settings.NightDimmer = DIM_LEVELS[state.dimIdx] or 0
	Settings.ShowPlayerStats = state.showStats == true
	if Settings.save then
		pcall(Settings.save)
	end
end

function PlayerSheet.isOpen()
	return open
end

function PlayerSheet.isVisible()
	return open or slideAlpha > 0.02
end

function PlayerSheet.getAspectMode()
	syncFromSettings()
	return ASPECT_MODES[state.aspectIdx] or "Fit"
end

function PlayerSheet.getSubSize()
	syncFromSettings()
	return SUB_SIZES[state.subSizeIdx] or "Medium"
end

function PlayerSheet.getSubStyle()
	syncFromSettings()
	return SUB_STYLES[state.subStyleIdx] or "Box"
end

function PlayerSheet.getSubOffsetMs()
	return state.subOffsetMs
end

function PlayerSheet.getDimAlpha()
	syncFromSettings()
	local pct = DIM_LEVELS[state.dimIdx] or 0
	return math.floor(255 * pct / 100)
end

function PlayerSheet.getShowStats()
	syncFromSettings()
	return state.showStats == true
end

function PlayerSheet.open(cfg, callback)
	syncFromSettings()
	cfg = cfg or {}
	state.streams = cfg.streams or {}
	state.streamIdx = cfg.streamIdx or 1
	state.subTracks = cfg.subTracks or {}
	state.subIdx = cfg.subIdx or 0
	state.episodes = cfg.episodes or {}
	state.epIndex = cfg.epIndex or 1
	onAction = callback
	view = "options"
	cursor = 1
	epCursor = math.max(1, math.min(math.max(1, #state.episodes), state.epIndex))
	epScroll = math.max(0, epCursor - 4)
	open = true
	if slideAlpha < 0.25 then
		slideAlpha = 0.25
	end
end

function PlayerSheet.close()
	open = false
	onAction = nil
end

function PlayerSheet.update()
	if open then
		slideAlpha = math.min(1, slideAlpha + (1 - slideAlpha) * 0.28 + 0.02)
	elseif slideAlpha > 0 then
		slideAlpha = math.max(0, slideAlpha - slideAlpha * 0.3 - 0.03)
	end
end

local function buildRows()
	local curStream = state.streams[state.streamIdx]
	local streamLabel = T("OFF", "None")
	if curStream then
		local parts = {curStream.server or "Default"}
		if curStream.quality and curStream.quality ~= "" then
			parts[#parts + 1] = curStream.quality
		end
		if curStream.subOrDub and curStream.subOrDub ~= "" then
			parts[#parts + 1] = string.upper(curStream.subOrDub)
		end
		streamLabel = table.concat(parts, " · ")
		if #state.streams > 1 then
			streamLabel = streamLabel .. " (" .. state.streamIdx .. "/" .. #state.streams .. ")"
		end
	end
	local subLabel = T("OFF", "Off")
	if state.subIdx > 0 and state.subTracks[state.subIdx] then
		local t = state.subTracks[state.subIdx]
		subLabel = t.label or t.lang or ("Track " .. state.subIdx)
		if #state.subTracks > 1 then
			subLabel = subLabel .. " (" .. state.subIdx .. "/" .. #state.subTracks .. ")"
		end
	end
	local offsetSign = state.subOffsetMs >= 0 and "+" or ""
	local rows = {
		{id = "stream", label = T("PLAYER_SERVER_QUALITY", "Server / Quality"), value = streamLabel, arrows = #state.streams > 1},
		{id = "subtitle", label = T("PLAYER_SUBTITLES", "Subtitles"), value = subLabel, arrows = #state.subTracks > 0},
		{id = "sub_size", label = T("PLAYER_SUB_SIZE", "Subtitle Size"), value = SUB_SIZES[state.subSizeIdx], arrows = true},
		{id = "sub_style", label = T("PLAYER_SUB_STYLE", "Subtitle Style"), value = SUB_STYLES[state.subStyleIdx], arrows = true},
		{id = "sub_offset", label = T("PLAYER_SUB_SYNC", "Subtitle Sync"), value = offsetSign .. state.subOffsetMs .. " ms", arrows = true},
		{id = "aspect", label = T("PLAYER_ASPECT", "Aspect Ratio"), value = ASPECT_MODES[state.aspectIdx], arrows = true},
		{id = "dim", label = T("PLAYER_DIMMER", "Night Dimmer"), value = (DIM_LEVELS[state.dimIdx] or 0) .. "%", arrows = true},
		{id = "stats", label = T("PLAYER_STATS", "Stats Overlay"), toggle = state.showStats}
	}
	if #state.episodes > 1 then
		rows[#rows + 1] = {
			id = "episodes",
			label = T("PLAYER_EPISODES", "Episodes"),
			value = string.format("%d / %d ›", state.epIndex, #state.episodes),
			chevron = true
		}
	end
	return rows
end

local function cycleRow(rowId, delta)
	if rowId == "stream" and #state.streams > 0 then
		state.streamIdx = ((state.streamIdx - 1 + delta) % #state.streams) + 1
		if onAction then
			onAction("stream", state.streamIdx)
		end
	elseif rowId == "subtitle" then
		local count = #state.subTracks + 1 -- includes 0 = Off
		state.subIdx = (state.subIdx + delta) % count
		if onAction then
			onAction("subtitle", state.subIdx)
		end
	elseif rowId == "sub_size" then
		state.subSizeIdx = ((state.subSizeIdx - 1 + delta) % #SUB_SIZES) + 1
		persistSettings()
	elseif rowId == "sub_style" then
		state.subStyleIdx = ((state.subStyleIdx - 1 + delta) % #SUB_STYLES) + 1
		persistSettings()
	elseif rowId == "sub_offset" then
		state.subOffsetMs = math.max(-10000, math.min(10000, state.subOffsetMs + delta * 250))
	elseif rowId == "aspect" then
		state.aspectIdx = ((state.aspectIdx - 1 + delta) % #ASPECT_MODES) + 1
		persistSettings()
	elseif rowId == "dim" then
		state.dimIdx = ((state.dimIdx - 1 + delta) % #DIM_LEVELS) + 1
		persistSettings()
	elseif rowId == "stats" then
		state.showStats = not state.showStats
		persistSettings()
	elseif rowId == "episodes" and #state.episodes > 1 then
		view = "episodes"
		epCursor = math.max(1, math.min(#state.episodes, state.epIndex))
		epScroll = math.max(0, math.min(math.max(0, #state.episodes - 8), epCursor - 4))
	end
end

local DRAWER_W = 390
local HEADER_H = 54
local FOOTER_H = 38
local ROW_H = 48
local EP_ROW_H = 48
local EP_VISIBLE = 9

function PlayerSheet.input(oldPad, pad, oldTouch, touch)
	if not open then
		return
	end
	local function pressed(btn)
		return Controls.check(pad, btn) and not Controls.check(oldPad, btn)
	end

	if view == "episodes" then
		local count = #state.episodes
		if pressed(SCE_CTRL_CIRCLE) then
			view = "options"
			return
		elseif pressed(SCE_CTRL_TRIANGLE) then
			PlayerSheet.close()
			return
		elseif pressed(SCE_CTRL_UP) and count > 0 then
			epCursor = epCursor > 1 and (epCursor - 1) or count
		elseif pressed(SCE_CTRL_DOWN) and count > 0 then
			epCursor = epCursor < count and (epCursor + 1) or 1
		elseif pressed(SCE_CTRL_CROSS) and count > 0 then
			local picked = epCursor
			local cb = onAction
			PlayerSheet.close()
			if cb then
				cb("episode", picked)
			end
			return
		end
		if epCursor - epScroll > EP_VISIBLE then
			epScroll = epCursor - EP_VISIBLE
		elseif epCursor - epScroll < 1 then
			epScroll = epCursor - 1
		end
		if touch and touch.x and not (oldTouch and oldTouch.x) then
			local x0 = 960 - DRAWER_W
			if touch.x < x0 then
				PlayerSheet.close()
			elseif touch.y < HEADER_H then
				view = "options"
			elseif touch.y >= HEADER_H and touch.y < 544 - FOOTER_H then
				local idx = math.floor((touch.y - HEADER_H) / EP_ROW_H) + 1 + epScroll
				if idx >= 1 and idx <= count then
					local cb = onAction
					PlayerSheet.close()
					if cb then
						cb("episode", idx)
					end
				end
			end
		end
		return
	end

	local rows = buildRows()
	if cursor > #rows then
		cursor = #rows
	end
	if pressed(SCE_CTRL_CIRCLE) or pressed(SCE_CTRL_TRIANGLE) then
		PlayerSheet.close()
		return
	elseif pressed(SCE_CTRL_UP) then
		cursor = cursor > 1 and (cursor - 1) or #rows
	elseif pressed(SCE_CTRL_DOWN) then
		cursor = cursor < #rows and (cursor + 1) or 1
	elseif pressed(SCE_CTRL_LEFT) then
		if rows[cursor].id ~= "episodes" then
			cycleRow(rows[cursor].id, -1)
		end
	elseif pressed(SCE_CTRL_RIGHT) or pressed(SCE_CTRL_CROSS) then
		cycleRow(rows[cursor].id, 1)
	end
	if touch and touch.x and not (oldTouch and oldTouch.x) then
		local x0 = 960 - DRAWER_W
		if touch.x < x0 then
			PlayerSheet.close()
		elseif touch.y >= HEADER_H and touch.y < HEADER_H + #rows * ROW_H then
			local idx = math.floor((touch.y - HEADER_H) / ROW_H) + 1
			if idx >= 1 and idx <= #rows then
				cursor = idx
				local dir = (touch.x < x0 + DRAWER_W * 0.5 and rows[cursor].arrows) and -1 or 1
				cycleRow(rows[cursor].id, dir)
			end
		end
	end
end

local function colorOr(c, r, g, b, a)
	return c or Color.new(r, g, b, a or 255)
end

local function drawTextClip(font, x, y, str, color, maxW)
	if UI and UI.text then
		UI.text(font, x, y, str, color, maxW)
	else
		Font.print(font, x, y, tostring(str or ""), color)
	end
end

function PlayerSheet.draw()
	if not PlayerSheet.isVisible() then
		return
	end
	local M = slideAlpha
	if open and M < 0.05 then
		M = 1
	end
	local px = math.floor(960 - DRAWER_W * M)
	local surface = colorOr(COLOR_SURFACE, 24, 29, 48)
	local surface2 = colorOr(COLOR_SURFACE2, 36, 44, 72)
	local divider = colorOr(COLOR_DIVIDER, 38, 46, 72)
	local fontCol = colorOr(COLOR_FONT, 240, 244, 255)
	local subCol = colorOr(COLOR_SUBFONT, 152, 164, 198)
	local accent = colorOr(COLOR_ACCENT, 64, 156, 255)
	local accentSoft = colorOr(COLOR_ACCENT_SOFT, 26, 62, 118)

	Graphics.fillRect(0, 960, 0, 544, Color.new(0, 0, 0, math.floor(145 * M)))
	Graphics.fillRect(px, 960, 0, 544, surface)
	Graphics.fillRect(px, px + 1, 0, 544, divider)

	-- Header
	local title = view == "episodes" and ("‹  " .. T("PLAYER_EPISODES", "Episodes")) or T("PLAYER_OPTIONS", "Player Options")
	drawTextClip(BONT16 or FONT20, px + 20, 16, title, fontCol, DRAWER_W - 40)
	Graphics.fillRect(px + 16, 944, HEADER_H - 1, HEADER_H, divider)

	if view == "episodes" then
		local count = #state.episodes
		for r = 1, EP_VISIBLE do
			local idx = r + epScroll
			local ep = state.episodes[idx]
			if not ep then
				break
			end
			local ry = HEADER_H + (r - 1) * EP_ROW_H
			local active = (idx == epCursor)
			local isCurrent = (idx == state.epIndex)
			if active then
				if UI and UI.roundRect then
					UI.roundRect(px + 10, ry + 3, 950, ry + EP_ROW_H - 3, 10, accentSoft)
				else
					Graphics.fillRect(px + 10, 950, ry + 3, ry + EP_ROW_H - 3, accentSoft)
				end
				if UI and UI.selectionRing then
					UI.selectionRing(px + 10, ry + 3, 950, ry + EP_ROW_H - 3, M)
				end
			end
			local tx = px + 22
			if isCurrent then
				Graphics.fillRect(px + 14, px + 18, ry + 13, ry + EP_ROW_H - 13, accent)
			end
			local epName = ep.Name or ("Episode " .. idx)
			drawTextClip(isCurrent and (BONT16 or FONT16) or FONT16, tx, ry + 13, epName, isCurrent and accent or fontCol, DRAWER_W - 56)
		end
		if count > EP_VISIBLE and UI and UI.scrollbar then
			UI.scrollbar(952, HEADER_H + 4, 544 - FOOTER_H - 4, epScroll * EP_ROW_H, count * EP_ROW_H, EP_VISIBLE * EP_ROW_H)
		end
	else
		local rows = buildRows()
		for i, row in ipairs(rows) do
			local ry = HEADER_H + 4 + (i - 1) * ROW_H
			local active = (i == cursor)
			if active then
				if UI and UI.roundRect then
					UI.roundRect(px + 10, ry + 2, 950, ry + ROW_H - 2, 10, accentSoft)
				else
					Graphics.fillRect(px + 10, 950, ry + 2, ry + ROW_H - 2, accentSoft)
				end
				if UI and UI.selectionRing then
					UI.selectionRing(px + 10, ry + 2, 950, ry + ROW_H - 2, M)
				end
			end
			if row.toggle ~= nil then
				drawTextClip(FONT16, px + 20, ry + 13, row.label, active and fontCol or subCol, DRAWER_W - 96)
				if UI and UI.toggle then
					UI.toggle(944 - 46, ry + 13, row.toggle)
				else
					Font.print(BONT16 or FONT16, 944 - 44, ry + 13, row.toggle and "On" or "Off", row.toggle and accent or subCol)
				end
			else
				drawTextClip(FONT13 or FONT16, px + 20, ry + 5, row.label, subCol, DRAWER_W - 40)
				local valText = tostring(row.value or "")
				if row.arrows then
					valText = "‹  " .. valText .. "  ›"
				end
				drawTextClip(BONT16 or FONT16, px + 20, ry + 22, valText, active and fontCol or (row.chevron and accent or fontCol), DRAWER_W - 40)
			end
		end
	end

	-- Footer divider & Vita button hints
	Graphics.fillRect(px + 16, 944, 544 - FOOTER_H, 544 - FOOTER_H + 1, divider)
	if DrawButtonHints then
		local act = view == "episodes" and T("PLAYER_PLAY_NOW", "Play") or T("RS_ADJUST", "Adjust")
		local back = view == "episodes" and (Language and Settings and Language[Settings.Language] and Language[Settings.Language].PANEL.BACK or "Back") or T("RS_CLOSE", "Close")
		DrawButtonHints(942, 544 - FOOTER_H + 11, {{"Cross", act}, {"Circle", back}})
	end
end

return PlayerSheet
