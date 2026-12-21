---Anikio Episode Download Queue & Local Video Library Importer.
---Kept under the `ChapterSaver` global name so all existing screens, cache keys, and extensions keep working.
ChapterSaver = {}

local allKeys = {}
local orderList = {}
local currentTask = nil
local Downloading = {}
local diskSizeCache = {}
local epMetaCache = {}

local function padNumber(n)
	n = n:gsub("^0+", "")
	return #n < 20 and string.rep("0", 20 - #n) .. n or n
end

local function naturalLess(a, b)
	local ka = a:lower():gsub("%d+", padNumber)
	local kb = b:lower():gsub("%d+", padNumber)
	if ka ~= kb then
		return ka < kb
	end
	return a < b
end
ChapterSaver.naturalLess = naturalLess

local CHAPTERSAV_PATH = "ux0:data/anikio/c.c"

local writeFile = System.writeFile
local closeFile = System.closeFile
local deleteFile = System.deleteFile
local openFile = System.openFile
local readFile = System.readFile
local sizeFile = System.sizeFile
local doesFileExist = System.doesFileExist
local doesDirExist = System.doesDirExist
local createDirectory = System.createDirectory
local listDirectory = System.listDirectory
local getFreeSpace = System.getFreeSpace
local removeDirectory = RemoveDirectory
local copyFile = CopyFile

local function getKey(chapter)
	return AsciiKey((chapter.Manga.ParserID .. chapter.Manga.Link):gsub("%p", "") .. "_" .. chapter.Link:gsub("%p", ""))
end
ChapterSaver.getKey = getKey

local IMAGE_EXT = {jpg = true, jpeg = true, png = true, bmp = true, webp = true}
local function isImageName(name)
	local ext = string.match(string.lower(name or ""), "%.(%w+)$")
	return IMAGE_EXT[ext] == true
end

local is_notifyied = false
local is_notify_needed = true
local are_saved_chapters_updated = false

local function invalidateDiskCache()
	diskSizeCache = {}
	epMetaCache = {}
end

local function folderBytes(dir)
	local sum = 0
	for _, f in ipairs(listDirectory(dir) or {}) do
		if f.directory then
			sum = sum + folderBytes(dir .. "/" .. f.name)
		else
			sum = sum + (f.size or 0)
		end
	end
	return sum
end

---Updates active download / import coroutine queue
function ChapterSaver.update()
	if #orderList == 0 and currentTask == nil then
		is_notifyied = false
		return
	end
	if not currentTask then
		currentTask = table.remove(orderList, 1)
		are_saved_chapters_updated = false
		local drive = currentTask.Drive or "ux0"
		if currentTask.Type == "Download" and drive == "uma0" and not doesDirExist("uma0:data/anikio") then
			currentTask.ErrorMsg = "External storage (uma0:) is not mounted"
			Notifications.push(currentTask.ErrorMsg, 2200, "error")
			DownloadHistory.add(currentTask, "failed")
			Downloading[currentTask.Key] = nil
			currentTask = nil
			return
		end
		if currentTask.Type == "Download" and getFreeSpace(drive .. ":") < 40 * 1024 * 1024 then
			currentTask.ErrorMsg = Language[Settings.Language].NOTIFICATIONS.NO_SPACE_LEFT
			if not is_notifyied then
				Notifications.push(currentTask.ErrorMsg, 2200, "error")
				is_notifyied = true
			end
			DownloadHistory.add(currentTask, "failed")
			Downloading[currentTask.Key] = nil
			currentTask = nil
			return
		end
		currentTask.stage = "resolving"
		currentTask.F = coroutine.create(currentTask.F)
	else
		if coroutine.status(currentTask.F) ~= "dead" then
			local t0 = Diag and Diag.now and Diag.now()
			local ok, msg, var1, var2 = coroutine.resume(currentTask.F)
			if t0 then
				Diag.slow("download task " .. tostring(currentTask.Type), Diag.now() - t0)
			end
			if ok then
				if currentTask.Destroy and msg and msg ~= "update_count+false" then
					if currentTask.Notify and not Settings.SilentDownloads then
						Notifications.push(string.format(Language[Settings.Language].NOTIFICATIONS.CANCEL_DOWNLOAD, currentTask.MangaName, currentTask.ChapterName))
					end
					DownloadHistory.add(currentTask, "canceled")
					Downloading[currentTask.Key] = nil
					are_saved_chapters_updated = false
					currentTask = nil
				elseif msg == "update_count" or msg == "update_count+false" then
					currentTask.page = var1
					currentTask.page_count = var2
					if var2 and var2 > 0 and (not currentTask.progress or currentTask.progress == 0) then
						currentTask.progress = math.max(0, math.min(1, (var1 or 0) / var2))
					end
				end
			else
				Console.error("Download error: " .. tostring(msg))
				currentTask.ErrorMsg = tostring(msg)
				DownloadHistory.add(currentTask, "failed")
				Downloading[currentTask.Key] = nil
				are_saved_chapters_updated = false
				currentTask = nil
			end
		else
			if not currentTask.Fail then
				if currentTask.Type == "Download" and not Settings.SilentDownloads then
					Notifications.push(string.format(Language[Settings.Language].NOTIFICATIONS.END_DOWNLOAD, currentTask.MangaName, currentTask.ChapterName), nil, "success")
				elseif currentTask.Type == "Import" then
					Notifications.push(Language[Settings.Language].NOTIFICATIONS.IMPORT_COMPLETED, nil, "success")
				end
			end
			DownloadHistory.add(currentTask, currentTask.Fail and "failed" or "ok")
			Downloading[currentTask.Key] = nil
			are_saved_chapters_updated = false
			invalidateDiskCache()
			currentTask = nil
		end
	end
