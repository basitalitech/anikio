---Anikio Video Player quick settings drawer (Triangle / top-bar three-dots while watching)
---and left-side Server picker (clicking the server pill or Server / Quality row).
PlayerSheet = {}

local open = false
local view = "options" -- "options" | "episodes" | "servers"
local serverReturnToOptions = false
local cursor = 1
local epCursor = 1
local epScroll = 0
local epPage = 1
local srvCursor = 1
local srvScroll = 0
local slideAlpha = 0
local onAction = nil

local ASPECT_MODES = {"Fit", "Fill", "16:9", "4:3"}
local SUB_SIZES = {"Small", "Medium", "Large"}
local SUB_STYLES = {"Box", "Outline", "Minimal"}
local DIM_LEVELS = {0, 20, 40, 60}

local DRAWER_W = 390
local SERVER_DRAWER_W = 350
local HEADER_H = 58
local FOOTER_H = 38
local ROW_H = 48
local EP_ROW_H = 48
local EP_PAGE_SIZE = 100
local EP_PAGE_BAR_H = 36
local SRV_ROW_H = 56
local SRV_VISIBLE = 7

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

local function epTotalPages()
	return math.max(1, math.ceil(#state.episodes / EP_PAGE_SIZE))
end

local function epIsPaginated()
	return #state.episodes > EP_PAGE_SIZE
end

local function epVisibleRows()
	return epIsPaginated() and 8 or 9
end

local function epPageBounds()
	local total = #state.episodes
	if total == 0 then
		return 0, 0
	end
	local pages = epTotalPages()
	if epPage > pages then
		epPage = pages
	elseif epPage < 1 then
		epPage = 1
	end
	local offset = (epPage - 1) * EP_PAGE_SIZE
	return offset, math.min(EP_PAGE_SIZE, total - offset)
end

local function setEpPage(p, focusIdx)
	local pages = epTotalPages()
	epPage = math.max(1, math.min(pages, p))
	local offset, count = epPageBounds()
	if focusIdx and focusIdx >= offset + 1 and focusIdx <= offset + count then
		epCursor = focusIdx - offset
	else
		epCursor = 1
	end
	local vis = epVisibleRows()
	epScroll = math.max(0, math.min(math.max(0, count - vis), epCursor - math.floor(vis / 2)))
end

function PlayerSheet.isOpen()
	return open
end

function PlayerSheet.getView()
	return open and view or nil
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

local function applyConfig(cfg, callback)
	syncFromSettings()
	cfg = cfg or {}
	state.streams = cfg.streams or {}
	state.streamIdx = cfg.streamIdx or 1
	state.subTracks = cfg.subTracks or {}
	state.subIdx = cfg.subIdx or 0
	state.episodes = cfg.episodes or {}
	state.epIndex = cfg.epIndex or 1
	onAction = callback
end

function PlayerSheet.open(cfg, callback)
	applyConfig(cfg, callback)
	view = "options"
	serverReturnToOptions = false
	cursor = 1
	local curEp = math.max(1, math.min(math.max(1, #state.episodes), state.epIndex))
	setEpPage(math.floor((curEp - 1) / EP_PAGE_SIZE) + 1, curEp)
	srvCursor = math.max(1, math.min(math.max(1, #state.streams), state.streamIdx))
	srvScroll = math.max(0, math.min(math.max(0, #state.streams - SRV_VISIBLE), srvCursor - 3))
	open = true
	if slideAlpha < 0.25 then
		slideAlpha = 0.25
	end
end

---Opens the left-side available servers list directly (e.g. from top-bar server pill tap).
function PlayerSheet.openServers(cfg, callback)
	applyConfig(cfg, callback)
	view = "servers"
	serverReturnToOptions = false
	srvCursor = math.max(1, math.min(math.max(1, #state.streams), state.streamIdx))
	srvScroll = math.max(0, math.min(math.max(0, #state.streams - SRV_VISIBLE), srvCursor - 3))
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

local function formatStreamSummary(s)
	if not s then
		return T("OFF", "None")
	end
	local parts = {s.offline and "OFFLINE" or (s.server or "Default")}
	if s.quality and s.quality ~= "" then
		parts[#parts + 1] = s.quality
	end
	if s.subOrDub and s.subOrDub ~= "" then
		parts[#parts + 1] = string.upper(s.subOrDub)
	end
	return table.concat(parts, " · ")
end

local function buildRows()
	local curStream = state.streams[state.streamIdx]
	local streamLabel = formatStreamSummary(curStream)
	if #state.streams > 1 then
		streamLabel = streamLabel .. " (" .. state.streamIdx .. "/" .. #state.streams .. ")  ›"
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
		{id = "stream", label = T("PLAYER_SERVER_QUALITY", "Server / Quality"), value = streamLabel, chevron = #state.streams > 0},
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
			value = string.format("%d / %d  ›", state.epIndex, #state.episodes),
			chevron = true
		}
	end
	return rows
end

local function cycleRow(rowId, delta)
	if rowId == "stream" and #state.streams > 0 then
		view = "servers"
		serverReturnToOptions = true
		srvCursor = math.max(1, math.min(#state.streams, state.streamIdx))
		srvScroll = math.max(0, math.min(math.max(0, #state.streams - SRV_VISIBLE), srvCursor - 3))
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
		local curEp = math.max(1, math.min(#state.episodes, state.epIndex))
		setEpPage(math.floor((curEp - 1) / EP_PAGE_SIZE) + 1, curEp)
	end
end

local function isUnsupportedStream(s)
	if type(s) ~= "table" then
		return false
	end
	local h = tonumber(s.height) or (Extractors and Extractors.parseHeight and s.quality and Extractors.parseHeight(s.quality)) or 0
	if h == 0 and type(s.url) == "string" then
		local u = s.url:lower()
		h = tonumber(u:match("[/_%-%.](2160)p") or u:match("[/_%-%.](1440)p") or u:match("[/_%-%.](1080)p")) or 0
	end
	return h > 720
end

local function selectServerIndex(idx)
	local s = state.streams[idx]
	if isUnsupportedStream(s) then
		if Notifications and Notifications.push then
			Notifications.push("Anikio only supports up to 720p yet", 2600, "warn")
		end
		return
	end
	local cb = onAction
	state.streamIdx = idx
	PlayerSheet.close()
	if cb then
		cb("stream", idx)
	end
end

function PlayerSheet.input(oldPad, pad, oldTouch, touch)
	if not open then
		return
	end
	local function pressed(btn)
		return Controls.check(pad, btn) and not Controls.check(oldPad, btn)
	end

	-- Server picker inside the same right-side Player Options sidebar
	if view == "servers" then
		local count = #state.streams
		if pressed(SCE_CTRL_CIRCLE) then
			if serverReturnToOptions then
				view = "options"
			else
				PlayerSheet.close()
			end
			return
		elseif pressed(SCE_CTRL_TRIANGLE) then
			PlayerSheet.close()
			return
		elseif pressed(SCE_CTRL_UP) and count > 0 then
			srvCursor = srvCursor > 1 and (srvCursor - 1) or count
		elseif pressed(SCE_CTRL_DOWN) and count > 0 then
			srvCursor = srvCursor < count and (srvCursor + 1) or 1
		elseif pressed(SCE_CTRL_CROSS) and count > 0 then
			selectServerIndex(srvCursor)
			return
		end
		if srvCursor - srvScroll > SRV_VISIBLE then
			srvScroll = srvCursor - SRV_VISIBLE
		elseif srvCursor - srvScroll < 1 then
			srvScroll = srvCursor - 1
		end
		if touch and touch.x and not (oldTouch and oldTouch.x) then
			local x0 = 960 - DRAWER_W
			if touch.x < x0 then
				PlayerSheet.close()
			elseif touch.y < HEADER_H then
				if serverReturnToOptions then
					view = "options"
				else
					PlayerSheet.close()
				end
			elseif touch.y >= HEADER_H and touch.y < 544 - FOOTER_H then
				local idx = math.floor((touch.y - HEADER_H) / SRV_ROW_H) + 1 + srvScroll
				if idx >= 1 and idx <= count then
					selectServerIndex(idx)
				end
			end
		end
		return
	end

	-- Right-side paginated episodes list
	if view == "episodes" then
		local offset, count = epPageBounds()
		local vis = epVisibleRows()
		local listTop = HEADER_H + (epIsPaginated() and EP_PAGE_BAR_H or 0)
		if pressed(SCE_CTRL_CIRCLE) then
			view = "options"
			return
		elseif pressed(SCE_CTRL_TRIANGLE) then
			PlayerSheet.close()
			return
		elseif pressed(SCE_CTRL_LEFT) and epIsPaginated() then
			setEpPage(epPage - 1)
			return
		elseif pressed(SCE_CTRL_RIGHT) and epIsPaginated() then
			setEpPage(epPage + 1)
			return
		elseif pressed(SCE_CTRL_UP) and count > 0 then
			epCursor = epCursor > 1 and (epCursor - 1) or count
		elseif pressed(SCE_CTRL_DOWN) and count > 0 then
			epCursor = epCursor < count and (epCursor + 1) or 1
		elseif pressed(SCE_CTRL_CROSS) and count > 0 then
			local picked = offset + epCursor
			local cb = onAction
			PlayerSheet.close()
			if cb then
				cb("episode", picked)
			end
			return
		end
		if epCursor - epScroll > vis then
			epScroll = epCursor - vis
		elseif epCursor - epScroll < 1 then
			epScroll = epCursor - 1
		end
		if touch and touch.x and not (oldTouch and oldTouch.x) then
			local x0 = 960 - DRAWER_W
			if touch.x < x0 then
				PlayerSheet.close()
			elseif touch.y < HEADER_H then
				view = "options"
			elseif epIsPaginated() and touch.y >= HEADER_H and touch.y < listTop then
				if touch.x < x0 + DRAWER_W * 0.35 then
					setEpPage(epPage - 1)
				elseif touch.x > x0 + DRAWER_W * 0.65 then
					setEpPage(epPage + 1)
				end
			elseif touch.y >= listTop and touch.y < 544 - FOOTER_H then
				local row = math.floor((touch.y - listTop) / EP_ROW_H) + 1 + epScroll
				if row >= 1 and row <= count then
					local cb = onAction
					PlayerSheet.close()
					if cb then
						cb("episode", offset + row)
					end
				end
			end
		end
		return
	end

	-- Main right-side Player Options view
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
		if rows[cursor].id ~= "episodes" and rows[cursor].id ~= "stream" then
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
	local surface = colorOr(COLOR_SURFACE, 24, 29, 48)
	local surface2 = colorOr(COLOR_SURFACE2, 36, 44, 72)
	local divider = colorOr(COLOR_DIVIDER, 38, 46, 72)
	local fontCol = colorOr(COLOR_FONT, 240, 244, 255)
	local subCol = colorOr(COLOR_SUBFONT, 152, 164, 198)
	local accent = colorOr(COLOR_ACCENT, 64, 156, 255)
	local accentSoft = colorOr(COLOR_ACCENT_SOFT, 26, 62, 118)
	local titleFont = FONT26 or FONT20 or BONT16

	Graphics.fillRect(0, 960, 0, 544, Color.new(0, 0, 0, math.floor(145 * M)))

	-- Right-side Player Options / Servers / Episodes drawer
	local px = math.floor(960 - DRAWER_W * M)
	Graphics.fillRect(px, 960, 0, 544, surface)
	Graphics.fillRect(px, px + 1, 0, 544, divider)

	-- Header with enlarged title font
	local title
	if view == "episodes" then
		title = "‹  " .. T("PLAYER_EPISODES", "Episodes")
	elseif view == "servers" then
		title = (serverReturnToOptions and "‹  " or "") .. T("PLAYER_SERVER_QUALITY", "Server / Quality")
	else
		title = T("PLAYER_OPTIONS", "Player Options")
	end
	drawTextClip(titleFont, px + 20, 14, title, fontCol, DRAWER_W - 40)
	Graphics.fillRect(px + 16, 944, HEADER_H - 1, HEADER_H, divider)

	if view == "servers" then
		local count = #state.streams
		if count == 0 then
			drawTextClip(FONT16, px + 20, HEADER_H + 24, T("OFF", "None"), subCol, DRAWER_W - 40)
		else
			for r = 1, SRV_VISIBLE do
				local idx = r + srvScroll
				local s = state.streams[idx]
				if not s then
					break
				end
				local ry = HEADER_H + 4 + (r - 1) * SRV_ROW_H
				local active = (idx == srvCursor)
				local isCurrent = (idx == state.streamIdx)
				local unsup = isUnsupportedStream(s)
				if active then
					if UI and UI.roundRect then
						UI.roundRect(px + 10, ry + 3, 950, ry + SRV_ROW_H - 3, 10, accentSoft)
					else
						Graphics.fillRect(px + 10, 950, ry + 3, ry + SRV_ROW_H - 3, accentSoft)
					end
					if UI and UI.selectionRing then
						UI.selectionRing(px + 10, ry + 3, 950, ry + SRV_ROW_H - 3, M)
					end
				end
				if isCurrent then
					Graphics.fillRect(px + 14, px + 18, ry + 12, ry + SRV_ROW_H - 12, accent)
				end
				local name = s.offline and "OFFLINE" or (s.server or ("Server " .. idx))
				local nameCol = unsup and subCol or (isCurrent and accent or fontCol)
				drawTextClip(isCurrent and (BONT16 or FONT16) or FONT16, px + 26, ry + 8, name, nameCol, DRAWER_W - 60)
				local metaParts = {}
				if s.quality and s.quality ~= "" then
					metaParts[#metaParts + 1] = s.quality
				end
				if s.subOrDub and s.subOrDub ~= "" then
					metaParts[#metaParts + 1] = string.upper(s.subOrDub)
				end
				if s.format and s.format ~= "" then
					metaParts[#metaParts + 1] = string.upper(s.format)
				end
				if unsup then
					metaParts[#metaParts + 1] = ">720p"
				end
				local subLine = #metaParts > 0 and table.concat(metaParts, "  ·  ") or ("#" .. idx)
				drawTextClip(FONT13 or FONT16, px + 26, ry + 30, subLine, subCol, DRAWER_W - 60)
			end
			if count > SRV_VISIBLE and UI and UI.scrollbar then
				UI.scrollbar(952, HEADER_H + 4, 544 - FOOTER_H - 4, srvScroll * SRV_ROW_H, count * SRV_ROW_H, SRV_VISIBLE * SRV_ROW_H)
			end
		end
	elseif view == "episodes" then
		local offset, count = epPageBounds()
		local vis = epVisibleRows()
		local listTop = HEADER_H
		if epIsPaginated() then
			local firstEp = offset + 1
			local lastEp = offset + count
			local rangeLabel = string.format("‹   %d–%d  (%d/%d)   ›", firstEp, lastEp, epPage, epTotalPages())
			if UI and UI.roundRect then
				UI.roundRect(px + 14, HEADER_H + 4, 946, HEADER_H + EP_PAGE_BAR_H - 4, 8, surface2)
			else
				Graphics.fillRect(px + 14, 946, HEADER_H + 4, HEADER_H + EP_PAGE_BAR_H - 4, surface2)
			end
			local rw = Font.getTextWidth(FONT13 or FONT16, rangeLabel)
			Font.print(FONT13 or FONT16, math.floor(px + (DRAWER_W - rw) / 2), HEADER_H + 10, rangeLabel, accent)
			listTop = HEADER_H + EP_PAGE_BAR_H
		end
		for r = 1, vis do
			local rowIdx = r + epScroll
			local realIdx = offset + rowIdx
			local ep = rowIdx <= count and state.episodes[realIdx] or nil
			if not ep then
				break
			end
			local ry = listTop + (r - 1) * EP_ROW_H
			local active = (rowIdx == epCursor)
			local isCurrent = (realIdx == state.epIndex)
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
			local epName = ep.Name or ("Episode " .. realIdx)
			drawTextClip(isCurrent and (BONT16 or FONT16) or FONT16, tx, ry + 13, epName, isCurrent and accent or fontCol, DRAWER_W - 56)
		end
		if count > vis and UI and UI.scrollbar then
			UI.scrollbar(952, listTop + 4, 544 - FOOTER_H - 4, epScroll * EP_ROW_H, count * EP_ROW_H, vis * EP_ROW_H)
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
		local panelL = Language and Settings and Language[Settings.Language] and Language[Settings.Language].PANEL
		local act = view == "episodes" and T("PLAYER_PLAY_NOW", "Play") or (view == "servers" and ((panelL and panelL.SELECT) or "Select") or T("RS_ADJUST", "Adjust"))
		local isSub = view == "episodes" or (view == "servers" and serverReturnToOptions)
		local back = isSub and ((panelL and panelL.BACK) or "Back") or T("RS_CLOSE", "Close")
		DrawButtonHints(942, 544 - FOOTER_H + 11, {{"Cross", act}, {"Circle", back}})
	end
end

return PlayerSheet
