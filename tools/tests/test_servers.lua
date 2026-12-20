-- Unit tests for Phase 4B Self-Hosted Media Servers (servers.lua: Jellyfin, Emby, HTTP/WebDAV)
local root = arg and arg[1] or "."

local function eq(a, b, msg)
	if a ~= b then
		error((msg or "assertion failed") .. ": expected " .. tostring(b) .. ", got " .. tostring(a), 2)
	end
end

local savedTables = {}
FS = {
	saveTable = function(p, t) savedTables[p] = t end,
	loadTable = function(p) return savedTables[p] end
}
POST_METHOD = 1
JSON = "application/json"

local queuedTasks = {}
Threads = {
	BACKGROUND = 0,
	addTask = function(key, task) queuedTasks[key] = task end
}
Json = {
	encode = function(t) return "{\"ItemId\":\"" .. tostring(t.ItemId or "") .. "\"}" end,
	decode = function() return {} end
}
Settings = { MaxVideoHeight = 720 }

local registeredParsers = {}
Parser = {
	new = function(self, name, link, lang, id, ver)
		local p = { Name = name, Link = link, Lang = lang, ID = id, Version = ver }
		registeredParsers[id] = p
		return p
	end
}

dofile(root .. "/source/assets/libs/config.lua")
dofile(root .. "/source/assets/libs/servers.lua")

-- 1. Vita Device Profile checks (canDirectPlay)
local safeSource = {
	Id = "ms1",
	Container = "mp4",
	MediaStreams = {
		{ Type = "Video", Codec = "h264", BitDepth = 8, Profile = "High", Level = 41, Height = 720 },
		{ Type = "Audio", Codec = "aac" },
		{ Type = "Subtitle", Codec = "subrip", Index = 2, DisplayTitle = "English", Language = "eng" }
	}
}
eq(Servers.canDirectPlay(safeSource, 720), true, "H.264 8-bit 720p AAC MP4 direct-plays on Vita")

local hevcSource = {
	Id = "ms2",
	Container = "mkv",
	MediaStreams = {
		{ Type = "Video", Codec = "hevc", BitDepth = 10, Height = 720 },
		{ Type = "Audio", Codec = "aac" }
	}
}
eq(Servers.canDirectPlay(hevcSource, 720), false, "HEVC 10-bit requires server transcode")

local hi10pSource = {
	Id = "ms3",
	Container = "mkv",
	MediaStreams = {
		{ Type = "Video", Codec = "h264", BitDepth = 10, Profile = "High 10", Height = 720 },
		{ Type = "Audio", Codec = "aac" }
	}
}
eq(Servers.canDirectPlay(hi10pSource, 720), false, "Hi10P 10-bit H.264 requires server transcode")

local opusSource = {
	Id = "ms4",
	Container = "mkv",
	MediaStreams = {
		{ Type = "Video", Codec = "h264", BitDepth = 8, Height = 720 },
		{ Type = "Audio", Codec = "opus" }
	}
}
eq(Servers.canDirectPlay(opusSource, 720), false, "Opus audio requires server transcode")

local fullHdSource = {
	Id = "ms5",
	Container = "mp4",
	MediaStreams = {
		{ Type = "Video", Codec = "h264", BitDepth = 8, Height = 1080 },
		{ Type = "Audio", Codec = "aac" }
	}
}
eq(Servers.canDirectPlay(fullHdSource, 720), false, "1080p > 720p cap requires server transcode")

-- 2. buildJellyfinStreams: direct + transcode fallback + VTT subtitles + RunTimeTicks duration
local srv = Servers.add({
	id = "home_jf",
	type = "jellyfin",
	name = "Home Jellyfin",
	url = "http://192.168.1.10:8096/",
	userId = "u123",
	token = "tok_abc"
})
eq(registeredParsers["SERVER_home_jf"] ~= nil, true, "registers Jellyfin parser dynamically")

local safeStreams = Servers.buildJellyfinStreams(srv, { Id = "ep1", RunTimeTicks = 14400000000, MediaSources = { safeSource } }, 720)
eq(#safeStreams, 2, "Vita-safe episode gets Direct Play + HLS Transcode fallback")
eq(safeStreams[1].format, "mp4", "Direct Play is first option")
eq(safeStreams[1].durationMs, 1440000, "converts RunTimeTicks to 1440000ms")
eq(#safeStreams[1].subtitles, 1, "extracts text subtitle as VTT URL")
eq(safeStreams[1].subtitles[1].url:find("/Subtitles/2/Stream.vtt", 1, true) ~= nil, true, "maps subtitle index to Stream.vtt")

local hevcStreams = Servers.buildJellyfinStreams(srv, { Id = "ep2", RunTimeTicks = 14400000000, MediaSources = { hevcSource } }, 720)
eq(#hevcStreams, 1, "HEVC episode gets server-side HLS transcode only")
eq(hevcStreams[1].format, "hls", "transcode stream uses HLS")
eq(hevcStreams[1].url:find("VideoCodec=h264", 1, true) ~= nil, true, "transcode profile requests H.264")
eq(hevcStreams[1].url:find("MaxHeight=720", 1, true) ~= nil, true, "transcode profile caps height at 720p")

-- 3. Watch-progress sync
Servers.reportProgress({ ServerId = "home_jf", ItemId = "ep1" }, 1250000, 1440000, true)
eq(queuedTasks["srv_prog_ep1"] ~= nil, true, "queues Jellyfin playback progress POST")
eq(queuedTasks["srv_played_ep1"] ~= nil, true, "queues Jellyfin PlayedItems POST when watched")

-- 4. HTML Directory & WebDAV parsers
local html = [[
<a href="../">Parent Directory</a>
<a href="?C=N;O=D">Name</a>
<a href="Frieren/">Frieren/</a>
<a href="Episode%2010.mp4">Episode 10.mp4</a>
<a href="Episode%202.mp4">Episode 2.mp4</a>
]]
local entries = Servers.parseHtmlDirectory(html, "http://192.168.1.10:8080/anime/")
eq(#entries, 3, "parses 3 valid HTML directory entries")
eq(entries[1].isDir, true, "directories sorted first")
eq(entries[1].name, "Frieren", "directory name decoded")
eq(entries[2].name, "Episode 2.mp4", "natural sort puts Episode 2 before Episode 10")
eq(entries[3].name, "Episode 10.mp4", "Episode 10 second")

local davXml = [[
<d:multistatus xmlns:d="DAV:">
  <d:response><d:href>/dav/anime/</d:href><d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop></d:propstat></d:response>
  <d:response><d:href>/dav/anime/Dandadan/</d:href><d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop></d:propstat></d:response>
  <d:response><d:href>/dav/anime/Ep%2001.mkv</d:href><d:propstat><d:prop><d:resourcetype/></d:prop></d:propstat></d:response>
</d:multistatus>
]]
local davEntries = Servers.parseWebDavXml(davXml, "http://192.168.1.10/dav/anime/")
eq(#davEntries, 2, "WebDAV skips self-directory and parses 2 children")
eq(davEntries[1].name, "Dandadan", "WebDAV collection detected")
eq(davEntries[1].isDir, true, "WebDAV collection marked isDir")
eq(davEntries[2].name, "Ep 01.mkv", "WebDAV file URL-decoded")

print("test_servers.lua: ALL PASSED")
