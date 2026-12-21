---Download history: finished, failed and canceled episode downloads (Downloads tab > History).
---Only a log: clearing it never touches downloaded episodes.
DownloadHistory = {}

local PATH = "ux0:data/anikio/download_history.dat"
local MAX = 300

local entries = nil -- newest first: {t, manga, chapter, chapterLink, parser, link, status, sizeBytes, quality, err}

local function load()
	if not entries then
		local t = FS.loadTable(PATH)
		entries = type(t) == "table" and t or {}
	end
	return entries
end

local function save()
	FS.saveTable(PATH, entries or {})
end

local version = 0

---@param task table ChapterSaver task
---@param status string "ok" | "failed" | "canceled"
function DownloadHistory.add(task, status)
	if not task or task.Type ~= "Download" then
		return
	end
	local list = load()
	local manga = task.Manga or {}
	table.insert(list, 1, {
		t = Clock.now(),
		manga = task.MangaName or manga.Name or "?",
		chapter = task.ChapterName or "?",
		chapterLink = task.ChapterLink,
		parser = manga.ParserID,
		link = manga.Link,
		status = status,
		sizeBytes = task.sizeBytes or 0,
		quality = task.quality,
		err = status == "failed" and task.ErrorMsg or nil
	})
	while #list > MAX do
		table.remove(list)
	end
	version = version + 1
	save()
end

function DownloadHistory.list()
	return load()
end

function DownloadHistory.count()
	return #load()
end

function DownloadHistory.remove(i)
	local list = load()
	if list[i] then
		table.remove(list, i)
		version = version + 1
		save()
	end
end

function DownloadHistory.clear()
	entries = {}
	version = version + 1
	save()
end

function DownloadHistory.version()
	return version
end

---The anime of an entry, when it is still known to the app (library or cache)
function DownloadHistory.findManga(entry)
	if not entry or not entry.parser or not entry.link then
		return nil
	end
	for _, m in pairs(Cache.getManga()) do
		if m.ParserID == entry.parser and m.Link == entry.link then
			return m
		end
	end
	return nil
end

---Resolves the episode object for a history entry so failed/canceled downloads can be retried
function DownloadHistory.findChapter(entry)
	local manga = DownloadHistory.findManga(entry)
	if not manga then
		return nil
	end
	local chapters = Cache.loadChapters(manga, true) or {}
	for i = 1, #chapters do
		if (entry.chapterLink and chapters[i].Link == entry.chapterLink) or chapters[i].Name == entry.chapter then
			return chapters[i], manga
		end
	end
	if entry.chapterLink then
		return {Name = entry.chapter or "Episode", Link = entry.chapterLink, Manga = manga}, manga
	end
	return nil
end
