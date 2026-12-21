local ffi = require("ffi")
ffi.cdef [[
    typedef struct Point {
        float x, y;
    } Point_t;
    typedef struct Slider {
        float Y;
        float V;
        float TouchY;
        int ItemID;
    } Slider;
]]

TOUCH_MODES = {
	NONE = 0,
	READ = 1,
	SLIDE = 2,
	MODE = 0
}

CreateSlider = ffi.typeof("Slider")
CreatePoint = ffi.typeof("Point_t")

LUA_GRADIENT = Image:new(Graphics.loadImage("app0:assets/images/gradient.png"))

USERAGENT = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36"

COLOR_WHITE = Color.new(255, 255, 255)
COLOR_BLACK = Color.new(0, 0, 0)
COLOR_GRAY = Color.new(128, 128, 128)
COLOR_DARK_GRAY = Color.new(64, 64, 64)
COLOR_LIGHT_GRAY = Color.new(192, 192, 192)
COLOR_ROYAL_BLUE = Color.new(65, 105, 226)
COLOR_CRIMSON = Color.new(137, 30, 43)

COLOR_COVER = Color.new(101, 115, 146)
COLOR_FONT = COLOR_WHITE
COLOR_SUBFONT = COLOR_GRAY
COLOR_BACK = COLOR_WHITE
COLOR_SELECTED = COLOR_WHITE
COLOR_ICON_EXTRACT = COLOR_WHITE
COLOR_PANEL = COLOR_WHITE

function COLOR_GRADIENT(colorA, colorB, a)
	if a <= 0 then
		return colorA
	elseif a >= 1 then
		return colorB
	end
	local r1, g1, b1, a1 = Color.getR(colorA), Color.getG(colorA), Color.getB(colorA), Color.getA(colorA)
	local r2, g2, b2, a2 = Color.getR(colorB), Color.getG(colorB), Color.getB(colorB), Color.getA(colorB)
	return Color.new(r1 + (r2 - r1) * a, g1 + (g2 - g1) * a, b1 + (b2 - b1) * a, a1 + (a2 - a1) * a)
end

SCE_CTRL_RIGHTPAGE = SCE_CTRL_RTRIGGER
SCE_CTRL_LEFTPAGE = SCE_CTRL_LTRIGGER

SCE_LEFT_STICK_DEADZONE = 20
SCE_LEFT_STICK_SENSITIVITY = 1
SCE_RIGHT_STICK_DEADZONE = 20
SCE_RIGHT_STICK_SENSITIVITY = 1

SCE_CTRL_REAL_CROSS = SCE_CTRL_CROSS
SCE_CTRL_REAL_CIRCLE = SCE_CTRL_CIRCLE

FONT16 = Font.load("app0:roboto.ttf")
FONT20 = Font.load("app0:roboto.ttf")
FONT26 = Font.load("app0:roboto.ttf")
BONT16 = Font.load("app0:robboto.ttf")
BONT30 = Font.load("app0:robboto.ttf")

FONT13 = Font.load("app0:roboto.ttf")
-- names keep the historical sizes; every font is drawn a little larger for readability
Font.setPixelSizes(FONT13, 15)
Font.setPixelSizes(FONT16, 20)
Font.setPixelSizes(BONT16, 20)
Font.setPixelSizes(FONT20, 24)
Font.setPixelSizes(FONT26, 30)
Font.setPixelSizes(BONT30, 34)

-- Settings > Other > Interface text size: the body text (FONT16, BONT16) a bit larger; titles and the small labels
-- (side bar, button hints: FONT13, laid out in fixed widths) keep their size
local UI_TEXT_STEP = {Normal = 0, Large = 2, Larger = 4}
UI_TEXT_SIZES = {"Normal", "Large", "Larger"}
UI_FONT_VERSION = 1
local uiTextSize = "Normal"
function ApplyUIFontSize(size)
	size = UI_TEXT_STEP[size] and size or "Normal"
	if size == uiTextSize then
		return
	end
	uiTextSize = size
	UI_FONT_VERSION = UI_FONT_VERSION + 1
	local d = UI_TEXT_STEP[size]
	Font.setPixelSizes(FONT16, 20 + d)
	Font.setPixelSizes(BONT16, 20 + d)
	if Font.clearWidthCache then
		Font.clearWidthCache()
	end
