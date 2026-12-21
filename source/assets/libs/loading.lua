---Unified loading indicator (delegates to the themed UI.spinner)
Loading = {}

local status = "NONE"
local loadingCenter = {x = 480, y = 272}
local loadingAnimationTimer = Timer.new()

---@param newStatus string | '"NONE"' | '"WHITE"' | '"BLACK"'
---@param x number
---@param y number
function Loading.setStatus(newStatus, x, y)
	if status == newStatus then
		return
	end
	status = newStatus
	if status ~= "NONE" then
		loadingCenter.x = x or 480
		loadingCenter.y = y or 272
	end
	Timer.reset(loadingAnimationTimer)
end

function Loading.draw()
	if status == "NONE" then
		return
	end
	local alpha = math.min(1, Timer.getTime(loadingAnimationTimer) / 180)
	local color = WithAlpha(COLOR_ACCENT or COLOR_WHITE, 255 * alpha)
	if UI and UI.spinner then
		UI.spinner(loadingCenter.x, loadingCenter.y, 13, color)
	end
end
