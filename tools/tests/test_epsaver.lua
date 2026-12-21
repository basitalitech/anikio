-- Unit tests for Phase 5 Offline Episode Downloader (epsaver.lua)
local root = arg and arg[1] or "."

local function eq(a, b, msg)
	if a ~= b then
		error((msg or "assertion failed") .. ": expected " .. tostring(b) .. ", got " .. tostring(a), 2)
	end
end

-- In-memory virtual filesystem + Threads/Http mocks
local vfs = {}
local vdirs = {}
FREAD, FWRITE, FCREATE, FRDWR, END = 1, 2, 3, 4, 2

System = {
	doesFileExist = function(p) return vfs[p] ~= nil end,
	doesDirExist = function(p) return vdirs[p] == true end,
	createDirectory = function(p) vdirs[p] = true end,
	deleteFile = function(p) vfs[p] = nil end,
	rename = function(a, b) vfs[b] = vfs[a]; vfs[a] = nil end,
	openFile = function(p, mode)
		if mode == FCREATE and not vfs[p] then vfs[p] = "" end
		return { path = p, pos = 0 }
	end,
	sizeFile = function(fh) return #(vfs[fh.path] or "") end,
	readFile = function(fh, n) return (vfs[fh.path] or ""):sub(1, n) end,
	writeFile = function(fh, data)
		if fh.atEnd then
			vfs[fh.path] = (vfs[fh.path] or "") .. data
		else
			vfs[fh.path] = data
		end
	end,
	seekFile = function(fh, _, whence)
		if whence == END then fh.atEnd = true end
	end,
	closeFile = function() end
}

FS = {
	read = function(p) return vfs[p] end,
	write = function(p, data) vfs[p] = data end,
	saveTable = function(p, tbl) vfs[p] = tbl end,
	loadTable = function(p) return vfs[p] end
}

local remoteBodies = {
	["https://cdn.example/master.m3u8"] = "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1500000,RESOLUTION=1280x720\n720p.m3u8\n#EXT-X-STREAM-INF:BANDWIDTH=4000000,RESOLUTION=1920x1080\n1080p.m3u8\n",
	["https://cdn.example/720p.m3u8"] = "#EXTM3U\n#EXT-X-TARGETDURATION:6\n#EXTINF:6.0,\nseg1.ts\n#EXTINF:6.5,\nseg2.ts\n#EXT-X-ENDLIST\n",
	["https://cdn.example/ep1.vtt"] = "WEBVTT\n\n00:00:01.000 --> 00:00:04.000\nOffline subtitle!\n"
}

Http = {
	get = function(url) return remoteBodies[url] or "" end
}

local capturedHeaders = {}
Threads = {
	BACKGROUND = 0,
	insertTask = function(key, task)
		capturedHeaders[task.Link] = { task.Header1, task.Header2, task.Header3, task.Header4 }
		if task.Link:find("resume%.mp4") then
			vfs[task.Path] = "PART2"
			key.response = { status = 206 }
		else
			vfs[task.Path] = "FAKE_TS_DATA_" .. task.Link
			key.response = { status = 200 }
		end
	end,
	check = function() return false end,
	getProgress = function() return 1 end
}

ChapterSaver = {
	getKey = function(ep) return "TEST_KEY_" .. tostring(ep.Name):gsub("%s+", "_") end
}
Settings = { MaxVideoHeight = 720 }

dofile(root .. "/source/assets/libs/config.lua")
dofile(root .. "/source/assets/libs/hls.lua")
dofile(root .. "/source/assets/libs/extractors.lua")
dofile(root .. "/source/assets/libs/epsaver.lua")

-- 1. isAnimeEpisode detection
eq(EpisodeSaver.isAnimeEpisode({ Link = "https://cdn.example/ep1.m3u8" }), true, "detects .m3u8 link")
eq(EpisodeSaver.isAnimeEpisode({ Link = "https://cdn.example/ch1", Streams = {{ url = "x" }} }), true, "detects Streams table")
eq(EpisodeSaver.isAnimeEpisode({ Link = "https://manga.example/ch1" }), false, "ignores plain manga chapter")