end

-- FreeType measures the string on every call and screens measure the same labels every frame
do
	local rawWidth = Font.getTextWidth
	local widthCache, cachedCount = setmetatable({}, {__mode = "k"}), 0
	Font.getTextWidth = function(font, text)
		if text == nil then
			return rawWidth(font, text)
		end
		local fc = widthCache[font]
		if not fc then
			fc = {}
			widthCache[font] = fc
		end
		local w = fc[text]
		if not w then
			if cachedCount > 4000 then
				for k in pairs(widthCache) do
					widthCache[k] = nil
				end
				cachedCount = 0
				fc = {}
				widthCache[font] = fc
			end
			w = rawWidth(font, text)
			fc[text] = w
			cachedCount = cachedCount + 1
		end
		return w
	end
	---The widths measured so far no longer hold (a font changed size)
	Font.clearWidthCache = function()
		for k in pairs(widthCache) do
			widthCache[k] = nil
		end
		cachedCount = 0
	end
end

local doesDirExist = System.doesDirExist
local createDirectory = System.createDirectory
local deleteFile = System.deleteFile
local doesFileExist = System.doesFileExist

MANGA_WIDTH = 160
MANGA_HEIGHT = math.floor(MANGA_WIDTH * 1.5)

GlobalTimer = Timer.new()

if not doesDirExist("ux0:data/anikio") then
	createDirectory("ux0:data/anikio")
end

if not doesDirExist("ux0:data/anikio/chapters") then
	createDirectory("ux0:data/anikio/chapters")
end

if not doesDirExist("ux0:data/anikio/cache") then
	createDirectory("ux0:data/anikio/cache")
end

if not doesDirExist("ux0:data/anikio/import") then
	createDirectory("ux0:data/anikio/import")
end

if not doesDirExist("ux0:data/anikio/temp") then
	createDirectory("ux0:data/anikio/temp")
end

if not doesDirExist("ux0:data/anikio/extensions") then
	createDirectory("ux0:data/anikio/extensions")
end

if not doesDirExist("ux0:data/anikio/backups") then
	createDirectory("ux0:data/anikio/backups")
end

-- catalog covers of anime not in the cache (reused by Cache.addManga); stale ones go away at every start
if doesDirExist("ux0:data/anikio/temp/covers") then
	RemoveDirectory("ux0:data/anikio/temp/covers")
end
createDirectory("ux0:data/anikio/temp/covers")

-- leftovers of older builds
if doesFileExist("ux0:data/anikio/temp/auth.html") then
	deleteFile("ux0:data/anikio/temp/auth.html")
end

if doesFileExist("ux0:data/anikio/temp/logo.png") then
	deleteFile("ux0:data/anikio/temp/logo.png")
end

if doesDirExist("uma0:") then
	if not doesDirExist("uma0:data") then
		createDirectory("uma0:data")
	end

	if not doesDirExist("uma0:data/anikio") then
		createDirectory("uma0:data/anikio")
	end

	if not doesDirExist("uma0:data/anikio/chapters") then
		createDirectory("uma0:data/anikio/chapters")
	end

	if not doesDirExist("uma0:data/anikio/import") then
		createDirectory("uma0:data/anikio/import")
	end
end

local openFile, closeFile, readFile, sizeFile, writeFile = System.openFile, System.closeFile, System.readFile, System.sizeFile, System.writeFile

