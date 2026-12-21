---Anikio UI kit: drawing primitives and small widgets shared by every screen.
UI = {}

local fillRect = Graphics.fillRect
local fillCircle = Graphics.fillCircle
local drawImage = Graphics.drawImage
local print = Font.print
local getTextWidth = Font.getTextWidth
local floor, min, max, abs, sin, cos, pi = math.floor, math.min, math.max, math.abs, math.sin, math.cos, math.pi

UI.time = 0

---Called once per frame by main loop
function UI.tick()
	UI.time = Timer.getTime(GlobalTimer)
end

---Frame-rate independent exponential approach (speed ~ 0.2 = snappy)
function UI.approach(current, target, speed)
	local d = target - current
	if abs(d) < 0.5 then
		return target
	end
	return current + d * (speed or 0.25)
end

---Filled rounded rectangle / capsule pill (smooth endcaps with zero corner notches)
function UI.roundRect(x0, y0, x1, y1, r, color)
	x0, y0, x1, y1 = floor(x0), floor(y0), floor(x1), floor(y1)
	local w, h = x1 - x0, y1 - y0
	if w <= 0 or h <= 0 then
		return
	end
	r = min(r or 8, floor(w / 2), floor(h / 2))
	if r <= 1 or not fillCircle then
		fillRect(x0, x1, y0, y1, color)
		return
	end
	-- True capsule / pill when radius fills the height: 2 endcap circles + exact center strip
	if r * 2 >= h - 1 then
		local cy = y0 + floor(h / 2)
		fillCircle(x0 + r, cy, r, color)
		fillCircle(x1 - r, cy, r, color)
		if x1 - r > x0 + r then
			fillRect(x0 + r, x1 - r, cy - r, cy + r, color)
		end
		return
	end
	fillRect(x0 + r, x1 - r, y0, y1, color)
	fillRect(x0, x1, y0 + r, y1 - r, color)
	fillCircle(x0 + r, y0 + r, r, color)
	fillCircle(x1 - r, y0 + r, r, color)
	fillCircle(x0 + r, y1 - r, r, color)
	fillCircle(x1 - r, y1 - r, r, color)
end

---Rounded outline (2px)
function UI.roundOutline(x0, y0, x1, y1, r, color, thickness)
	thickness = thickness or 2
	for i = 0, thickness - 1 do
		Graphics.fillEmptyRect(x0 + i, x1 - i, y0 + i, y1 - i, color)
	end
end

local ellipsisCache = setmetatable({}, {__mode = "k"})
local ellipsisCount = 0
local ELLIPSIS_MAX = 2000 -- long sessions scroll through thousands of titles: keep the cache bounded