-- 2. HLS master -> 720p media -> segments + local playlist.m3u8 + sidecar subtitle
local ep = {
	Name = "Episode 1",
	Manga = { Name = "Frieren", ParserID = "TEST", Link = "/frieren" },
	Streams = {
		{
			url = "https://cdn.example/master.m3u8",
			format = "hls",
			quality = "Auto",
			server = "Mirror1",
			headers = { Referer = "https://anime.example/" },
			subtitles = { { label = "English", lang = "en", url = "https://cdn.example/ep1.vtt" } }
		}
	}
}
local dir = "ux0:data/anikio/chapters/" .. ChapterSaver.getKey(ep)
local taskRef = {}
local co = coroutine.create(function()
	return EpisodeSaver.downloadEpisode(ep, dir, taskRef)
end)
local ok, res, meta
while coroutine.status(co) ~= "dead" do
	ok, res, meta = coroutine.resume(co)
	if not ok then error(res) end
end
eq(res, true, "HLS episode download succeeded")
eq(meta.format, "hls", "saved as local HLS")
eq(meta.durationMs, 12500, "computed total duration 12.5s from #EXTINF")
eq(taskRef.kind, "hls", "telemetry records HLS kind")
eq(taskRef.segTotal, 2, "telemetry records total segments = 2")
eq(taskRef.segDone, 2, "telemetry records completed segments = 2")
eq(taskRef.progress, 1, "telemetry reaches progress = 1 on completion")
eq((meta.sizeBytes or 0) > 0, true, "meta.sizeBytes records total downloaded bytes")
eq(taskRef.sizeBytes, meta.sizeBytes, "taskRef.sizeBytes matches saved meta.sizeBytes")
eq(vfs[dir .. "/seg_0001.ts"] ~= nil, true, "downloaded seg_0001.ts")
eq(vfs[dir .. "/seg_0002.ts"] ~= nil, true, "downloaded seg_0002.ts")
eq(vfs[dir .. "/playlist.m3u8"]:find("seg_0001.ts", 1, true) ~= nil, true, "local playlist references seg_0001.ts")
eq(vfs[dir .. "/playlist.m3u8"]:find("#EXT-X-ENDLIST", 1, true) ~= nil, true, "local playlist includes ENDLIST")
eq(vfs[dir .. "/sub_1.vtt"]:find("Offline subtitle!", 1, true) ~= nil, true, "downloaded sidecar .vtt subtitle")

-- 3. Offline playback resolution via EpisodeSaver.getLocalStream
local localStream = EpisodeSaver.getLocalStream(ep, "ux0")
eq(localStream ~= nil, true, "resolves downloaded local stream")
eq(localStream.url, dir .. "/playlist.m3u8", "points to local playlist.m3u8")
eq(localStream.offline, true, "marks stream offline")
eq(#localStream.subtitles, 1, "loads sidecar subtitle text")
eq(localStream.subtitles[1].text:find("Offline subtitle!", 1, true) ~= nil, true, "subtitle text loaded")

-- 4. Direct MP4 HTTP Range resume test
local mp4Path = "ux0:data/anikio/chapters/MP4_RESUME/video.mp4"
vfs[mp4Path .. ".part"] = "PART1_"
local co2 = coroutine.create(function()
	return EpisodeSaver.downloadFile("https://cdn.example/resume.mp4", mp4Path, { Referer = "https://anime.example/" })
end)
local ok2, res2
while coroutine.status(co2) ~= "dead" do
	ok2, res2 = coroutine.resume(co2)
	if not ok2 then error(res2) end
end
eq(res2, true, "MP4 Range resume succeeded")
eq(vfs[mp4Path], "PART1_PART2", "appended 206 chunk onto existing .part file")

print("test_epsaver.lua: ALL PASSED")