end

---@param chapter table
---Queues an anime episode download via EpisodeSaver
function ChapterSaver.downloadChapter(chapter, silent)
	if not chapter or not chapter.Manga then
		return
	end
	local k = getKey(chapter)
	if Downloading[k] then
		return
	end
	local task = {
		Type = "Download",
		Key = k,
		MangaName = chapter.Manga.Name,
		ChapterName = chapter.Name,
		ChapterLink = chapter.Link,
		Manga = chapter.Manga,
		Drive = Settings.getSaveDrivePath(),
		stage = "queued",
		kind = nil,
		quality = nil,
		progress = 0,
		segDone = 0,
		segTotal = 0,
		bytesDone = 0,
		bytesTotal = 0,
		speedBps = 0,
		etaSec = nil,
		sizeBytes = 0
	}
	task.F = function()
		local FolderPath = task.Drive .. ":data/anikio/chapters/"
		if not doesDirExist(FolderPath .. k) then
			createDirectory(FolderPath .. k)
		end
		local okEp, metaOrErr = EpisodeSaver.downloadEpisode(chapter, FolderPath .. k, task)
		if not okEp then
			task.ErrorMsg = tostring(metaOrErr or Language[Settings.Language].NOTIFICATIONS.NET_PROBLEM)
			Notifications.pushUnique(task.ErrorMsg, 2200, "error")
			removeDirectory(FolderPath .. k)
			task.Fail = true
			Downloading[k] = nil
			return
		end
		if type(metaOrErr) == "table" then
			task.sizeBytes = metaOrErr.sizeBytes or task.sizeBytes
			task.quality = metaOrErr.quality or task.quality
		end
		local fh = openFile(FolderPath .. k .. "/done.txt", FCREATE)
		writeFile(fh, "1", 1)
		closeFile(fh)
		allKeys[k] = task.Drive
		ChapterSaver.save()
		invalidateDiskCache()
		Downloading[k] = nil
	end
	Downloading[k] = task
	are_saved_chapters_updated = false
	orderList[#orderList + 1] = task
	if not silent and not Settings.SilentDownloads then
		Notifications.push(string.format(Language[Settings.Language].NOTIFICATIONS.START_DOWNLOAD, chapter.Manga.Name, chapter.Name))
	end
end

---Imports a local video file or series folder (with optional season subfolders & cover image) into Library.
function ChapterSaver.importManga(path)
	local hash = 5381
	for i = 1, #path do
		hash = (hash * 33 + string.byte(path, i)) % 4294967296
	end
	local Manga = CreateManga(path:match(".*/(.*)%..-$") or path:match(".*/(.-)$"), string.format("local:%08x%x", hash, #path), "", "IMPORTED", "local:video")
	Manga.Location = path:find("^uma0:") and "uma0" or "ux0"
	Downloading[path] = {
		Type = "Import",
		Key = path,
		MangaName = Manga.Name,
		Drive = "ux0",
		ChapterName = "Importing",
		stage = "resolving",
		progress = 0
	}
	local this = Downloading[path]
	this.F = function()
		if not doesDirExist(path) and Import and Import.isVideoFile and Import.isVideoFile(path) then
			local dirPath = path:match("(.*/)") or ""
			local fileName = path:match(".*/(.-)$") or path
			local entries = listDirectory(dirPath) or {}
			local ext = Import.getExtension(fileName) or "mp4"
			local subs = Import.findSidecarSubtitles(dirPath, fileName, entries)
			local ep = {
				Name = fileName:match("^(.*)%..-$") or fileName,
				Link = path,
				Path = path,
				EpisodeNumber = 1,
				Manga = Manga,
				Streams = {{url = path, format = (ext == "m3u8") and "hls" or ext, server = "Local", quality = "Local", subtitles = subs}}
			}
			Cache.addManga(Manga, {ep})
			Database.addManga(Manga)
			ChapterSaver.save()
			Downloading[path] = nil
			return
		end
		if doesDirExist(path) then
			local entries = listDirectory(path) or {}
			local videoEpisodes = {}
			local looseCover = nil
			if Import and Import.isVideoFile then
				local directVideos = Import.buildEpisodeList(path, entries, Manga.Name, Manga)
				for i = 1, #directVideos do
					videoEpisodes[#videoEpisodes + 1] = directVideos[i]
				end
				if #videoEpisodes == 0 then
					local subFolders = {}
					for _, f in ipairs(entries) do
						if f.directory then
							subFolders[#subFolders + 1] = f
						end
					end
					table.sort(subFolders, function(a, b) return naturalLess(a.name, b.name) end)
					for _, sf in ipairs(subFolders) do
						local subPath = path .. "/" .. sf.name
						local subEps = Import.buildEpisodeList(subPath, listDirectory(subPath) or {}, Manga.Name, Manga)
						for _, ep in ipairs(subEps) do
							ep.Name = sf.name .. " - " .. ep.Name
							ep.EpisodeNumber = #videoEpisodes + 1
							videoEpisodes[#videoEpisodes + 1] = ep
						end
					end
				end
				for _, f in ipairs(entries) do
					if not f.directory and isImageName(f.name) then
						if not looseCover or string.find(string.lower(f.name), "^cover") then
							looseCover = path .. "/" .. f.name
						end
					end
				end
			end
			if #videoEpisodes > 0 then
				Cache.addManga(Manga, videoEpisodes)
				if looseCover then
					copyFile(looseCover, "ux0:data/anikio/cache/" .. Cache.getKey(Manga) .. "/cover.image")
				end
				Database.addManga(Manga)
				ChapterSaver.save()
				Downloading[path] = nil
				return
			end
			Notifications.push(Manga.Name .. "\nNo supported video files found", 2000, "warn")
			this.Fail = true
			Downloading[path] = nil
			return
		end
		Notifications.push(path .. "\nUnsupported file format", 2000, "warn")
		this.Fail = true
		Downloading[path] = nil
	end
	are_saved_chapters_updated = false
	orderList[#orderList + 1] = this
end

function ChapterSaver.is_download_running()
	return currentTask ~= nil or #orderList > 0
end

---Summary of active download progress for the nav rail micro-bar
function ChapterSaver.getOverallProgress()
	local list = ChapterSaver.getDownloadingList()
	if #list == 0 then
		return nil
	end
	local active = currentTask or list[1]
	return {
		count = #list,
		progress = active and active.progress or 0,
		speedBps = active and active.speedBps or 0,
		stage = active and active.stage or "queued"
	}
end

local function stop(key, silent)
	if Downloading[key] then
		if Downloading[key] == currentTask then
			Downloading[key].Destroy = true
			Downloading[key].Notify = silent == nil
			Network.stopCurrentDownload()
			local FolderPath = Downloading[key].Drive .. ":data/anikio/chapters/"
			removeDirectory(FolderPath .. key)
		else
			local newOrder = {}
			for _, v in ipairs(orderList) do
				if v == Downloading[key] then
					if is_notify_needed and silent == nil and not Settings.SilentDownloads then
						Notifications.push(string.format(Language[Settings.Language].NOTIFICATIONS.CANCEL_DOWNLOAD, v.MangaName, v.ChapterName))
					end
					DownloadHistory.add(v, "canceled")
				else
					newOrder[#newOrder + 1] = v
				end
			end
			orderList = newOrder
		end
		are_saved_chapters_updated = false
		Downloading[key] = nil
	end
end

function ChapterSaver.stopList(chapters, silent)
	local newOrder = {}
	local orderCount = #orderList
	for _, v in ipairs(chapters) do
		local key = getKey(v)
		local d = Downloading[key]
		if d then
			if d == currentTask then
				d.Destroy = true
				d.Notify = silent == nil
				Network.stopCurrentDownload()
				local FolderPath = Downloading[key].Drive .. ":data/anikio/chapters/"
				removeDirectory(FolderPath .. key)
			else
				for i, od in pairs(orderList) do
					if od == d then
						orderList[i] = nil
						break
					end
				end
			end
			Downloading[key] = nil
		end
	end
	for i = 1, orderCount do
		if orderList[i] ~= nil then
			newOrder[#newOrder + 1] = orderList[i]
		end
	end
	orderList = newOrder
	are_saved_chapters_updated = false
end

function ChapterSaver.stop(chapter, silent)
	if chapter then
		stop(getKey(chapter), silent)
	end
end

function ChapterSaver.stopByListItem(item)
	if item then
		stop(item.Key)
	end
end

function ChapterSaver.delete(chapter, silent)
	local k = getKey(chapter)
	if allKeys[k] then
		local FolderPath = (allKeys[k] == true and "ux0" or allKeys[k]) .. ":data/anikio/chapters/"
		removeDirectory(FolderPath .. k)
		allKeys[k] = nil
		ChapterSaver.save()
		invalidateDiskCache()
		if not silent and not Settings.SilentDownloads then
			Notifications.push(string.format(Language[Settings.Language].NOTIFICATIONS.CHAPTER_REMOVE, chapter.Name or k))
		end
	end
end

local cached = {}

function ChapterSaver.getDownloadingList()
	if are_saved_chapters_updated then
		return cached
	end
	local list = {}
	orderList[0] = currentTask
	for i = currentTask and 0 or 1, #orderList do
		list[#list + 1] = orderList[i]
	end
	are_saved_chapters_updated = true
	cached = list
	return cached
end

function ChapterSaver.clearDownloadingList()
	if currentTask then
		stop(currentTask.Key, true)
	end
	for i = 1, #orderList do
		local key = orderList[i].Key
		if Downloading[key] then
			local FolderPath = Downloading[key].Drive .. ":data/anikio/chapters/"
			Downloading[key] = nil
			removeDirectory(FolderPath .. key)
		end
	end
	orderList = {}
	are_saved_chapters_updated = false
end

function ChapterSaver.check(chapter)
	if not chapter or not chapter.Manga then
		return false
	end
	local key = allKeys[getKey(chapter)]
	return key == true or (key == "uma0" and doesDirExist("uma0:data/anikio")) or key == "ux0"
end

function ChapterSaver.hasDownloadsForManga(manga)
	local prefix = AsciiKey((manga.ParserID .. manga.Link):gsub("%p", "")) .. "_"
	local n = #prefix
	for key in pairs(allKeys) do
		if string.rawsub(key, 1, n) == prefix then
			return true
		end
	end
	return false
end

function ChapterSaver.countForManga(manga)
	local prefix = AsciiKey((manga.ParserID .. manga.Link):gsub("%p", "")) .. "_"
	local n, c = #prefix, 0
	for key in pairs(allKeys) do
		if string.rawsub(key, 1, n) == prefix then
			c = c + 1
		end
	end
	return c
end

---Returns cached metadata (`quality`, `sizeBytes`, `format`, `drive`) for a downloaded episode.
function ChapterSaver.getEpisodeMeta(chapter)
	if not chapter or not chapter.Manga then
		return nil
	end
	local k = getKey(chapter)
	local drvVal = allKeys[k]
	if not drvVal then
		return nil
	end
	if epMetaCache[k] then
		return epMetaCache[k]
	end
	local drv = drvVal == true and "ux0" or drvVal
	local dir = drv .. ":data/anikio/chapters/" .. k
	local meta = FS and FS.loadTable and FS.loadTable(dir .. "/episode.dat") or nil
	local sizeBytes = type(meta) == "table" and tonumber(meta.sizeBytes) or 0
	if sizeBytes <= 0 and doesDirExist(dir) then
		sizeBytes = folderBytes(dir)
	end
	local info = {
		drive = drv,
		quality = type(meta) == "table" and meta.quality or "Offline",
		format = type(meta) == "table" and meta.format or "mp4",
		sizeBytes = sizeBytes
	}
	epMetaCache[k] = info
	return info
end

---Returns cached total downloaded bytes on disk for an anime series.
function ChapterSaver.getMangaDiskSize(manga)
	if not manga then
		return 0
	end
	local prefix = AsciiKey((manga.ParserID .. manga.Link):gsub("%p", "")) .. "_"
	if diskSizeCache[prefix] ~= nil then
		return diskSizeCache[prefix]
	end
	local n, total = #prefix, 0
	for key, drvVal in pairs(allKeys) do
		if string.rawsub(key, 1, n) == prefix then
			local drv = drvVal == true and "ux0" or drvVal
			local dir = drv .. ":data/anikio/chapters/" .. key
			local meta = FS and FS.loadTable and FS.loadTable(dir .. "/episode.dat") or nil
			local sz = type(meta) == "table" and tonumber(meta.sizeBytes) or 0
			if sz <= 0 and doesDirExist(dir) then
				sz = folderBytes(dir)
			end
			total = total + sz
		end
	end
	diskSizeCache[prefix] = total
	return total
end

---Returns storage drive ("ux0" or "uma0") where an anime's downloaded episodes live.
function ChapterSaver.getMangaDrive(manga)
	if not manga then
		return "ux0"
	end
	local prefix = AsciiKey((manga.ParserID .. manga.Link):gsub("%p", "")) .. "_"
	local n = #prefix
	for key, drvVal in pairs(allKeys) do
		if string.rawsub(key, 1, n) == prefix then
			return drvVal == true and "ux0" or drvVal
		end
	end
	return "ux0"
end

function ChapterSaver.is_downloading(chapter)
	if not chapter or not chapter.Manga then
		return nil
	end
	return Downloading[getKey(chapter)]
end

function ChapterSaver.save()
	if doesFileExist(CHAPTERSAV_PATH) then
		deleteFile(CHAPTERSAV_PATH)
	end
	local fh = openFile(CHAPTERSAV_PATH, FCREATE)
	local saveData = "Keys = " .. table.serialize(allKeys, true)
	writeFile(fh, saveData, #saveData)
	closeFile(fh)
end

function ChapterSaver.load()
	allKeys = {}
	if doesFileExist(CHAPTERSAV_PATH) then
		local fh = openFile(CHAPTERSAV_PATH, FREAD)
		local loadKeysFunction = load("local " .. readFile(fh, sizeFile(fh)) .. " return Keys")
		if loadKeysFunction then
			local keys = loadKeysFunction() or {}
			local cnt = 0
			for _ in pairs(keys) do
				cnt = cnt + 1
			end
			local cntr = 1
			for k, drv in pairs(keys) do
				coroutine.yield("Checking saved episodes", cntr / math.max(1, cnt))
				allKeys[k] = drv
				cntr = cntr + 1
			end
			local dirList = listDirectory("ux0:data/anikio/chapters") or {}
			for _, v in ipairs(dirList) do
				if not allKeys[v.name] and v.directory then
					removeDirectory("ux0:data/anikio/chapters/" .. v.name)
				end
			end
			if doesDirExist("uma0:data/anikio") then
				dirList = listDirectory("uma0:data/anikio/chapters") or {}
				for _, v in ipairs(dirList) do
					if not allKeys[v.name] and v.directory then
						removeDirectory("uma0:data/anikio/chapters/" .. v.name)
					end
				end
			end
		end
		closeFile(fh)
		ChapterSaver.save()
	end
	invalidateDiskCache()
end

function ChapterSaver.clear()
	is_notify_needed = false
	local list = ChapterSaver.getDownloadingList()
	for i = 1, #list do
		ChapterSaver.stopByListItem(list[i])
	end
	is_notify_needed = true
	removeDirectory("ux0:data/anikio/chapters")
	createDirectory("ux0:data/anikio/chapters")
	if doesDirExist("uma0:data/anikio") then
		removeDirectory("uma0:data/anikio/chapters")
		createDirectory("uma0:data/anikio/chapters")
	end
	allKeys = {}
	ChapterSaver.save()
	invalidateDiskCache()
	Notifications.push(Language[Settings.Language].NOTIFICATIONS.CHAPTERS_CLEARED, nil, "success")
end
