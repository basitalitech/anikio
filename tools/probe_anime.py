#!/usr/bin/env python3
"""Sandboxed CLI probe for Anikio anime Lua extensions (uses system luajit).

Usage:
  python3 tools/probe_anime.py docs/sample_extension.lua
"""
import os, shutil, subprocess, sys, tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

PROBE_LUA = r"""
local root, extPath = arg[1], arg[2]
local function fail(msg) io.stderr:write("FAIL: " .. tostring(msg) .. "\n"); os.exit(1) end

dofile(root .. "/source/assets/libs/config.lua")
dofile(root .. "/source/assets/libs/hls.lua")
dofile(root .. "/source/assets/libs/subtitles.lua")
dofile(root .. "/source/assets/libs/extractors.lua")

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

local env = {
	Parser = Parser, CreateManga = CreateManga,
	HLS = HLS, Subtitles = Subtitles, Extractors = Extractors,
	ipairs = ipairs, pairs = pairs, tostring = tostring, tonumber = tonumber, type = type,
	pcall = pcall, unpack = unpack, select = select,
	string = string, table = table, math = math
}
local chunk, err = loadfile(extPath)
if not chunk then fail("loadfile: " .. tostring(err)) end
setfenv(chunk, env)
local ext = chunk()
if type(ext) ~= "table" then fail("extension did not return a Parser table") end

print(string.format("[probe] %s (ID=%s, Lang=%s)", tostring(ext.Name), tostring(ext.ID), tostring(ext.Lang)))

local list = {}
local popFn = ext.getPopularAnime or ext.getPopularManga
if not popFn then fail("missing getPopularAnime") end
popFn(ext, 1, list)
print(string.format("[probe] popular: %d items", #list))
if #list == 0 then fail("getPopularAnime returned 0 items") end

local eps = {}
local epFn = ext.getEpisodes or ext.getChapters
if not epFn then fail("missing getEpisodes") end
epFn(ext, list[1], eps)
print(string.format("[probe] episodes for '%s': %d", tostring(list[1].Name), #eps))
if #eps == 0 then fail("getEpisodes returned 0 episodes") end

local raw = {}
if not ext.getEpisodeStreams then fail("missing getEpisodeStreams") end
ext:getEpisodeStreams(eps[1], raw)
local streams = Extractors.sortStreams(raw, Config.MAX_VIDEO_HEIGHT or 720)
print(string.format("[probe] streams for '%s': %d", tostring(eps[1].Name), #streams))
if #streams == 0 then fail("getEpisodeStreams returned 0 streams") end
for i, s in ipairs(streams) do
	print(string.format("  [%d] %s | %s | %s | subs=%d | %s", i, s.server, s.quality, s.format, #(s.subtitles or {}), s.url))
end
print("[probe] OK")
"""


def main():
    if len(sys.argv) < 2:
        sys.exit("Usage: python3 tools/probe_anime.py <extension.lua>")
    luajit = shutil.which("luajit")
    if not luajit:
        sys.exit("luajit not found in PATH")
    ext_path = os.path.abspath(sys.argv[1])
    with tempfile.NamedTemporaryFile("w", suffix=".lua", delete=False) as tf:
        tf.write(PROBE_LUA)
        probe_file = tf.name
    try:
        r = subprocess.run([luajit, probe_file, ROOT, ext_path])
        sys.exit(r.returncode)
    finally:
        os.unlink(probe_file)


if __name__ == "__main__":
    main()
