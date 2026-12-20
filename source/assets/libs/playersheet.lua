---Quick player settings sheet (Triangle while watching an episode).
---Allows live switching of stream server/quality, subtitle track/size/offset, aspect ratio, and night dimmer.
PlayerSheet = {}

local open = false
local cursor = 1
local onAction = nil

local ASPECT_MODES = {"Fit", "Fill", "16:9", "4:3"}
local SUB_SIZES = {"Small", "Medium", "Large"}
local DIM_LEVELS = {0, 20, 40, 60}

local state = {
	streams = {},
	streamIdx = 1,
	subTracks = {},
	subIdx = 0, -- 0 = Off
	subSizeIdx = 2,
	subOffsetMs = 0,
	aspectIdx = 1,
	dimIdx = 1
}

function PlayerSheet.isOpen()
	return open
end

function PlayerSheet.getAspectMode()
	return ASPECT_MODES[state.aspectIdx] or "Fit"
end

function PlayerSheet.getSubSize()
	return SUB_SIZES[state.subSizeIdx] or "Medium"
end

function PlayerSheet.getSubOffsetMs()
	return state.subOffsetMs
end

function PlayerSheet.getDimAlpha()
	local pct = DIM_LEVELS[state.dimIdx] or 0
	return math.floor(255 * pct / 100)
end

function PlayerSheet.open(cfg, callback)
	state.streams = cfg.streams or {}
	state.streamIdx = cfg.streamIdx or 1
	state.subTracks = cfg.subTracks or {}
	state.subIdx = cfg.subIdx or 0
	onAction = callback
	cursor = 1
	open = true
end

function PlayerSheet.close()
	open = false
	onAction = nil
end

local function buildRows()
	local curStream = state.streams[state.streamIdx]
	local streamLabel = curStream and ((curStream.server or "Default") .. " · " .. (curStream.quality or "Auto")) or "None"
	local subLabel = "Off"
	if state.subIdx > 0 and state.subTracks[state.subIdx] then
		local t = state.subTracks[state.subIdx]
		subLabel = t.label or t.lang or ("Track " .. state.subIdx)
	end
	local offsetSign = state.subOffsetMs >= 0 and "+" or ""
	return {
		{id = "stream", label = "Server / Quality", value = streamLabel},
		{id = "subtitle", label = "Subtitles", value = subLabel},
		{id = "sub_size", label = "Subtitle Size", value = SUB_SIZES[state.subSizeIdx]},
		{id = "sub_offset", label = "Subtitle Sync", value = offsetSign .. state.subOffsetMs .. " ms"},
		{id = "aspect", label = "Aspect Ratio", value = ASPECT_MODES[state.aspectIdx]},
		{id = "dim", label = "Night Dimmer", value = (DIM_LEVELS[state.dimIdx] or 0) .. "%"}
	}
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
	elseif rowId == "sub_offset" then
		state.subOffsetMs = math.max(-10000, math.min(10000, state.subOffsetMs + delta * 250))
	elseif rowId == "aspect" then
		state.aspectIdx = ((state.aspectIdx - 1 + delta) % #ASPECT_MODES) + 1
	elseif rowId == "dim" then
		state.dimIdx = ((state.dimIdx - 1 + delta) % #DIM_LEVELS) + 1
	end
end

function PlayerSheet.input(oldPad, pad, oldTouch, touch)
	if not open then
		return
	end
	local rows = buildRows()
	local function pressed(btn)
		return Controls.check(pad, btn) and not Controls.check(oldPad, btn)
	end
	if pressed(SCE_CTRL_CIRCLE) or pressed(SCE_CTRL_TRIANGLE) then
		PlayerSheet.close()
		return
	elseif pressed(SCE_CTRL_UP) then
		cursor = cursor > 1 and (cursor - 1) or #rows
	elseif pressed(SCE_CTRL_DOWN) then
		cursor = cursor < #rows and (cursor + 1) or 1
	elseif pressed(SCE_CTRL_LEFT) then
		cycleRow(rows[cursor].id, -1)
	elseif pressed(SCE_CTRL_RIGHT) or pressed(SCE_CTRL_CROSS) then
		cycleRow(rows[cursor].id, 1)
	end
	-- Tap outside the sheet closes it; tap a row cycles it
	if touch and touch.x and not (oldTouch and oldTouch.x) then
		local x0, y0, x1, y1 = 520, 48, 936, 48 + 54 + #rows * 56 + 16
		if touch.x < x0 or touch.x > x1 or touch.y < y0 or touch.y > y1 then
			PlayerSheet.close()
		else
			local idx = math.floor((touch.y - (y0 + 54)) / 56) + 1
			if idx >= 1 and idx <= #rows then
				cursor = idx
				cycleRow(rows[cursor].id, 1)
			end
		end
	end
end

function PlayerSheet.draw()
	if not open then
		return
	end
	local rows = buildRows()
	local x0, y0, x1 = 520, 48, 936
	local h = 54 + #rows * 56 + 16
	local y1 = y0 + h

	Graphics.fillRect(0, 960, 0, 544, Color.new(0, 0, 0, 120))
	if UI and UI.roundRect then
		UI.roundRect(x0, y0, x1, y1, 14, Color.new(22, 24, 38, 244))
	else
		Graphics.fillRect(x0, x1, y0, y1, Color.new(22, 24, 38, 244))
	end
	Font.print(BONT16 or FONT20, x0 + 20, y0 + 16, "Player Options", Color.new(240, 244, 255))

	for i, row in ipairs(rows) do
		local ry = y0 + 54 + (i - 1) * 56
		local active = (i == cursor)
		if active then
			Graphics.fillRect(x0 + 10, x1 - 10, ry, ry + 48, Color.new(56, 136, 232, 85))
		end
		Font.print(FONT16, x0 + 22, ry + 6, row.label, Color.new(180, 190, 215))
		Font.print(BONT16 or FONT16, x0 + 22, ry + 26, tostring(row.value), active and Color.new(255, 255, 255) or Color.new(225, 232, 248))
	end
end

return PlayerSheet
