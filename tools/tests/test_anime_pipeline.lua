-- End-to-end integration test: sandboxed anime extension -> episodes -> stream resolution -> VideoPlayer
local root = arg and arg[1] or "."

local function eq(a, b, msg)
	if a ~= b then
		error((msg or "assertion failed") .. ": expected " .. tostring(b) .. ", got " .. tostring(a), 2)
	end
end

-- Minimal runtime stubs
SCE_CTRL_CROSS, SCE_CTRL_CIRCLE, SCE_CTRL_SQUARE, SCE_CTRL_TRIANGLE = 1, 2, 4, 8
SCE_CTRL_UP, SCE_CTRL_DOWN, SCE_CTRL_LEFT, SCE_CTRL_RIGHT = 16, 32, 64, 128
SCE_CTRL_LTRIGGER, SCE_CTRL_RTRIGGER = 256, 512
Controls = { check = function(pad, btn) return math.floor(pad / btn) % 2 == 1 end }
Color = { new = function(r, g, b, a) return {r, g, b, a or 255} end }
Graphics = { fillRect = function() end }
Font = { print = function() end, getTextWidth = function(_, s) return #tostring(s) * 8 end }
FONT13, FONT16, FONT20, FONT26, BONT16 = 1, 2, 3, 4, 5
Timer = { new = function() return {t = 0} end, reset = function(x) x.t = 0 end, getTime = function(x) return x.t end }
System = { powerTick = function() end }
MENU, READER, PLAYER = 0, 1, 2
AppMode = MENU

local opened = {}
Player = {
	open = function(url, opts) opened.url, opened.opts, opened.state = url, opts, "playing" end,
	play = function() opened.state = "playing" end,
	pause = function() opened.state = "paused" end,
	close = function() opened.state = "idle" end,
	seek = function() end,
	getState = function() return opened.state or "idle" end,
	getInfo = function() return { positionMs = 3000, durationMs = 596000, bufferedMs = 30000, width = 1280, height = 720 } end,
	draw = function() end
}

-- Minimal Parser + CreateManga contract matching source/assets/libs/parser.lua
local parsers = {}
Parser = {}
function Parser:new(Name, Link, Lang, ID, Version)
	local p = { Name = Name, Link = Link, Lang = Lang, ID = ID, Version = Version or 1 }
	parsers[ID] = p
	return p
end
function CreateManga(Name, Link, ImageLink, ParserID, RawLink)
	return { Name = Name, Link = Link, ImageLink = ImageLink, ParserID = ParserID, RawLink = RawLink }
end

dofile(root .. "/source/assets/libs/config.lua")
dofile(root .. "/source/assets/libs/hls.lua")
dofile(root .. "/source/assets/libs/subtitles.lua")
dofile(root .. "/source/assets/libs/extractors.lua")
dofile(root .. "/source/assets/libs/playersheet.lua")
dofile(root .. "/source/assets/libs/player.lua")

-- Load sample extension inside a strict sandbox (no os, io, debug, require)
local env = {
	Parser = Parser,
	CreateManga = CreateManga,
	ipairs = ipairs, pairs = pairs, tostring = tostring, tonumber = tonumber, type = type,
	string = string, table = table, math = math
}
local chunk, err = loadfile(root .. "/docs/sample_extension.lua")
if not chunk then error(err) end
setfenv(chunk, env)
local ext = chunk()

-- 1. Browse popular anime
local list = {}
ext:getPopularAnime(1, list)
eq(#list, 2, "2 sample anime returned")
eq(list.NoPages, true, "NoPages flag set")

-- 2. Search anime
local found = {}
ext:searchAnime("sintel", 1, found)
eq(#found, 1, "search matched Sintel")

-- 3. Fetch episodes
local eps = {}
ext:getEpisodes(list[1], eps)
eq(#eps, 1, "1 episode for Big Buck Bunny")

-- 4. Async pendingStreams -> VideoPlayer resolution
local pending = {}
VideoPlayer.load(eps, 1, { pendingStreams = pending })
eq(AppMode, PLAYER, "player entered PLAYER mode while resolving")
eq(opened.url, nil, "Player.open waits until streams resolve")

ext:getEpisodeStreams(eps[1], pending)
pending.Done = true
VideoPlayer.update()
eq(opened.url, "https://test-streams.mux.dev/x36xhzz/x36xhzz.m3u8", "VideoPlayer opened resolved HLS URL")
eq(opened.opts.headers.Referer, "https://test-streams.mux.dev/", "Referer header passed to native Player")

VideoPlayer.draw()
VideoPlayer.close()
eq(AppMode, MENU, "clean exit to MENU")

print("test_anime_pipeline.lua: ALL PASSED")