---Returns `text` cut with "…" to fit `maxWidth`
function UI.ellipsize(font, text, maxWidth)
	text = tostring(text or "")
	if getTextWidth(font, text) <= maxWidth then
		return text
	end
	local fc = ellipsisCache[font]
	if not fc then
		fc = {}
		ellipsisCache[font] = fc
	end
	local key = maxWidth .. "\0" .. text
	local cached = fc[key]
	if cached then
		return cached
	end
	local chars = {}
	for c in it_utf8(text) do
		chars[#chars + 1] = c
	end
	local lo, hi = 0, #chars
	while lo < hi do
		local mid = floor((lo + hi + 1) / 2)
		if getTextWidth(font, table.concat(chars, "", 1, mid) .. "…") <= maxWidth then
			lo = mid
		else
			hi = mid - 1
		end
	end
	local result = table.concat(chars, "", 1, lo) .. "…"
	ellipsisCount = ellipsisCount + 1
	if ellipsisCount > ELLIPSIS_MAX then
		ellipsisCache = setmetatable({}, {__mode = "k"})
		ellipsisCount = 0
		fc = {}
		ellipsisCache[font] = fc
	end
	fc[key] = result
	return result
end

---Prints text clipped with ellipsis
function UI.text(font, x, y, text, color, maxWidth)
	if maxWidth then
		text = UI.ellipsize(font, text, maxWidth)
	end
	print(font, x, y, text, color)
end

function UI.textCenter(font, cx, y, text, color, maxWidth)
	if maxWidth then
		text = UI.ellipsize(font, text, maxWidth)
	end
	print(font, cx - floor(getTextWidth(font, text) / 2), y, text, color)
end

function UI.textRight(font, x1, y, text, color)
	print(font, x1 - getTextWidth(font, text), y, text, color)
end

---Pill / chip. Returns its width.
function UI.chip(x, y, text, selected, font)
	font = font or FONT16
	local padX = 16
	local w = getTextWidth(font, text) + padX * 2
	local h = 32
	if selected then
		UI.roundRect(x, y, x + w, y + h, 16, COLOR_ACCENT)
		print(font, x + padX, y + 6, text, COLOR_ON_ACCENT)
	else
		UI.roundRect(x, y, x + w, y + h, 16, COLOR_SURFACE2)
		print(font, x + padX, y + 6, text, COLOR_SUBFONT)
	end
	return w
end

---Small count badge centered at x,y
function UI.badge(x, y, count, bg, fg)
	if not count or count == 0 then
		return
	end
	local text = count > 999 and "999+" or tostring(count)
	local w = max(24, getTextWidth(BONT16, text) + 16)
	UI.roundRect(x - w / 2, y - 12, x + w / 2, y + 12, 12, bg or COLOR_DANGER)
	print(BONT16, x - getTextWidth(BONT16, text) / 2, y - 9, text, fg or COLOR_WHITE)
end

---Label tag on a cover corner (e.g. episode count, downloaded, in-library). Returns width
function UI.tag(x, y, text, bg, fg)
	local padX = 10
	local w = getTextWidth(BONT16, text) + padX * 2
	UI.roundRect(x, y, x + w, y + 26, 8, bg)
	print(BONT16, x + padX, y + 4, text, fg)
	return w
end

---Compact rounded pill badge (e.g. "720p", "HLS", "SUB", "OFFLINE"). Returns width.
function UI.pill(x, y, text, bg, fg, font)
	font = font or FONT13
	local padX = font == FONT13 and 10 or 12
	local h = font == FONT13 and 24 or 26
	local w = getTextWidth(font, text) + padX * 2
	UI.roundRect(x, y, x + w, y + h, floor(h / 2), bg or COLOR_SURFACE2)
	print(font, x + padX, y + 4, text, fg or COLOR_FONT)
	return w
end

---Horizontal progress bar (clamped cleanly at tiny values)
function UI.progress(x0, y, x1, h, value, bg, fg)
	local totalW = x1 - x0
	if totalW <= 0 then
		return
	end
	value = max(0, min(1, value or 0))
	local r = floor(h / 2)
	UI.roundRect(x0, y, x1, y + h, r, bg or COLOR_SURFACE2)
	if value > 0 then
		local fillW = min(totalW, max(min(h, totalW), totalW * value))
		UI.roundRect(x0, y, x0 + fillW, y + h, r, fg or COLOR_ACCENT)
	end
end

---Animated indeterminate progress bar (sliding pill sweep for resolving/preparing states)
function UI.progressIndeterminate(x0, y, x1, h, bg, fg)
	local totalW = x1 - x0
	if totalW <= 0 then
		return
	end
	local r = floor(h / 2)
	UI.roundRect(x0, y, x1, y + h, r, bg or COLOR_SURFACE2)
	local segW = max(h * 3, totalW * 0.28)
	local phase = (UI.time / 1200) % 1
	local s = x0 - segW + (totalW + segW) * phase
	local a, b = max(x0, s), min(x1, s + segW)
	if b - a >= max(4, h) then
		UI.roundRect(a, y, b, y + h, r, fg or COLOR_ACCENT)
	end
end

---Material-like circular spinner made of fading dots
function UI.spinner(cx, cy, r, color)
	color = color or COLOR_ACCENT
	local t = UI.time / 90
	local cr, cg, cb = Color.getR(color), Color.getG(color), Color.getB(color)
	for i = 0, 7 do
		local a = (i / 8) * 2 * pi + t * 0.35
		local alpha = 255 * (((i + floor(t)) % 8) + 1) / 8
		if fillCircle then
			fillCircle(cx + cos(a) * r, cy + sin(a) * r, 3, ColorA(cr, cg, cb, alpha))
		else
			fillRect(cx + cos(a) * r - 2, cx + cos(a) * r + 2, cy + sin(a) * r - 2, cy + sin(a) * r + 2, ColorA(cr, cg, cb, alpha))
		end
	end
end

---Animated placeholder for loading covers
function UI.shimmer(x0, y0, x1, y1)
	fillRect(x0, x1, y0, y1, COLOR_COVER)
	local w = x1 - x0
	local phase = (UI.time % 1400) / 1400
	local sx = x0 - w * 0.6 + phase * w * 2.2
	local bandW = w * 0.35
	local a0, a1 = max(x0, sx), min(x1, sx + bandW)
	if a1 > a0 then
		fillRect(a0, a1, y0, y1, ColorA(255, 255, 255, THEME_IS_DARK and 14 or 40))
	end
end

---Toggle switch (on/off), x,y = top-left. 40x22
function UI.toggle(x, y, on)
	if on then
		UI.roundRect(x, y, x + 40, y + 22, 11, COLOR_ACCENT)
		if fillCircle then
			fillCircle(x + 29, y + 11, 8, COLOR_ON_ACCENT)
		end
	else
		if COLOR_DIVIDER then
			UI.roundRect(x - 1, y - 1, x + 41, y + 23, 12, COLOR_DIVIDER)
		end
		UI.roundRect(x, y, x + 40, y + 22, 11, COLOR_SURFACE2)
		if fillCircle then
			fillCircle(x + 11, y + 11, 8, COLOR_SUBFONT)
		end
	end
end

-- Help texts name buttons as ✕ ○ □ △ START SELECT; on screen they become the same button icons as the hint bar
-- (the font's own symbols have mismatched sizes). ButtonIcon swaps ✕/○ for the Japanese layout.
local BUTTON_TOKENS = {{"✕", "Cross"}, {"○", "Circle"}, {"□", "Square"}, {"△", "Triangle"}, {"START", "Start"}, {"SELECT", "Select"}, {"(L)", "L"}, {"(R)", "R"}}
local rawsub = string.rawsub or string.sub
local segmentCache = {}

---@return table {"text" | {icon = name}, ...}
local function buttonSegments(line)
	local segs = segmentCache[line]
	if segs then
		return segs
	end
	segs = {}
	local pos = 1
	while true do
		local best, bestEnd, bestIcon = nil, nil, nil
		for _, t in ipairs(BUTTON_TOKENS) do
			local s, e = line:find(t[1], pos, true)
			if s and (not best or s < best) then
				best, bestEnd, bestIcon = s, e, t[2]
			end
		end
		if not best then
			break
		end
		if best > pos then
			segs[#segs + 1] = rawsub(line, pos, best - 1)
		end
		segs[#segs + 1] = {icon = bestIcon}
		pos = bestEnd + 1
	end
	if pos <= #line then
		segs[#segs + 1] = rawsub(line, pos)
	end
	segmentCache[line] = segs
	return segs
end

---Centered line where button names are drawn as button icons.
---physical: the icons of the buttons as printed (no ✕/○ swap for the Japanese layout)
function UI.textCenterButtons(font, cx, y, line, color, physical)
	local function iconOf(name)
		return physical and ButtonsIcons[name] or ButtonIcon(name)
	end
	local segs = buttonSegments(line)
	if #segs == 1 and type(segs[1]) == "string" then
		print(font, cx - floor(getTextWidth(font, line) / 2), y, line, color)
		return
	end
	local width = 0
	for _, seg in ipairs(segs) do
		if type(seg) == "string" then
			width = width + getTextWidth(font, seg)
		else
			local icon = iconOf(seg.icon)
			width = width + (icon and Graphics.getImageWidth(icon.e) + 6 or 0)
		end
	end
	local x = cx - floor(width / 2)
	for _, seg in ipairs(segs) do
		if type(seg) == "string" then
			print(font, x, y, seg, color)
			x = x + getTextWidth(font, seg)
		else
			local icon = iconOf(seg.icon)
			if icon then
				Graphics.drawImage(x + 3, y + 4, icon.e)
				x = x + Graphics.getImageWidth(icon.e) + 6
			end
		end
	end
end

---Centered empty state message with a kaomoji
function UI.emptyState(cx, cy, title, subtitle, face)
	if face then
		UI.textCenter(FONT26, cx, cy - 60, face, COLOR_SUBFONT)
	end
	UI.textCenter(BONT16, cx, cy - 10, title or "", COLOR_FONT, 640)
	if subtitle then
		local lines = ToLines(subtitle)
		for i, line in ipairs(lines) do
			UI.textCenterButtons(FONT16, cx, cy + 14 + (i - 1) * 22, line, COLOR_SUBFONT)
		end
	end
end

---Selection highlight used by lists (soft accent fill + accent bar)
function UI.listHighlight(x0, y0, x1, y1, focused)
	local pulse = 0.5 + 0.5 * sin(UI.time / 260)
	UI.roundRect(x0, y0, x1, y1, 10, focused and COLOR_ACCENT_SOFT or COLOR_SURFACE2)
	if focused then
		fillRect(x0 + 2, x0 + 6, y0 + 10, y1 - 10, WithAlpha(COLOR_ACCENT, 160 + 95 * pulse))
	end
end

---Selection outline for menus and side panels (accent colored, softly breathing)
---@param alpha number|nil 0..1 fade multiplier
function UI.selectionRing(x0, y0, x1, y1, alpha)
	local pulse = 0.5 + 0.5 * sin(UI.time / 260)
	local c = WithAlpha(COLOR_ACCENT, (170 + 85 * pulse) * (alpha or 1))
	UI.roundOutline(x0, y0, x1, y1, 10, c, 2)
end

---Focus ring around covers
function UI.focusRing(x0, y0, x1, y1)
	local pulse = 0.5 + 0.5 * sin(UI.time / 260)
	local outer = WithAlpha(COLOR_ACCENT, 80 + 50 * pulse)
	local inner = WithAlpha(COLOR_ACCENT, 195 + 60 * pulse)
	Graphics.fillEmptyRect(x0 - 4, x1 + 4, y0 - 4, y1 + 4, outer)
	for i = 1, 3 do
		Graphics.fillEmptyRect(x0 - i, x1 + i, y0 - i, y1 + i, inner)
	end
end

---Screen header (title + optional subtitle + optional hairline divider), drawn inside content area
function UI.header(title, subtitle, x, dividerY)
	x = x or (Config.RAIL_WIDTH + 16)
	local titleStr = UI.ellipsize(BONT30, title or "", 560)
	print(BONT30, x, 10, titleStr, COLOR_FONT)
	if subtitle and subtitle ~= "" then
		local sx = x + getTextWidth(BONT30, titleStr) + 12
		local maxSubW = max(60, 944 - sx - 16)
		UI.text(FONT16, sx, 22, subtitle, COLOR_SUBFONT, maxSubW)
	end
	if dividerY and COLOR_DIVIDER then
		fillRect(Config.RAIL_WIDTH, 960, dividerY, dividerY + 1, COLOR_DIVIDER)
	end
end

---Draws an icon tinted
function UI.icon(img, x, y, color)
	if img and img.e then
		drawImage(x, y, img.e, color or COLOR_FONT)
	end
end

---Vertical scrollbar on the right edge of content
function UI.scrollbar(x, y0, y1, offset, contentHeight, viewHeight)
	if contentHeight <= viewHeight then
		return
	end
	local h = y1 - y0
	local barH = max(24, h * viewHeight / contentHeight)
	local pos = y0 + (h - barH) * max(0, min(1, offset / (contentHeight - viewHeight)))
	UI.roundRect(x, pos, x + 4, pos + barH, 2, WithAlpha(COLOR_SUBFONT, 150))
end

---Shows the system keyboard and blocks until the user finishes.
---@return string|nil text (nil if cancelled)
function TextInput(title, default, maxLen, kbType)
	Keyboard.show(title or "", tostring(default or ""), maxLen or 128, kbType or TYPE_DEFAULT, MODE_TEXT, OPT_NO_AUTOCAP)
	-- the system keyboard takes a moment to appear when the app is busy (a global search downloading covers...): a
	-- title and a spinner instead of a bare screen until it covers them
	local ls = Language[Settings.Language]
	local LO = ls and (ls.ANIKIO or ls.OTAKIO) or {}
	local en = Language.English and (Language.English.ANIKIO or Language.English.OTAKIO) or {}
	local hint = LO.OPENING_KEYBOARD or en.OPENING_KEYBOARD or ""
	while Keyboard.getState() == RUNNING do
		Graphics.initBlend()
		Screen.clear(COLOR_BACK)
		UI.textCenter(FONT20, 480, 220, title or "", COLOR_FONT, 800)
		UI.spinner(480, 290, 12)
		UI.textCenter(FONT16, 480, 320, hint, COLOR_SUBFONT, 800)
		Graphics.termBlend()
		Screen.waitVblankStart()
		Screen.flip()
	end
	if Diag and Diag.excuseFrame then
		Diag.excuseFrame() -- the typing time is not a hitch of the app
	end
	local result = nil
	if Keyboard.getState() == FINISHED then
		result = Keyboard.getInput()
	end
	Keyboard.clear()
	return result
end
