---Anikio Offline Episode Downloader (Phase 5).
---Downloads anime episodes for offline Vita playback (ux0: or uma0:):
---  * Direct .mp4/.mkv with HTTP Range resume
---  * HLS .m3u8 segment downloading + local playable playlist.m3u8 bundling (with per-segment resume)
---  * Sidecar .vtt/.srt subtitle downloading
EpisodeSaver = {}

local doesFileExist = System and System.doesFileExist or function() return false end
local doesDirExist = System and System.doesDirExist or function() return false end
local createDirectory = System and System.createDirectory or function() end
local deleteFile = System and System.deleteFile or function() end
local openFile = System and System.openFile or nil
local closeFile = System and System.closeFile or nil
local readFile = System and System.readFile or nil
local writeFile = System and System.writeFile or nil
local sizeFile = System and System.sizeFile or nil
local seekFile = System and System.seekFile or nil
local renameFile = System and System.rename or nil

local function fileSize(path)
	if not doesFileExist(path) or not openFile or not sizeFile or not closeFile then
		return 0
	end
	local fh = openFile(path, FREAD)
	if not fh then
		return 0
	end
	local sz = sizeFile(fh) or 0
	closeFile(fh)
	return sz
end

local function appendFile(destPath, srcPath)
	if not openFile or not readFile or not writeFile or not closeFile or not sizeFile then
		return false
	end
	if not doesFileExist(srcPath) then
		return false
	end
	local src = openFile(srcPath, FREAD)
	if not src then
		return false
	end
	local sz = sizeFile(src) or 0
	local data = sz > 0 and readFile(src, sz) or ""
	closeFile(src)
	if sz <= 0 then
		deleteFile(srcPath)
		return true
	end
	local dst = openFile(destPath, doesFileExist(destPath) and FRDWR or FCREATE)
	if not dst then
		return false
	end
	if seekFile then
		seekFile(dst, 0, END)
	end
	writeFile(dst, data, #data)
	closeFile(dst)
	deleteFile(srcPath)
	return true
end

local function toHeaderSlots(headers, task)
	local i = 1
	if type(headers) == "table" then
		for k, v in pairs(headers) do
			if i > 4 then
				break
			end
			if type(k) == "number" then
				task["Header" .. i] = tostring(v)
			else
				task["Header" .. i] = tostring(k) .. ": " .. tostring(v)
			end
			i = i + 1
		end
	end
	return task
end

---Returns true when `ep` is an anime/video episode rather than a manga chapter.
function EpisodeSaver.isAnimeEpisode(ep)
	if type(ep) ~= "table" then
		return false
	end
	if ep.Streams ~= nil then
		return true
	end
	local parser = ep.Manga and GetParserByID and GetParserByID(ep.Manga.ParserID)
	if parser and parser.getEpisodeStreams ~= nil then
		return true
	end
	if type(ep.Link) == "string" then
		local low = ep.Link:lower()
		if low:find("%.m3u8") or low:find("%.mp4") or low:find("%.mkv") or low:find("%.ts") then
			return true
		end
	end
	return false
end

---Generates a valid local offline HLS media playlist (.m3u8) referencing downloaded segments.
function EpisodeSaver.buildLocalM3u8(media, localSegNames, initMapFile)
	local target = math.max(1, math.ceil(media.targetDuration or 10))
	local lines = {
		"#EXTM3U",
		"#EXT-X-VERSION:3",
		"#EXT-X-TARGETDURATION:" .. tostring(target),
		"#EXT-X-MEDIA-SEQUENCE:0",
		"#EXT-X-PLAYLIST-TYPE:VOD"
	}
	if initMapFile and initMapFile ~= "" then
		lines[#lines + 1] = '#EXT-X-MAP:URI="' .. initMapFile .. '"'
	end
	for i, seg in ipairs(media.segments or {}) do
		local name = localSegNames[i]
		if name then
			lines[#lines + 1] = string.format("#EXTINF:%.3f,", seg.duration or target)
			lines[#lines + 1] = name
		end
	end
	lines[#lines + 1] = "#EXT-X-ENDLIST"
	return table.concat(lines, "\n") .. "\n"
end

---Downloads `url` to `destPath` inside a coroutine with optional HTTP Range resume.
function EpisodeSaver.downloadFile(url, destPath, headers, onProgress)
	local partPath = destPath .. ".part"
	local existing = fileSize(partPath)
	local useRange = existing > 0
	local reqHeaders = {}
	if type(headers) == "table" then
		for k, v in pairs(headers) do
			reqHeaders[k] = v
		end
	end
	local targetPath = useRange and (destPath .. ".chunk") or partPath
	if useRange then
		reqHeaders["Range"] = "bytes=" .. tostring(existing) .. "-"
	end

	local result = {}
	local task = toHeaderSlots(reqHeaders, {
		Type = "FileDownload",
		Link = url,
		Path = targetPath,
		Table = result,
		WantResponse = true,
		Priority = Threads and Threads.BACKGROUND or nil
	})
	Threads.insertTask(result, task)
	while Threads.check(result) do
		local prog = Threads.getProgress and Threads.getProgress(result) or 0
		if onProgress then
			onProgress(prog)
		end
		coroutine.yield("update_count+false", prog, 1)
	end

	local status = result.response and result.response.status or nil
	if useRange then
		if status == 206 and fileSize(targetPath) > 0 then
			appendFile(partPath, targetPath)
		elseif fileSize(targetPath) > 0 then
			-- Server ignored Range (returned 200 full body): replace part file
			if doesFileExist(partPath) then
				deleteFile(partPath)
			end
			if renameFile then
				renameFile(targetPath, partPath)
			else
				appendFile(partPath, targetPath)
			end
		else
			if doesFileExist(targetPath) then
				deleteFile(targetPath)
			end
			return false
		end
	end

	if fileSize(partPath) <= 0 then
		return false
	end
	if doesFileExist(destPath) then
		deleteFile(destPath)
	end
	if renameFile then
		renameFile(partPath, destPath)
	else
		appendFile(destPath, partPath)
	end
	return doesFileExist(destPath) and fileSize(destPath) > 0
end

local function downloadSubtitles(subTracks, dirPath)
	local saved = {}
	if type(subTracks) ~= "table" then
		return saved
	end
	for i, tr in ipairs(subTracks) do
		if type(tr) == "table" then
			local ext = (tr.format or (tr.url and tr.url:lower():match("%.([a-z0-9]+)%??")) or "vtt"):lower()
			if ext ~= "vtt" and ext ~= "srt" and ext ~= "ass" and ext ~= "ssa" then
				ext = "vtt"
			end
			local fname = "sub_" .. i .. "." .. ext
			local fullPath = dirPath .. "/" .. fname
			local ok = false
			if type(tr.text) == "string" and tr.text ~= "" then
				if FS and FS.write then
					FS.write(fullPath, tr.text)
					ok = true
				end
			elseif type(tr.url) == "string" and tr.url ~= "" and Http and Http.get then
				local okBody, body = pcall(Http.get, tr.url, tr.headers)
				if okBody and type(body) == "string" and body ~= "" and FS and FS.write then
					FS.write(fullPath, body)
					ok = true
				end
			end
			if ok then
				saved[#saved + 1] = {
					label = tr.label or tr.lang or ("Track " .. i),
					lang = tr.lang or "",
					format = ext,
					file = fname
				}
			end
		end
	end
	return saved
end

local function isDriveMounted(path)
	local drive = tostring(path or ""):match("^([a-zA-Z0-9]+:)")
	if not drive or drive == "ux0:" then
		return true
	end
	return doesDirExist(drive) or doesDirExist(drive .. "data/anikio")
end

---Downloads an anime episode (HLS segments or direct MP4 + sidecar subtitles) into `dirPath`.
---Must be called inside a ChapterSaver download coroutine.
---Returns `true, meta` on success or `false, errMsg` on failure.
function EpisodeSaver.downloadEpisode(episode, dirPath)
	if not isDriveMounted(dirPath) then
		return false, "Storage drive is not mounted"
	end
	if not doesDirExist(dirPath) then
		createDirectory(dirPath)
	end

	-- 1. Resolve playable streams
	local streams = {}
	if episode.Streams and #episode.Streams > 0 then
		for i = 1, #episode.Streams do
			streams[i] = episode.Streams[i]
		end
	elseif ParserManager and ParserManager.getEpisodeStreams then
		ParserManager.getEpisodeStreams(episode, streams, false)
		while ParserManager.check(streams) do
			coroutine.yield("update_count", 0, 0)
		end
	elseif type(episode.Link) == "string" and episode.Link ~= "" then
		streams[1] = { url = episode.Link, format = episode.Link:lower():find("%.m3u8") and "hls" or "mp4", server = "Direct" }
	end

	local maxH = (Settings and Settings.MaxVideoHeight) or (Config and Config.MAX_VIDEO_HEIGHT) or 720
	if Extractors and Extractors.sortStreams then
		streams = Extractors.sortStreams(streams, maxH)
	end
	local chosen = streams[1]
	if not chosen or not chosen.url then
		return false, "No playable video stream found"
	end

	local isHls = chosen.format == "hls" or tostring(chosen.url):lower():find("%.m3u8") ~= nil
	local meta = {
		quality = chosen.quality or "Offline",
		server = chosen.server or "Downloaded",
		durationMs = chosen.durationMs or 0,
		subtitles = {}
	}

	if isHls then
		if not (Http and Http.get and HLS and HLS.parseMedia) then
			return false, "HLS downloader helpers unavailable"
		end
		local mediaUrl = chosen.url
		local okBody, body = pcall(Http.get, mediaUrl, chosen.headers)
		if not okBody or type(body) ~= "string" or body == "" then
			return false, "Failed to fetch HLS playlist"
		end
		if HLS.isMaster and HLS.isMaster(body) then
			local master = HLS.parseMaster(body, mediaUrl)
			local best = HLS.pickBestVariant(master.variants, maxH)
			if not best or not best.url then
				return false, "No Vita-safe HLS variant found"
			end
			mediaUrl = best.url
			meta.quality = best.name or meta.quality
			okBody, body = pcall(Http.get, mediaUrl, chosen.headers)
			if not okBody or type(body) ~= "string" or body == "" then
				return false, "Failed to fetch HLS media playlist"
			end
		end

		local media = HLS.parseMedia(body, mediaUrl)
		if not media or not media.segments or #media.segments == 0 then
			return false, "HLS playlist contains 0 segments"
		end
		if media.durationMs and media.durationMs > 0 then
			meta.durationMs = media.durationMs
		end

		local initFile = nil
		if media.initMap then
			initFile = "init.mp4"
			local initPath = dirPath .. "/" .. initFile
			if fileSize(initPath) <= 0 then
				if not EpisodeSaver.downloadFile(media.initMap, initPath, chosen.headers) then
					return false, "Failed to download HLS init segment"
				end
			end
		end

		local totalSegs = #media.segments
		local localSegNames = {}
		for i, seg in ipairs(media.segments) do
			if not isDriveMounted(dirPath) then
				return false, "Storage unmounted during download"
			end
			local segName = string.format("seg_%04d.ts", i)
			local segPath = dirPath .. "/" .. segName
			localSegNames[i] = segName
			coroutine.yield("update_count", i - 1, totalSegs)
			if fileSize(segPath) <= 0 then
				local okSeg = false
				for attempt = 1, 3 do
					if EpisodeSaver.downloadFile(seg.url, segPath, chosen.headers, function(p)
						coroutine.yield("update_count+false", (i - 1) + p, totalSegs)
					end) then
						okSeg = true
						break
					end
					coroutine.yield(true)
				end
				if not okSeg then
					return false, "Failed downloading HLS segment " .. i .. "/" .. totalSegs
				end
			end
		end

		local m3u8Content = EpisodeSaver.buildLocalM3u8(media, localSegNames, initFile)
		if FS and FS.write then
			FS.write(dirPath .. "/playlist.m3u8", m3u8Content)
		end
		meta.videoFile = "playlist.m3u8"
		meta.format = "hls"
	else
		local ext = tostring(chosen.url):lower():match("%.([a-z0-9]+)%??") or chosen.format or "mp4"
		if ext ~= "mp4" and ext ~= "mkv" and ext ~= "m4v" and ext ~= "ts" and ext ~= "webm" then
			ext = "mp4"
		end
		local fname = "video." .. ext
		local destPath = dirPath .. "/" .. fname
		local okFile = false
		for attempt = 1, 3 do
			if EpisodeSaver.downloadFile(chosen.url, destPath, chosen.headers, function(p)
				coroutine.yield("update_count+false", math.floor(p * 100), 100)
			end) then
				okFile = true
				break
			end
			coroutine.yield(true)
		end
		if not okFile then
			return false, "Failed to download video file"
		end
		meta.videoFile = fname
		meta.format = ext
	end

	meta.subtitles = downloadSubtitles(chosen.subtitles, dirPath)
	if FS and FS.saveTable then
		FS.saveTable(dirPath .. "/episode.dat", meta)
	end
	return true, meta
end

---Returns a local playable stream table `{url, format, server, quality, durationMs, subtitles}`
---if `episode` has been downloaded offline, or `nil` otherwise.
function EpisodeSaver.getLocalStream(episode, driveHint)
	if not episode or not episode.Manga or not ChapterSaver or not ChapterSaver.getKey then
		return nil
	end
	local k = ChapterSaver.getKey(episode)
	local drives = driveHint and {driveHint} or {"ux0", "uma0"}
	for _, drv in ipairs(drives) do
		if drv ~= "uma0" or doesDirExist("uma0:data/anikio") then
			local dir = drv .. ":data/anikio/chapters/" .. k
			local metaPath = dir .. "/episode.dat"
			if doesFileExist(metaPath) and FS and FS.loadTable then
				local meta = FS.loadTable(metaPath)
				if type(meta) == "table" and type(meta.videoFile) == "string" then
					local videoPath = dir .. "/" .. meta.videoFile
					if doesFileExist(videoPath) then
						local subs = {}
						for _, s in ipairs(meta.subtitles or {}) do
							local subPath = s.file and (dir .. "/" .. s.file) or nil
							local text = subPath and FS.read and FS.read(subPath) or nil
							if text and text ~= "" then
								subs[#subs + 1] = {
									label = s.label or "Subtitles",
									lang = s.lang or "",
									format = s.format or "vtt",
									text = text
								}
							end
						end
						return {
							url = videoPath,
							format = meta.format or "mp4",
							server = "Downloaded",
							quality = meta.quality or "Offline",
							durationMs = meta.durationMs or 0,
							subtitles = subs,
							offline = true
						}
					end
				end
			end
		end
	end
	return nil
end

return EpisodeSaver
