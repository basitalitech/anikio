Notifications = {}

---Order of notification messages
local order = {}

---Active notification message
local notification = nil

local easingFunction = EaseInOutCubic
local animationTimer = Timer.new()

local function accentFor(kind)
	if kind == "success" then
		return COLOR_SUCCESS or COLOR_ACCENT
	elseif kind == "warn" then
		return COLOR_WARNING or COLOR_ACCENT
	elseif kind == "error" then
		return COLOR_DANGER or COLOR_ACCENT
	end
	return COLOR_ACCENT
end

---@param message string
---@param ms number|nil
---@param kind string|nil "info" | "success" | "warn" | "error"
function Notifications.push(message, ms, kind)
	order[#order + 1] = {
		ToLines(message),
		ms or 1100,
		message,
		kind or "info"
	}
end

---@param message string
---@param ms number|nil
---@param kind string|nil
function Notifications.pushUnique(message, ms, kind)
	if notification and notification[3] == message then
		return
	end
	for i = 1, #order do
		if order[i][3] == message then
			return
		end
	end
	order[#order + 1] = {
		ToLines(message),
		ms or 1100,
		message,
		kind or "info"
	}
end

function Notifications.update()
	if not notification or Timer.getTime(animationTimer) > 1000 + notification[2] then
		notification = table.remove(order, 1)
		Timer.reset(animationTimer)
	end
end

---Draws notification on screen (toast card above the hint bar)
function Notifications.draw()
	if not notification then
		return
	end
	local time = Timer.getTime(animationTimer)
	local fade = 0
	if time < 300 then
		fade = time / 300
	elseif time < 300 + notification[2] + 400 then
		fade = 1
	elseif time < 1000 + notification[2] then
		fade = 1 - (time - 700 - notification[2]) / 300
	end
	fade = math.max(0, math.min(1, easingFunction(math.max(0, math.min(1, fade)))))
	local lines = notification[1]
	local maxTextW = 840
	local width = 0
	for i = 1, #lines do
		width = math.max(width, math.min(maxTextW, Font.getTextWidth(FONT20, lines[i])))
	end
	width = math.min(width + 44, 900)
	local height = #lines * 26 + 16
	local x0 = math.floor(480 - width / 2)
	local y0 = math.floor(544 - 34 - height * fade - 8 * fade)
	local a = 255 * fade
	if COLOR_DIVIDER then
		UI.roundRect(x0 - 1, y0 - 1, x0 + width + 1, y0 + height + 1, 13, WithAlpha(COLOR_DIVIDER, a))
	end
	UI.roundRect(x0, y0, x0 + width, y0 + height, 12, WithAlpha(COLOR_SURFACE2, a))
	Graphics.fillRect(x0 + 6, x0 + 10, y0 + 10, y0 + height - 10, WithAlpha(accentFor(notification[4]), a))
	for i = 1, #lines do
		UI.text(FONT20, x0 + 22, y0 + 8 + (i - 1) * 26, lines[i], WithAlpha(COLOR_FONT, a), maxTextW)
	end
end