---@param sourcePath string
---@param destPath string
---Copies file source_path to destPath (creates file)
---Example:
---`copyFile("ux0:data/anikio/cache.image","ux0:cover.jpeg") -> cover.jpeg appeared in ux0:`
local function copyFile(sourcePath, destPath)
	local fh1 = openFile(sourcePath, FREAD)
	local fh2 = openFile(destPath, FCREATE)
	local contentFh1 = readFile(fh1, sizeFile(fh1))
	writeFile(fh2, contentFh1, #contentFh1)
	closeFile(fh1)
	closeFile(fh2)
end

CopyFile = copyFile


function BytesToStr(bytes)
	bytes = tonumber(bytes) or 0
	local str = "B"
	if bytes >= 1024 then
		bytes = bytes / 1024
		str = "KB"
		if bytes >= 1024 then
			bytes = bytes / 1024
			str = "MB"
			if bytes >= 1024 then
				bytes = bytes / 1024
				str = "GB"
			end
		end
	end
	if str == "B" then
		return string.format("%d %s", math.floor(bytes), str)
	end
	return string.format("%.1f %s", bytes, str)
end

---Formats seconds into mm:ss or h:mm:ss
function FormatDurationSec(sec)
	sec = math.max(0, math.floor(tonumber(sec) or 0))
	local h = math.floor(sec / 3600)
	local m = math.floor((sec % 3600) / 60)
	local s = sec % 60
	if h > 0 then
		return string.format("%d:%02d:%02d", h, m, s)
	end
	return string.format("%02d:%02d", m, s)
end

---Formats milliseconds into mm:ss or h:mm:ss
function FormatDurationMs(ms)
	return FormatDurationSec(math.floor(math.max(0, tonumber(ms) or 0) / 1000))
end

---@param Name string
---@param Link string
---@param ImageLink string
---@param ParserID integer
---@param RawLink string
---Creates an anime entry table (kept as CreateManga for extension compatibility; aliased as CreateAnime)
function CreateManga(Name, Link, ImageLink, ParserID, RawLink, BrowserLink)
	if Name and Link and ImageLink and ParserID then
		return {
			Name = Name,
			Link = Link,
			ImageLink = ImageLink,
			ParserID = ParserID,
			RawLink = RawLink or "",
			BrowserLink = BrowserLink,
			Data = {}
		}
	else
		return nil
	end
end
CreateAnime = CreateManga

local CJK = {
	{"　", "〿"}, -- CJK punctuation (、。「」)
	{"！", "￯"}, -- full-width forms
	{"가", "힯"}, -- Hangul syllables
	{"ㄱ", "ㆎ"}, -- Hangul jamo
	{"㌀", "㏿"},
	{"︰", "﹏"},
	{"豈", "﫿"},
	{"丽", "𯨟"},
	{"぀", "ゟ"},
	{"゠", "ヿ"},
	{"⺀", "⻿"},
	{"一", "鿿"},
	{"㐀", "䶿"},
	{"𠀀", "𪛟"},
	{"𪜀", "𫜿"},
	{"𫝀", "𫠟"},
	{"𫠠", "𬺯"}
}

function IsCJK(letter)
	for i = 1, #CJK do
		if letter >= CJK[i][1] and letter <= CJK[i][2] then
			return true
		end
	end
	return false
end

local isCJK = IsCJK

local function drawMangaName(Manga)
	Manga.PrintName = {v = UI_FONT_VERSION}
	local width = Font.getTextWidth(BONT16, Manga.Name)
	if width < MANGA_WIDTH - 16 then
		Manga.PrintName.s = Manga.Name
	else
		local f, s = {}, {}
		local tf = false
		for c in it_utf8(Manga.Name) do
			if tf and Font.getTextWidth(BONT16, table.concat(s)) > MANGA_WIDTH - 34 then
				s[#s] = "…"
				if Font.getTextWidth(BONT16, table.concat(s)) > MANGA_WIDTH - 34 then
					s[#s] = nil
					s[#s] = "…"
				end
				break
			elseif tf then
				s[#s + 1] = c
			elseif not tf and Font.getTextWidth(BONT16, table.concat(f)) > MANGA_WIDTH - 24 then
				if isCJK(f[#f]) then
					s[#s + 1] = f[#f]
					f[#f] = nil
				else
					f = table.concat(f)
					local cut = f:match(".+%s(.-)$") or f:match(".+-(.-)$") or f
					for k in it_utf8(cut) do
						s[#s + 1] = k
					end
					s[#s + 1] = c
					f = f:match("^(.+)%s.-$") or f:match("(.+-).-$") or ""
				end
				tf = true
			elseif not tf then
				f[#f + 1] = c
			end
		end
		if type(s) == "table" then
			s = table.concat(s)
		end
		if type(f) == "table" then
			f = table.concat(f)
		end
		s = s:gsub("^(%s+)", "")
		if s == "" then
			s, f = f, ""
		end
		Manga.PrintName.f = f or ""
		Manga.PrintName.s = s
	end
end

local function drawCoverImage(x, y, Manga, M, alpha)
	local width, height = Manga.Image.Width, Manga.Image.Height
	local tint = alpha < 255 and ColorA(255, 255, 255, alpha) or nil
	if width < height then
		local scale = MANGA_WIDTH / width
		local h = MANGA_HEIGHT / scale
		local s_y = (height - h) / 2
		if s_y >= 0 then
			if tint then
				Graphics.drawImageExtended(x, y, Manga.Image.e, 0, s_y, width, h, 0, scale * M, scale * M, tint)
			else
				Graphics.drawImageExtended(x, y, Manga.Image.e, 0, s_y, width, h, 0, scale * M, scale * M)
			end
			return
		end
	end
	local scale = MANGA_HEIGHT / height
	local w = MANGA_WIDTH / scale
	local s_x = (width - w) / 2
	if tint then
		Graphics.drawImageExtended(x, y, Manga.Image.e, s_x, 0, w, height, 0, scale * M, scale * M, tint)
	else
		Graphics.drawImageExtended(x, y, Manga.Image.e, s_x, 0, w, height, 0, scale * M, scale * M)
	end
end

function DrawManga(x, y, Manga)
	local x0, x1, y0, y1 = x - MANGA_WIDTH / 2, x + MANGA_WIDTH / 2, y - MANGA_HEIGHT / 2, y + MANGA_HEIGHT / 2
	if Manga.Image and Manga.Image.e then
		local fade = Manga.ImageFade or 1
		if fade < 1 then
			fade = math.min(1, fade + 0.12)
			Manga.ImageFade = fade
		end
		Graphics.fillRect(x0, x1, y0, y1, COLOR_COVER)
		drawCoverImage(x, y, Manga, 1, 255 * fade)
	else
		UI.shimmer(x0, y0, x1, y1)
	end
	Graphics.drawScaleImage(x0, y1 - 110, LUA_GRADIENT.e, MANGA_WIDTH, 1)
	if COLOR_DIVIDER then
		Graphics.fillEmptyRect(x0, x1, y0, y1, WithAlpha(COLOR_DIVIDER, 170))
	end
	if Manga.Name then
		if not Manga.PrintName or Manga.PrintName.v ~= UI_FONT_VERSION then
			pcall(drawMangaName, Manga)
		else
			local shadow = ColorA(0, 0, 0, 160)
			if Manga.PrintName.f and Manga.PrintName.f ~= "" then
				if y1 - 47 < 544 and y1 - 47 > -16 then
					Font.print(BONT16, x0 + 11, y1 - 46, Manga.PrintName.f, shadow)
					Font.print(BONT16, x0 + 10, y1 - 47, Manga.PrintName.f, COLOR_WHITE)
				end
			end
			if y1 - 27 < 544 and y1 - 27 > -16 then
				Font.print(BONT16, x0 + 11, y1 - 26, Manga.PrintName.s, shadow)
				Font.print(BONT16, x0 + 10, y1 - 27, Manga.PrintName.s, COLOR_WHITE)
			end
		end
	end
end

function DrawDetailsManga(x, y, Manga, M)
	M = M or 1
	if Manga.Image and Manga.Image.e then
		Graphics.fillRect(x - MANGA_WIDTH * M / 2, x + MANGA_WIDTH * M / 2, y - MANGA_HEIGHT * M / 2, y + MANGA_HEIGHT * M / 2, Color.new(0, 0, 0))
		local width, height = Manga.Image.Width, Manga.Image.Height
		local was_drawn = false
		if width < height then
			local scale = MANGA_WIDTH / width
			local h = MANGA_HEIGHT / scale
			local s_y = (height - h) / 2
			if s_y >= 0 then
				Graphics.drawImageExtended(x, y, Manga.Image.e, 0, s_y, width, h, 0, scale * M, scale * M)
				was_drawn = true
			end
		end
		if not was_drawn then
			local scale = MANGA_HEIGHT / height
			local w = MANGA_WIDTH / scale
			local s_x = (width - w) / 2
			Graphics.drawImageExtended(x, y, Manga.Image.e, s_x, 0, w, height, 0, scale * M, scale * M)
		end
	else
		Graphics.fillRect(x - MANGA_WIDTH * M / 2, x + MANGA_WIDTH * M / 2, y - MANGA_HEIGHT * M / 2, y + MANGA_HEIGHT * M / 2, COLOR_COVER)
	end
end
