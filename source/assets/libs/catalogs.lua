---Main content screens: Library, Browse (sources + source catalog), Downloads,
---Import and Settings. Updates/History/Extensions/Global search live in screens.lua.
Catalogs = {}
Panels = {}

local slider = CreateSlider()
local TOUCH_MODES = TOUCH_MODES

local doesFileExist = System.doesFileExist
local doesDirExist = System.doesDirExist
local listDirectory = System.listDirectory
local getFreeSpace = System.getFreeSpace
local abs, ceil, floor, max, min = math.abs, math.ceil, math.floor, math.max, math.min
local copyFile = CopyFile

-- layout ---------------------------------------------------------------------
local X0 = Config.RAIL_WIDTH + 12
local X1 = 944
local COLS = 5
local GAP = 10
local PITCH_X = MANGA_WIDTH + GAP
local PITCH_Y = MANGA_HEIGHT + GAP + 6
local GRID_X = X0 + floor(((X1 - X0) - (COLS * MANGA_WIDTH + (COLS - 1) * GAP)) / 2)
local ROW_H = 72
local DL_QUEUE_ROW_H = 88
local LIST_TOP = 64

local function gridTop()
	return Catalogs.hasCategoryBar() and 98 or 64
end

local currentParser = nil
local touchTimer = Timer.new()

local status = "LIBRARY"
---Top of list screens: Downloads has its view chips under the title
local function listTop()
	return status == "DOWNLOAD" and 98 or LIST_TOP
end

local downloadedImages = {}
local page = 1
local currentMangaList = {}
local parsersList = {}
local currentCategory = 0
local listVersion = -1

local chaptersFolderSize
local cacheFolderSize
local manga_load_status = 0
local freeSpaceCache = {text = nil, color = nil, t = -99999, drive = nil}

local smilesList = {"ಥ_ಥ", "ಠ_ಠ", "ヽ(`Д´)ﾉ", "°Д°", "(ó﹏ò｡)", "(╥﹏╥)", "(⊙_⊙)", "ʘ‿ʘ", "(￣ω￣)", "(´• ω •`) ♡", "(⌒_⌒;)", "(✧∀✧)/"}
local smile = nil

local function L()
	local ls = Language[Settings.Language]
	return ls.ANIKIO or ls.OTAKIO
end

-- height of the credits card under the About rows
local CREDITS_H = 420

local function isGrid()
	return status == "MANGA" or status == "LIBRARY"
end

local currentDownloadView -- forward declaration for rowHeight()
local function rowHeight()
	if status == "DOWNLOAD" and currentDownloadView and currentDownloadView() == "queue" then
		return DL_QUEUE_ROW_H
	end
	return ROW_H
end

local mangaSelector =
	Selector:new(
	-COLS,
	COLS,
	-1,
	1,
	function()
		return max(1, floor((slider.Y) / PITCH_Y) * COLS + 1)
	end
)

local function listCap()
	return max(1, floor(slider.Y / rowHeight()) + 1)
end

local parserSelector = Selector:new(-1, 1, -3, 3, listCap)
local downloadSelector = Selector:new(-1, 1, -3, 3, listCap)
local settingSelector = Selector:new(-1, 1, -3, 3, listCap)
local importSelector = Selector:new(-1, 1, -3, 3, listCap)

-------------------------------------------------------------------------------
-- cover loading (LRU-ish: covers near the viewport stay loaded)
-------------------------------------------------------------------------------

local function freeMangaImage(manga)
	if manga and manga.ImageDownload then
		Threads.remove(manga)
		if manga.Image and manga.Image.free then
			manga.Image:free()
		end
		manga.Image = nil
		manga.ImageDownload = nil
	end
end
Catalogs.freeMangaImage = freeMangaImage

local function setNewImage(manga)
	if manga.Image ~= nil and type(manga.Image) == "table" and manga.Image.Type == "image" then
		manga.Image:free()
	end
	manga.Image = manga.newImage
	manga.newImage = nil
	manga.ImageFade = 0
end

local function loadImageTask(manga, path)
	Threads.addTask(manga, {
		Type = "Image",
		Path = path,
		Table = manga,
		MaxHeight = MANGA_HEIGHT * 2,
		Index = "newImage",
		OnFinalComplete = function()
			setNewImage(manga)
		end
	})
end

local function loadMangaImage(manga)
	local path = manga.Path or ("cache/" .. Cache.getKey(manga) .. "/cover.image")
	local seen = Cache.TEMP_COVERS .. Cache.getKey(manga) .. ".image"
	if path and doesFileExist("ux0:data/anikio/" .. path) and (System.getPictureResolution("ux0:data/anikio/" .. path) or -1) > 0 then
		loadImageTask(manga, path)
	elseif not Database.check(manga) and doesFileExist(seen) and (System.getPictureResolution(seen) or -1) > 0 then
		-- downloaded earlier in this session (scrolled away and back): decode it from disk
		loadImageTask(manga, seen)
	else
		if Database.check(manga) and not Cache.isCached(manga) then
			Cache.addManga(manga)
		end
		Threads.addTask(manga, {
			Type = "ImageDownload",
			Link = manga.ImageLink,
			Table = manga,
			Index = "newImage",
			OnFinalComplete = function()
				setNewImage(manga)
			end,
			MaxHeight = MANGA_HEIGHT * 2,
			Path = Cache.isCached(manga) and path or (Cache.TEMP_COVERS .. Cache.getKey(manga) .. ".image")
		})
	end
end
Catalogs.loadMangaImage = loadMangaImage

local KEEP_LOADED = COLS * 6 -- covers kept in VRAM around the viewport

---Frees covers outside items [first - margin, last + margin], except the one open in Details
local function freeCoversOutside(first, last, margin)
	local newTable = {}
	for _, i in ipairs(downloadedImages) do
		local manga = currentMangaList[i]
		if (i < first - margin or i > last + margin) and manga and (Details.getFade() == 0 or manga ~= Details.getManga()) then
			freeMangaImage(manga)
		else
			newTable[#newTable + 1] = i
		end
	end
	downloadedImages = newTable
end

local function visibleRange()
	local first = max(1, floor((slider.Y) / PITCH_Y) * COLS + 1)
	local last = min(#currentMangaList, first + COLS * 3 - 1)
	return first, last
end

-- texture budget short of memory: covers that are not on screen go first
Textures.register("covers", 1, function()
	local first, last = visibleRange()
	freeCoversOutside(first, last, 0)
end)

local coverClock = Timer.new()

local function UpdateMangas()
	local first, last = visibleRange()
	if abs(slider.V) < 6 and Timer.getTime(touchTimer) > 120 then
		-- preload one extra row below
		-- starting a cover checks files on the memory card (exists, picture size, cache entry): a new page of 15-20
		-- covers started in one frame was a 100-400 ms hitch, so each frame starts them for ~8 ms at most, the
		-- visible ones first, then the rest on the next frames
		local preloadLast = min(#currentMangaList, last + COLS)
		local t0 = Timer.getTime(coverClock)
		for i = first, preloadLast do
			local manga = currentMangaList[i]
			if manga and not manga.ImageDownload then
				loadMangaImage(manga)
				manga.ImageDownload = true
				downloadedImages[#downloadedImages + 1] = i
				if Timer.getTime(coverClock) - t0 >= 8 then
					break
				end
			end
		end
	end
	-- free covers far away from the viewport only when we hold too many
	if #downloadedImages > KEEP_LOADED then
		freeCoversOutside(first, last, COLS * 2)
	end
	-- cancel pending downloads that scrolled away (fast flings)
	if abs(slider.V) > 20 then
		for _, i in ipairs(downloadedImages) do
			local manga = currentMangaList[i]
			if manga and (i < first - COLS or i > last + COLS) and Threads.check(manga) and not manga.Image then
				Threads.remove(manga)
				manga.ImageDownload = nil
			end
		end
	end
end

-------------------------------------------------------------------------------
-- selection actions
-------------------------------------------------------------------------------

local function selectManga(index)
	local manga = currentMangaList[index]
	if manga then
		Details.setManga(manga)
	end
end

local function selectParser(index)
	local newParser = parsersList[index]
	if newParser then
		currentParser = newParser
		Diag.trail("source", tostring(newParser.ID))
		Catalogs.setStatus("MANGA")
		CatalogModes.load(newParser)
	end
end

---Opens a source catalog directly (used by global search "see more")
function Catalogs.openParser(parser)
	if parser then
		currentParser = parser
		Diag.trail("source", tostring(parser.ID))
		Catalogs.setStatus("MANGA")
		CatalogModes.load(parser)
	end
end

local function selectSetting(index)
	local item = Settings.list()[index]
	if item and Settings.isTab(item) then
		settingSelector:resetSelected()
		slider.Y = 0
		Settings.setTab(item)
	elseif item and SettingsFunctions[item] then
		local LS = Language[Settings.Language]
		if item == "ClearChapters" then
			Dialog.confirm(LS.SETTINGS.ClearChapters, L().CLEAR_CHAPTERS_Q or "Delete all downloaded episodes?", function()
				SettingsFunctions[item]()
				chaptersFolderSize = nil
			end)
		elseif item == "ClearLibrary" then
			Dialog.confirm(LS.SETTINGS.ClearLibrary, L().CLEAR_LIBRARY_Q or "Remove every anime from your library?", function()
				SettingsFunctions[item]()
			end)
		elseif item == "ClearAllCache" then
			Dialog.confirm(LS.SETTINGS.ClearAllCache, L().CLEAR_CACHE_Q or "Delete cached covers, lists, and watch history?", function()
				cacheFolderSize = nil
				SettingsFunctions[item]()
			end)
		elseif item == "ClearCache" then
			Dialog.confirm(LS.SETTINGS.ClearCache, L().CLEAR_CACHE_Q or "Delete cached data outside your library?", function()
				cacheFolderSize = nil
				SettingsFunctions[item]()
			end)
		else
			SettingsFunctions[item]()
			Settings.save()
		end
	end
end

local function selectImport(index)
	local list = Import.listDir()
	if index > 0 and index <= #list then
		Import.go(list[index])
	end
end

mangaSelector:xaction(selectManga)
parserSelector:xaction(selectParser)
-- Downloads tab: active queue first, then every manga with downloaded chapters
local downloadedCache, downloadedStamp = nil, nil

local function downloadedManga()
	local stamp = #ChapterSaver.getDownloadingList()
	if downloadedCache and downloadedStamp == stamp then
		return downloadedCache
	end
	local list = {}
	for _, manga in pairs(Cache.getManga()) do
		local n = ChapterSaver.countForManga(manga)
		if n > 0 then
			list[#list + 1] = {kind = "manga", manga = manga, count = n}
		end
	end
	table.sort(list, function(a, b)
		return (a.manga.Name or ""):lower() < (b.manga.Name or ""):lower()
	end)
	downloadedCache, downloadedStamp = list, stamp
	return list
end

-- Downloads tab views: what is downloading now, what is on the memory card, and the history of finished downloads
local DL_VIEWS = {"queue", "done", "history"}
local downloadView = nil -- nil: Queue while something downloads, Downloaded otherwise

currentDownloadView = function()
	return downloadView or (#ChapterSaver.getDownloadingList() > 0 and "queue" or "done")
end

local historyRows, historyVersion = nil, -1
local function downloadRows()
	local view = currentDownloadView()
	if view == "queue" then
		local rows = {}
		for _, task in ipairs(ChapterSaver.getDownloadingList()) do
			rows[#rows + 1] = {kind = "task", task = task}
		end
		return rows
	elseif view == "done" then
		return downloadedManga()
	end
	if not historyRows or historyVersion ~= DownloadHistory.version() then
		historyRows = {}
		for i, e in ipairs(DownloadHistory.list()) do
			historyRows[i] = {kind = "hist", entry = e, index = i}
		end
		historyVersion = DownloadHistory.version()
	end
	return historyRows
end

---Chips of the views, right-aligned in the header: {view, label, x0, x1}
local function downloadChips()
	local chips = {}
	local labels = {queue = L().DL_VIEW_QUEUE, done = L().DL_VIEW_DONE, history = L().DL_VIEW_HISTORY}
	local n = #ChapterSaver.getDownloadingList()
	local x = X0
	for i, v in ipairs(DL_VIEWS) do
		local label = labels[v]
		if v == "queue" and n > 0 then
			label = label .. " (" .. n .. ")"
		end
		local w = Font.getTextWidth(FONT16, label) + 24
		chips[i] = {view = v, label = label, x0 = x, x1 = x + w}
		x = x + w + 8
	end
	return chips
end

local function setDownloadView(v)
	if v ~= currentDownloadView() then
		downloadView = v
		downloadSelector:resetSelected()
		slider.Y, slider.V = 0, 0
	end
end

-- covers of the downloaded manga shown in the Downloads tab (freed when leaving it)
local downloadThumbs = {}

local function freeDownloadThumbs()
	for _, m in ipairs(downloadThumbs) do
		freeMangaImage(m)
	end
	downloadThumbs = {}
end

local function deleteDownloads(row)
	Dialog.confirm(Language[Settings.Language].EXTRA.RemoveAll or "Remove", row.manga.Name, function()
		for _, chapter in ipairs(Cache.loadChapters(row.manga, true) or {}) do
			ChapterSaver.delete(chapter, true)
		end
		downloadedCache = nil
	end)
end

---Start on a downloaded anime: its downloaded episodes with quality & disk size, each deletable
local function downloadedChaptersMenu(manga, selected)
	local items = {}
	for _, chapter in ipairs(Cache.loadChapters(manga, true) or {}) do
		if ChapterSaver.check(chapter) then
			local meta = ChapterSaver.getEpisodeMeta and ChapterSaver.getEpisodeMeta(chapter) or nil
			local sub = L().DL_TAP_DELETE
			if meta and (meta.sizeBytes or 0) > 0 then
				sub = (meta.quality or "Offline") .. "  ·  " .. BytesToStr(meta.sizeBytes) .. "  ·  " .. L().DL_TAP_DELETE
			end
			items[#items + 1] = {label = chapter.Name or "?", sub = sub, chapter = chapter}
		end
	end
	if #items == 0 then
		return
	end
	Dialog.menu(manga.Name or L().DL_CHAPTERS, items, function(item, index)
		Dialog.confirm(L().DL_DELETE_CHAPTER, item.label, function()
			ChapterSaver.delete(item.chapter, true)
			downloadedCache = nil
			downloadedChaptersMenu(manga, math.max(1, index - 1))
		end)
	end, selected)
end

local function retryDownloadEntry(entry)
	if not Threads.isOnline() then
		Notifications.pushUnique(Language[Settings.Language].SETTINGS.NoConnection, nil, "warn")
		return
	end
	local chapter, manga = DownloadHistory.findChapter and DownloadHistory.findChapter(entry) or nil
	if not chapter or not manga then
		Notifications.push(L().MANGA_NOT_FOUND, nil, "warn")
		return
	end
	if ChapterSaver.check(chapter) then
		Notifications.push(L().ALREADY_DOWNLOADED)
	elseif not ChapterSaver.is_downloading(chapter) then
		ChapterSaver.downloadChapter(chapter)
		setDownloadView("queue")
	end
end

---Start on a Downloads row: what can be done with it
local function downloadRowMenu(row)
	local P = Language[Settings.Language].PANEL
	if row.kind == "manga" then
		Dialog.menu(row.manga.Name or "", {
			{label = L().DETAILS, value = "details"},
			{label = L().DL_CHAPTERS, value = "chapters"},
			{label = P.DELETE, value = "delete", danger = true}
		}, function(item)
			if item.value == "details" then
				Details.setManga(row.manga)
			elseif item.value == "chapters" then
				downloadedChaptersMenu(row.manga)
			else
				deleteDownloads(row)
			end
		end)
	elseif row.kind == "hist" then
		local manga = DownloadHistory.findManga(row.entry)
		local items = {}
		if row.entry.status ~= "ok" and manga then
			items[#items + 1] = {label = L().DL_RETRY or "Retry download", value = "retry"}
		end
		if manga then
			items[#items + 1] = {label = L().DETAILS, value = "details"}
		end
		items[#items + 1] = {label = L().DL_REMOVE_ENTRY, value = "remove", danger = true}
		Dialog.menu(row.entry.manga or "", items, function(item)
			if item.value == "retry" then
				retryDownloadEntry(row.entry)
			elseif item.value == "details" then
				Details.setManga(manga)
			else
				DownloadHistory.remove(row.index)
			end
		end)
	end
end

local function clearHistory()
	if DownloadHistory.count() == 0 then
		return
	end
	Dialog.confirm(L().DL_CLEAR_HISTORY, L().DL_CLEAR_HISTORY_Q, function()
		DownloadHistory.clear()
		downloadSelector:resetSelected()
		Notifications.push(L().DL_HISTORY_CLEARED)
	end)
end

local function selectDownloadRow(row)
	if not row then
		return
	end
	if row.kind == "task" then
		local t = row.task
		Dialog.confirm(L().DL_CANCEL_Q or "Cancel download?", (t.MangaName or "") .. " — " .. (t.ChapterName or ""), function()
			ChapterSaver.stopByListItem(t)
		end)
	elseif row.kind == "manga" then
		Details.setManga(row.manga)
	elseif row.kind == "hist" then
		if row.entry.status ~= "ok" and DownloadHistory.findManga(row.entry) then
			downloadRowMenu(row)
		else
			local manga = DownloadHistory.findManga(row.entry)
			if manga then
				Details.setManga(manga)
			end
		end
	end
end

downloadSelector:xaction(function(item)
	selectDownloadRow(downloadRows()[item])
end)
settingSelector:xaction(selectSetting)
importSelector:xaction(selectImport)

-------------------------------------------------------------------------------
-- library helpers
-------------------------------------------------------------------------------

function Catalogs.hasCategoryBar()
	return status == "LIBRARY" and #Database.getCategories() > 0
end

local function categoryTabs()
	local tabs = {{id = 0, name = L().ALL}}
	for _, c in ipairs(Database.getCategories()) do
		tabs[#tabs + 1] = {id = c.id, name = c.name}
	end
	return tabs
end

local function cycleCategory(delta)
	local tabs = categoryTabs()
	local idx = 1
	for i, t in ipairs(tabs) do
		if t.id == currentCategory then
			idx = i
		end
	end
	idx = ((idx - 1 + delta) % #tabs) + 1
	currentCategory = tabs[idx].id
	Catalogs.shrink()
	downloadedImages = {}
	mangaSelector:resetSelected()
	slider.Y = 0
	listVersion = -1
end

---Library options dialog (sort / filter / categories)
function Catalogs.libraryOptions()
	Dialog.menu(L().LIBRARY_OPTIONS, {
		{label = L().SORT_BY, sub = L().SORT_NAMES[Settings.LibrarySorting] or Settings.LibrarySorting, value = "sort"},
		{label = L().FILTER, sub = L().FILTER_NAMES[Settings.LibraryFilter or "All"] or Settings.LibraryFilter, value = "filter"},
		{label = L().EDIT_CATEGORIES, sub = string.format(#Database.getCategories() == 1 and L().N_CATEGORY or L().N_CATEGORIES, #Database.getCategories()), value = "categories"},
		{label = L().REFRESH_LIBRARY, value = "refresh"}
	}, function(item)
		if item.value == "sort" then
			local items, sel = {}, 1
			for i, m in ipairs(Database.SORT_MODES) do
				items[i] = {label = L().SORT_NAMES[m] or m, value = m}
				if m == Settings.LibrarySorting then
					sel = i
				end
			end
			Dialog.choice(L().SORT_BY, items, sel, function(choice)
				Settings.LibrarySorting = choice.value
				Settings.save()
				listVersion = -1
			end)
		elseif item.value == "filter" then
			local items, sel = {}, 1
			for i, m in ipairs(Database.FILTERS) do
				items[i] = {label = L().FILTER_NAMES[m] or m, value = m}
				if m == (Settings.LibraryFilter or "All") then
					sel = i
				end
			end
			Dialog.choice(L().FILTER, items, sel, function(choice)
				Settings.LibraryFilter = choice.value
				Settings.save()
				listVersion = -1
			end)
		elseif item.value == "categories" then
			CategoryEditor.open()
		elseif item.value == "refresh" then
			ParserManager.updateCounters()
		end
	end)
end

local function categoryChipLayout()
	local tabs = categoryTabs()
	local items, total, sel = {}, 0, 1
	for i, t in ipairs(tabs) do
		local w = Font.getTextWidth(FONT16, t.name) + 24
		items[i] = {tab = t, w = w}
		total = total + w + 8
		if t.id == currentCategory then
			sel = i
		end
	end
	local first = 1
	if total - 8 > X1 - X0 then
		local span = 0
		for i = sel, 1, -1 do
			span = span + items[i].w + (i < sel and 8 or 0)
			if span > X1 - X0 then
				break
			end
			first = i
		end
	end
	local out, x = {}, X0
	for i = first, #items do
		if x + items[i].w > X1 then
			break
		end
		out[#out + 1] = {tab = items[i].tab, x = x, w = items[i].w}
		x = x + items[i].w + 8
	end
	return out
end

---Resume watching the most recent episode of `manga` straight from the grid
local function continueReading(manga)
	if not manga then
		return
	end
	local chapters = Cache.loadChapters(manga, true)
	if #chapters == 0 then
		Details.setManga(manga)
		return
	end
	Cache.loadBookmarks(manga)
	local latest = Cache.getLatestBookmark(manga)
	local idx = 1
	for i = 1, #chapters do
		if chapters[i].Link:gsub("%p", "") == latest then
			local epProg = Cache.getEpisodeProgress and Cache.getEpisodeProgress(chapters[i]) or nil
			local done = Cache.getBookmark(chapters[i]) == true or (epProg and epProg.watched)
			idx = done and min(i + 1, #chapters) or i
			break
		end
	end
	if VideoPlayer and VideoPlayer.playEpisode then
		VideoPlayer.playEpisode(chapters, idx, manga)
	end
end

-------------------------------------------------------------------------------
-- input
-------------------------------------------------------------------------------

local function pressed(pad, oldpad, btn)
	return Controls.check(pad, btn) and not Controls.check(oldpad, btn)
end

function Catalogs.input(oldpad, pad, oldtouch, touch)
	if status == "MANGA" then
		if pressed(pad, oldpad, SCE_CTRL_CIRCLE) then
			status = "CATALOGS"
			Catalogs.terminate()
		elseif pressed(pad, oldpad, SCE_CTRL_SQUARE) then
			CatalogModes.show()
		elseif pressed(pad, oldpad, SCE_CTRL_TRIANGLE) then
			CatalogModes.searchPrompt()
		elseif pressed(pad, oldpad, SCE_CTRL_START) then
			local manga = currentMangaList[mangaSelector:getSelected()]
			if manga then
				if Database.check(manga) then
					Database.removeManga(manga)
					Notifications.push(Language[Settings.Language].NOTIFICATIONS.REMOVED_FROM_LIBRARY)
				else
					Database.addManga(manga)
					Cache.addManga(manga)
					Notifications.push(Language[Settings.Language].NOTIFICATIONS.ADDED_TO_LIBRARY)
				end
			end
		end
	elseif status == "CATALOGS" then
		if pressed(pad, oldpad, SCE_CTRL_TRIANGLE) then
			GlobalSearch.prompt()
		elseif pressed(pad, oldpad, SCE_CTRL_SQUARE) then
			local item = parsersList[parserSelector:getSelected()]
			if item then
				Settings.toggleFavouriteParser(item)
			end
		elseif pressed(pad, oldpad, SCE_CTRL_START) then
			SettingsFunctions.PreferredCatalogLanguage()
		end
	elseif status == "SETTINGS" then
		if pressed(pad, oldpad, SCE_CTRL_CIRCLE) then
			-- back in the parent list, the cursor stays on the section just left (scrolled into view)
			local left = Settings.getTab()
			Settings.back()
			settingSelector:resetSelected()
			slider.Y = 0
			for i, item in ipairs(Settings.list()) do
				if item == left then
					settingSelector:setSelected(i)
					slider.Y = max(0, (i - 3) * ROW_H)
					break
				end
			end
		end
	elseif status == "IMPORT" then
		if pressed(pad, oldpad, SCE_CTRL_CIRCLE) then
			Import.back()
			importSelector:resetSelected()
		end
		if pressed(pad, oldpad, SCE_CTRL_SQUARE) then
			local item = Import.listDir()[importSelector:getSelected()]
			if item and item.active and item.name ~= "..." then
				ChapterSaver.importManga(Import.getPath(item))
				importSelector:resetSelected()
			end
		end
	elseif status == "LIBRARY" then
		if pressed(pad, oldpad, SCE_CTRL_TRIANGLE) then
			ParserManager.updateCounters()
		elseif pressed(pad, oldpad, SCE_CTRL_SQUARE) then
			cycleCategory(1)
		elseif pressed(pad, oldpad, SCE_CTRL_START) then
			Catalogs.libraryOptions()
		elseif pressed(pad, oldpad, SCE_CTRL_SELECT) then
			continueReading(currentMangaList[mangaSelector:getSelected()])
		end
	elseif status == "DOWNLOAD" then
		local view = currentDownloadView()
		local row = downloadRows()[downloadSelector:getSelected()]
		if pressed(pad, oldpad, SCE_CTRL_SQUARE) then
			local i = 1
			for j, v in ipairs(DL_VIEWS) do
				if v == view then
					i = j
				end
			end
			setDownloadView(DL_VIEWS[i % #DL_VIEWS + 1])
		elseif pressed(pad, oldpad, SCE_CTRL_TRIANGLE) then
			if view == "queue" and #ChapterSaver.getDownloadingList() > 0 then
				Dialog.confirm(L().CANCEL_ALL or "Cancel all", L().DL_CANCEL_ALL_Q or "Stop all active and queued downloads?", function()
					ChapterSaver.clearDownloadingList()
				end)
			elseif view == "history" then
				clearHistory()
			end
		elseif pressed(pad, oldpad, SCE_CTRL_START) and row then
			downloadRowMenu(row)
		end
	end
	if slider.V ~= 0 or touch.x then
		Timer.reset(touchTimer)
	end
	if isGrid() then
		mangaSelector:input(#currentMangaList, oldpad, pad, touch.x)
	elseif status == "CATALOGS" then
		parserSelector:input(#parsersList, oldpad, pad, touch.x)
	elseif status == "DOWNLOAD" then
		downloadSelector:input(#downloadRows(), oldpad, pad, touch.x)
	elseif status == "SETTINGS" then
		settingSelector:input(#Settings.list(), oldpad, pad, touch.x)
	elseif status == "IMPORT" then
		importSelector:input(#Import.listDir(), oldpad, pad, touch.x)
	end
	-- touch handling -----------------------------------------------------------
	local top = isGrid() and gridTop() or listTop()
	-- a finger counts from its first frame: during a slow frame a quick tap lasts one frame only, and waiting for a
	-- second frame lost it
	if TOUCH_MODES.MODE == TOUCH_MODES.NONE and touch.x and touch.x > X0 then
		if status == "DOWNLOAD" and touch.y < listTop() - 4 and touch.y > 52 then
			for _, chip in ipairs(downloadChips()) do
				if touch.x >= chip.x0 and touch.x <= chip.x1 then
					setDownloadView(chip.view)
					break
				end
			end
			TOUCH_MODES.MODE = TOUCH_MODES.SLIDE
		elseif status == "LIBRARY" and Catalogs.hasCategoryBar() and touch.y < top and touch.y > 52 then
			-- tap on category chips (scrolled layout)
			for _, c in ipairs(categoryChipLayout()) do
				if touch.x >= c.x and touch.x <= c.x + c.w then
					if c.tab.id ~= currentCategory then
						currentCategory = c.tab.id
						cycleCategory(0)
					end
					break
				end
			end
			TOUCH_MODES.MODE = TOUCH_MODES.SLIDE
		else
			TOUCH_MODES.MODE = TOUCH_MODES.READ
			slider.TouchY = touch.y
		end
	elseif TOUCH_MODES.MODE ~= TOUCH_MODES.NONE and not touch.x then
		if oldtouch.x and TOUCH_MODES.MODE == TOUCH_MODES.READ and oldtouch.y > top then
			if isGrid() then
				local col = floor((oldtouch.x - GRID_X) / PITCH_X)
				local row = floor((oldtouch.y - top + slider.Y) / PITCH_Y)
				local inCardX = (oldtouch.x - GRID_X) - col * PITCH_X <= MANGA_WIDTH
				local inCardY = (oldtouch.y - top + slider.Y) - row * PITCH_Y <= MANGA_HEIGHT
				if col >= 0 and col < COLS and inCardX and inCardY then
					local i = row * COLS + col + 1
					if currentMangaList[i] then
						selectManga(i)
					end
				end
			elseif oldtouch.x > X0 and oldtouch.x < X1 then
				local id = floor((oldtouch.y - listTop() + slider.Y) / rowHeight()) + 1
				if status == "CATALOGS" then
					selectParser(id)
				elseif status == "DOWNLOAD" then
					selectDownloadRow(downloadRows()[id])
				elseif status == "SETTINGS" then
					if Settings.list()[id] then
						selectSetting(id)
					end
				elseif status == "IMPORT" then
					if oldtouch.x < X1 - 70 then
						if Import.listDir()[id] then
							selectImport(id)
						end
					else
						local item = Import.listDir()[id]
						if item and item.active and item.name ~= "..." then
							ChapterSaver.importManga(Import.getPath(item))
							importSelector:resetSelected()
						end
					end
				end
			end
		end
		TOUCH_MODES.MODE = TOUCH_MODES.NONE
	end
	local newItemID = 0
	if TOUCH_MODES.MODE == TOUCH_MODES.READ then
		if abs(slider.V) > 0.1 or abs(slider.TouchY - touch.y) > 10 then
			TOUCH_MODES.MODE = TOUCH_MODES.SLIDE
		elseif not isGrid() and oldtouch.x and oldtouch.x > X0 and oldtouch.x < X1 and oldtouch.y > listTop() then
			local id = floor((oldtouch.y - listTop() + slider.Y) / rowHeight()) + 1
			local count = (status == "CATALOGS" and #parsersList) or (status == "DOWNLOAD" and #downloadRows()) or (status == "SETTINGS" and #Settings.list()) or (status == "IMPORT" and #Import.listDir()) or 0
			if id >= 1 and id <= count then
				newItemID = id
			end
		end
	end
	if slider.ItemID > 0 and newItemID > 0 and slider.ItemID ~= newItemID then
		TOUCH_MODES.MODE = TOUCH_MODES.SLIDE
	else
		slider.ItemID = newItemID
	end
	if TOUCH_MODES.MODE == TOUCH_MODES.SLIDE and oldtouch.x and touch.x and touch.x > X0 then
		slider.V = oldtouch.y - touch.y
	end
end

-------------------------------------------------------------------------------
-- hint panels
-------------------------------------------------------------------------------

function GenPanels()
	local P = Language[Settings.Language].PANEL
	local O = Language[Settings.Language].OTAKIO
	Panels["MANGA"] = {"L\\R", "Cross", "Square", "Triangle", "Start", "Circle",
		["L\\R"] = P.CHANGE_SECTION, Square = P.MODE, Triangle = Language[Settings.Language].APP.SEARCH, Circle = P.BACK, Cross = P.SELECT, Start = O.ADD_REMOVE}
	Panels["IMPORT"] = {"L\\R", "Cross", "Square", "Circle",
		["L\\R"] = P.CHANGE_SECTION, Cross = P.SELECT}
	Panels["LIBRARY"] = {"L\\R", "Cross", "Square", "Triangle", "Start", "Select",
		["L\\R"] = P.CHANGE_SECTION, Cross = P.SELECT, Select = O.CONTINUE_READING, Square = O.CATEGORY, Triangle = P.UPDATE, Start = O.OPTIONS}
	Panels["CATALOGS"] = {"L\\R", "Cross", "Square", "Triangle", "Start",
		["L\\R"] = P.CHANGE_SECTION, Cross = P.SELECT, Square = O.PIN, Triangle = O.GLOBAL_SEARCH, Start = O.LANGUAGE}
	Panels["DOWNLOAD"] = {"L\\R", "Cross", "Square", "Triangle", "Start",
		["L\\R"] = P.CHANGE_SECTION, Cross = P.CANCEL, Square = O.DL_VIEW, Triangle = O.CANCEL_ALL}
	Panels["SETTINGS"] = {"L\\R", "Cross", "Circle",
		["L\\R"] = P.CHANGE_SECTION, Cross = P.SELECT}
	if Screens and Screens.genPanels then
		Screens.genPanels()
	end
end

-------------------------------------------------------------------------------
-- update
-------------------------------------------------------------------------------

local function clampSlider(contentHeight, viewHeight)
	local maxY = max(0, contentHeight - viewHeight)
	if slider.Y < 0 then
		slider.Y = 0
		slider.V = 0
	elseif slider.Y > maxY then
		slider.Y = maxY
		slider.V = 0
		return true
	end
	return false
end

local function requestMorePages()
	if status == "MANGA" and not currentMangaList.NoPages and currentParser and not ParserManager.check(currentMangaList) then
		if page == 1 and #currentMangaList == 0 and CatalogModes.getMangaMode() == "Popular" then
			-- the background status check may have just fetched this very page: show it at once
			local list = SourceStatus.takeFreshPopular(currentParser)
			if list then
				for i = 1, #list do
					currentMangaList[i] = list[i]
				end
				currentMangaList.NoPages = list.NoPages
				page = page + 1
				return
			end
		end
		ParserManager.getMangaListAsync(CatalogModes.getMangaMode(), currentParser, page, currentMangaList, CatalogModes.getSearchData(), CatalogModes.getTagsData())
		page = page + 1
	end
end

function Catalogs.update()
	if abs(slider.V) < 1 then
		slider.V = 0
	else
		slider.Y = slider.Y + slider.V
		slider.V = slider.V / 1.12
	end
	if isGrid() then
		if status == "LIBRARY" then
			local v = Database.getVersion() .. ":" .. currentCategory
			if listVersion ~= v then
				local newList = Database.getMangaList(currentCategory)
				if newList ~= currentMangaList then
					-- keep images of manga that stay in the list
					currentMangaList = newList
					downloadedImages = {}
					for i, m in ipairs(currentMangaList) do
						if m.ImageDownload then
							downloadedImages[#downloadedImages + 1] = i
						end
					end
				end
				listVersion = v
			end
		end
		UpdateMangas()
		if ParserManager.check(currentMangaList) then
			manga_load_status = 1
		end
		local top = gridTop()
		local viewH = 524 - top
		local item = mangaSelector:getSelected()
		if item ~= 0 then
			local rowY = floor((item - 1) / COLS) * PITCH_Y
			local target = rowY + MANGA_HEIGHT / 2 - viewH / 2
			slider.Y = slider.Y + (target - slider.Y) / 4
			if status == "MANGA" and item > #currentMangaList - COLS * 2 then
				requestMorePages()
			end
		end
		local contentH = ceil(#currentMangaList / COLS) * PITCH_Y
		if clampSlider(contentH, viewH) then
			requestMorePages()
		end
		if status == "MANGA" and #currentMangaList == 0 then
			requestMorePages()
		end
	else
		local list, item = {}, 0
		if status == "CATALOGS" then
			parsersList = GetParserList()
			list = parsersList
			item = parserSelector:getSelected()
			Panels["CATALOGS"].Square = parsersList[item] and (Settings.FavouriteParsers[parsersList[item].ID] and L().UNPIN or L().PIN)
		elseif status == "DOWNLOAD" then
			list = downloadRows()
			item = downloadSelector:getSelected()
			local row = list[item]
			local view = currentDownloadView()
			local P = Language[Settings.Language].PANEL
			Panels["DOWNLOAD"].Cross = row and (row.kind == "task" and P.CANCEL or (row.kind == "manga" or row.kind == "hist" and DownloadHistory.findManga(row.entry)) and P.SELECT) or nil
			Panels["DOWNLOAD"].Square = L().DL_VIEW
			Panels["DOWNLOAD"].Start = row and (row.kind == "manga" or row.kind == "hist") and L().OPTIONS or nil
			Panels["DOWNLOAD"].Triangle = (view == "queue" and #ChapterSaver.getDownloadingList() > 0 and L().CANCEL_ALL)
				or (view == "history" and DownloadHistory.count() > 0 and L().DL_CLEAR_HISTORY) or nil
		elseif status == "SETTINGS" then
			list = Settings.list()
			Panels["SETTINGS"].Circle = Settings.inTab() and Language[Settings.Language].PANEL.BACK or nil
			Panels["SETTINGS"].Cross = #list > 0 and Language[Settings.Language].PANEL.SELECT or nil
			item = settingSelector:getSelected()
		elseif status == "IMPORT" then
			list = Import.listDir()
			item = importSelector:getSelected()
			Panels["IMPORT"].Square = list[item] and Import.canImport(list[item]) and Language[Settings.Language].PANEL.IMPORT or nil
			Panels["IMPORT"].Circle = Import.canBack() and Language[Settings.Language].PANEL.BACK or nil
		end
		local rh = rowHeight()
		local viewH = 524 - listTop()
		if item ~= 0 then
			local target = (item - 0.5) * rh - viewH / 2
			slider.Y = slider.Y + (target - slider.Y) / 4
		end
		clampSlider(#list * rh + (status == "SETTINGS" and Settings.getTab() == "About" and CREDITS_H + 24 or 0), viewH)
	end
	Panel.set(Panels[status] or {})
end

-------------------------------------------------------------------------------
-- drawing
-------------------------------------------------------------------------------

local function drawEmpty(title, subtitle)
	UI.emptyState((X0 + X1) / 2, 290, title, subtitle, smile)
end

local function langName(code)
	local P = Language[Settings.Language].PARSERS
	return P[code] or code or ""
end

local function drawRowBase(i, y, selected, h)
	if selected or slider.ItemID == i then
		UI.listHighlight(X0, y + 2, X1, y + (h or ROW_H) - 4, selected)
	end
end

---Value shown on the right side / subtitle of a settings row
local function settingInfo(task)
	local LS = Language[Settings.Language]
	local bool = {
		ShowNSFW = Settings.NSFW, HideInOffline = Settings.HideInOffline, SkipFontLoading = Settings.SkipFontLoad,
		RefreshLibAtStart = Settings.RefreshLibAtStart,
		SilentDownloads = Settings.SilentDownloads,
		LoadSummary = Settings.LoadSummary, AutoUpdateExtensions = Settings.AutoUpdateExtensions,
		AutoDownloadNew = Settings.AutoDownloadNew, Incognito = Settings.Incognito,
		AutoPlayNext = Settings.AutoPlayNext ~= false,
		ShowPlayerStats = Settings.ShowPlayerStats == true,
		CheckExtUpdatesAtStart = Settings.CheckExtUpdatesAtStart ~= false,
		AppAutoUpdate = Settings.AppAutoUpdate ~= false,
		ShowFPS = Settings.ShowFPS == true
	}
	if bool[task] ~= nil then
		return nil, bool[task]
	end
	if task == "Language" then
		return LanguageNames[Settings.Language][Settings.Language]
	elseif task == "PreferredCatalogLanguage" then
		return LS.PARSERS[Settings.ParserLanguage] or Settings.ParserLanguage
	elseif task == "SourceLanguages" then
		return Settings.sourceLanguagesText()
	elseif task == "ChangeUI" then
		return LS.THEME[Settings.Theme] or Settings.Theme
	elseif task == "LibrarySorting" then
		return L().SORT_NAMES[Settings.LibrarySorting] or Settings.LibrarySorting
	elseif task == "LibraryFilter" then
		return L().FILTER_NAMES[Settings.LibraryFilter or "All"]
	elseif task == "ChapterSorting" then
		return Settings.ChapterSorting
	elseif task == "ConnectionTime" then
		return tostring(Settings.ConnectionTime) .. "s"
	elseif task == "Proxy" then
		return Settings.UseProxy and (Settings.ProxyIP .. ":" .. Settings.ProxyPort) or L().OFF
	elseif task == "ShowVersion" then
		return Config.VERSION_NAME
	elseif task == "CheckAppUpdate" then
		return AppUpdate.status()
	elseif task == "SwapXO" then
		return LS.SETTINGS[Settings.KeyType]
	elseif task == "SaveDataPath" then
		return Settings.SaveDataPath .. ":"
	elseif task == "AutoBackup" then
		local days = Settings.AutoBackup or 7
		local modes = L().AUTO_BACKUP_MODES or (Language.English.ANIKIO or Language.English.OTAKIO).AUTO_BACKUP_MODES
		return days == 0 and modes.Off or modes["D" .. days] or tostring(days)
	elseif task == "ImageProxy" then
		return L().PROXY_MODES[Settings.ImageProxy or "Auto"]
	elseif task == "UIFontSize" then
		return L()["UI_TEXT_" .. string.upper(Settings.UIFontSize or "Normal")] or (Settings.UIFontSize or "Normal")
	elseif task == "MaxVideoHeight" then
		return tostring(Settings.MaxVideoHeight or 720) .. "p"
	elseif task == "SkipIntroSeconds" then
		return "+" .. tostring(Settings.SkipIntroSeconds or 85) .. "s"
	elseif task == "SeekStepSeconds" then
		return tostring(Settings.SeekStepSeconds or 10) .. "s"
	elseif task == "PlayerAspect" then
		return Settings.PlayerAspect or "Fit"
	elseif task == "SubSize" then
		return Settings.SubSize or "Medium"
	elseif task == "SubStyle" then
		return Settings.SubStyle or "Box"
	elseif task == "ExtensionRepos" then
		local n = #Extensions.getRepos()
		return string.format(n == 1 and L().N_REPO or L().N_REPOS, n)
	elseif task == "MediaServers" then
		local n = Servers and #Servers.getAll() or 0
		return n == 1 and "1 server" or (tostring(n) .. " servers")
	elseif task == "Trackers" then
		return Trackers and Trackers.connectedSummary and Trackers.connectedSummary() or "Not connected"
	elseif task == "EditCategories" then
		local n = #Database.getCategories()
		return string.format(n == 1 and L().N_CATEGORY or L().N_CATEGORIES, n)
	elseif task == "ClearChapters" then
		if chaptersFolderSize == nil then
			chaptersFolderSize = 0
			local function getDirectorySize(dir)
				local d = listDirectory(dir) or {}
				for k = 1, #d do
					if d[k].directory then
						getDirectorySize(dir .. "/" .. d[k].name)
					else
						chaptersFolderSize = chaptersFolderSize + d[k].size
					end
				end
			end
			getDirectorySize("ux0:data/anikio/chapters")
			if doesDirExist("uma0:data/anikio/chapters") then
				getDirectorySize("uma0:data/anikio/chapters")
			end
		end
		return BytesToStr(chaptersFolderSize)
	elseif task == "ClearAllCache" then
		if cacheFolderSize == nil then
			cacheFolderSize = 0
			local function getDirectorySize(dir)
				local d = listDirectory(dir) or {}
				for j = 1, #d do
					if d[j].directory then
						getDirectorySize(dir .. "/" .. d[j].name)
					else
						cacheFolderSize = cacheFolderSize + d[j].size
					end
				end
			end
			getDirectorySize("ux0:data/anikio/cache")
		end
		return BytesToStr(cacheFolderSize)
	end
	return nil
end

local function drawSettings(item)
	local LS = Language[Settings.Language]
	local list = Settings.list()
	local first = max(1, floor(slider.Y / ROW_H) + 1)
	for i = first, min(#list, first + 8) do
		local task = list[i]
		local y = LIST_TOP + (i - 1) * ROW_H - slider.Y
		drawRowBase(i, y, item == i)
		do
			local title = LS.SETTINGS[task] or task
			local desc = LS.SETTINGS_DESCRIPTION[task]
			local value, toggle, valueColor = settingInfo(task)
			local isTab = Settings.isTab(task)
			local textW = X1 - X0 - 60 - (toggle ~= nil and 60 or 0) - (value and 220 or 0)
			if desc then
				UI.text(FONT20, X0 + 20, y + 10, title, COLOR_FONT, textW)
				UI.text(FONT16, X0 + 20, y + 40, desc, COLOR_SUBFONT, textW)
			else
				UI.text(FONT20, X0 + 20, y + 24, title, COLOR_FONT, textW)
			end
			if toggle ~= nil then
				UI.toggle(X1 - 64, y + 24, toggle)
			elseif value then
				local v = UI.ellipsize(FONT16, value, 240)
				UI.textRight(FONT16, X1 - (isTab and 40 or 20), y + 26, v, valueColor or COLOR_ACCENT)
			end
			if isTab then
				UI.textRight(FONT20, X1 - 16, y + 22, "›", COLOR_SUBFONT)
			end
		end
	end
	if #list == 0 then
		drawEmpty(L().NOTHING_HERE)
	end
end

---Credits card under the About rows
local function drawCredits(y)
	local w = X1 - X0
	if COLOR_DIVIDER then
		UI.roundRect(X0 - 1, y - 1, X1 + 1, y + CREDITS_H + 1, 15, COLOR_DIVIDER)
	end
	UI.roundRect(X0, y, X1, y + CREDITS_H, 14, COLOR_SURFACE)
	Font.print(BONT30, X0 + 24, y + 16, Config.APP_NAME, COLOR_ACCENT)
	UI.text(FONT16, X0 + 24 + Font.getTextWidth(BONT30, Config.APP_NAME) + 12, y + 30, Config.VERSION_NAME, COLOR_SUBFONT)
	UI.text(FONT16, X0 + 24, y + 58, L().ABOUT_TAGLINE, COLOR_FONT, w - 48)
	Graphics.fillRect(X0 + 24, X1 - 24, y + 88, y + 89, COLOR_DIVIDER)
	local sections = {
		{L().CREDITS_AUTHOR, "basitalitech"},
		{L().CREDITS_BASED_ON, "Otakio (Garryth69) · NOBORU (Creckeryop)"},
		{L().CREDITS_ENGINE, "lpp-vita · FFmpeg-vita (SceVideodec / SceAudiodec) · VitaSDK · vita2d", "LuaJIT · curl · OpenSSL · libwebp"},
		{L().CREDITS_SOURCES, L().CREDITS_SOURCES_TEXT},
		{L().CREDITS_TRANSLATIONS, "Community translations · " .. L().CREDITS_REVISED}
	}
	local ty = y + 100
	for _, s in ipairs(sections) do
		UI.text(BONT16, X0 + 24, ty, s[1], COLOR_ACCENT, w - 48)
		ty = ty + 24
		for i = 2, #s do
			UI.text(FONT16, X0 + 24, ty, s[i], COLOR_FONT, w - 48)
			ty = ty + 22
		end
		ty = ty + 8
	end
	UI.text(FONT13, X0 + 24, y + CREDITS_H - 30, "GPLv3 · " .. L().CREDITS_SUPPORT, COLOR_SUBFONT, w - 48)
end

local function drawSources(item)
	local list = parsersList
	if #list == 0 then
		if Extensions.countInstalled() == 0 then
			drawEmpty(L().NO_SOURCES, L().NO_SOURCES_HINT)
		else
			drawEmpty(L().NO_SOURCES_LANG, L().NO_SOURCES_LANG_HINT)
		end
		return
	end
	local first = max(1, floor(slider.Y / ROW_H) + 1)
	local installed = Extensions.getInstalled()
	for i = first, min(#list, first + 8) do
		local parser = list[i]
		local y = LIST_TOP + (i - 1) * ROW_H - slider.Y
		drawRowBase(i, y, item == i)
		-- monogram avatar
		local cx = X0 + 40
		UI.roundRect(cx - 22, y + 13, cx + 22, y + 57, 12, COLOR_SURFACE2)
		UI.textCenter(BONT30, cx, y + 16, (parser.Name or "?"):match("[%w]") or "?", COLOR_ACCENT)
		local extId = parser.ExtensionID
		SourceStatus.drawDot(cx + 20, y + 55, SourceStatus.of(extId or parser.ID, extId and (Extensions.getEntry(extId) or installed[extId])))
		local tx = X0 + 76
		local name = UI.ellipsize(FONT20, parser.Name, 420)
		Font.print(FONT20, tx, y + 10, name, COLOR_FONT)
		local w = tx + Font.getTextWidth(FONT20, name) + 8
		if Settings.FavouriteParsers[parser.ID] then
			UI.icon(MiniStarIcon, w, y + 16, COLOR_ACCENT)
			w = w + 22
		end
		if parser.ID and tostring(parser.ID):find("^SERVER_") then
			w = w + UI.pill(w, y + 13, "SERVER", COLOR_ACCENT_SOFT, COLOR_ACCENT, FONT13) + 6
		end
		if parser.NSFW then
			w = w + UI.tag(w, y + 13, "18+", COLOR_DANGER, COLOR_WHITE) + 6
		end
		if parser.isNew then
			UI.tag(w, y + 13, L().NEW, COLOR_ACCENT, COLOR_ON_ACCENT)
		end
		UI.text(FONT16, tx, y + 40, langName(parser.Lang) .. "  ·  " .. (parser.Link or ""):gsub("^https?://", ""), COLOR_SUBFONT, 640)
		UI.textRight(FONT16, X1 - 16, y + 12, "v" .. tostring(parser.Version), COLOR_SUBFONT)
	end
end

local function drawImport(item)
	local LS = Language[Settings.Language]
	local list = Import.listDir()
	if Import.isEmpty() then
		drawEmpty(L().IMPORT_EMPTY, L().IMPORT_HELP)
	end
	local first = max(1, floor(slider.Y / ROW_H) + 1)
	for i = first, min(#list, first + 8) do
		local object = list[i]
		local y = LIST_TOP + (i - 1) * ROW_H - slider.Y
		drawRowBase(i, y, item == i)
		local isParent = object.name == "..."
		local name = isParent and ("← " .. (L().DL_PARENT_FOLDER or "Parent folder")) or object.name
		local color = COLOR_FONT
		if not object.active then
			if object.directory then
				name = "*" .. LS.IMPORT.EXTERNAL_MEMORY .. "*"
				color = COLOR_ACCENT
			else
				color = COLOR_SUBFONT
			end
		end
		-- Leading type icon (folder / video)
		local icon = object.directory and FolderIcon or (object.active and VideoIcon or nil)
		local tx = X0 + 20
		if icon and icon.e then
			UI.icon(icon, X0 + 18, y + 22, object.directory and COLOR_ACCENT or (object.active and COLOR_FONT or COLOR_SUBFONT))
			tx = X0 + 54
		end
		UI.text(FONT20, tx, y + 10, name, color, X1 - tx - 140)
		local textDis = isParent and LS.IMPORT.GOBACK or object.directory and (object.active and LS.IMPORT.FOLDER or LS.IMPORT.DRIVE .. ' "' .. object.name .. '"') or object.active and LS.IMPORT.FILE or LS.IMPORT.UNSUPFILE
		if not object.directory and object.size and object.size > 0 then
			textDis = textDis .. "  ·  " .. BytesToStr(object.size)
		end
		UI.text(FONT16, tx, y + 40, textDis, COLOR_SUBFONT, X1 - tx - 180)
		-- Format & sidecar subtitle badges on video rows
		local rx = X1 - 56
		if not object.directory and object.active then
			if object.hasSubs then
				local sw = Font.getTextWidth(FONT13, "SUB") + 16
				rx = rx - sw
				UI.pill(rx, y + 24, "SUB", COLOR_ACCENT_SOFT, COLOR_SUCCESS, FONT13)
				rx = rx - 6
			end
			if object.ext and object.ext ~= "" then
				local ew = Font.getTextWidth(FONT13, object.ext) + 16
				rx = rx - ew
				UI.pill(rx, y + 24, object.ext, COLOR_SURFACE2, COLOR_SUBFONT, FONT13)
			end
		end
		if object.active and not isParent then
			UI.icon(ImportIcon, X1 - 44, y + 22, COLOR_ACCENT)
		end
	end
end

local function formatSpeed(bps)
	bps = tonumber(bps) or 0
	if bps <= 0 then
		return nil
	end
	if bps >= 1024 * 1024 then
		return string.format("%.1f MB/s", bps / (1024 * 1024))
	end
	return string.format("%d KB/s", math.floor(bps / 1024))
end

local function formatDlTelemetry(task, isActive)
	if task.stage == "subtitles" then
		return L().DL_SUBTITLES or "Saving subtitles…"
	end
	if not isActive or task.stage == "queued" then
		return L().QUEUED or "queued"
	end
	if task.stage == "resolving" then
		return L().DL_RESOLVING or "Resolving stream…"
	end
	local parts = {}
	if task.kind == "hls" and (task.segTotal or 0) > 0 then
		parts[#parts + 1] = string.format(L().DL_SEGMENTS or "%d/%d seg", task.segDone or 0, task.segTotal)
		if (task.bytesDone or 0) > 0 then
			parts[#parts + 1] = BytesToStr(task.bytesDone)
		end
	elseif (task.bytesTotal or 0) > 0 then
		parts[#parts + 1] = BytesToStr(task.bytesDone or 0) .. " / " .. BytesToStr(task.bytesTotal)
	elseif (task.bytesDone or 0) > 0 then
		parts[#parts + 1] = BytesToStr(task.bytesDone)
	elseif (task.page_count or 0) > 0 then
		parts[#parts + 1] = math.ceil(task.page or 0) .. "/" .. task.page_count
	end
	local spd = formatSpeed(task.speedBps)
	if spd then
		parts[#parts + 1] = spd
	end
	if task.etaSec and task.etaSec > 0 then
		parts[#parts + 1] = string.format(L().DL_LEFT or "%s left", FormatDurationSec(task.etaSec))
	end
	return #parts > 0 and table.concat(parts, "  ·  ") or (L().PREPARING or "preparing…")
end

local function drawDownloads(item)
	local list = downloadRows()
	if #list == 0 then
		local view = currentDownloadView()
		if view == "queue" then
			drawEmpty(L().DL_QUEUE_EMPTY, L().DOWNLOADS_HINT)
		elseif view == "done" then
			drawEmpty(Language[Settings.Language].MESSAGE.NO_DOWNLOADING_MANGA, L().DOWNLOADS_HINT)
		else
			drawEmpty(L().DL_HISTORY_EMPTY, L().DL_HISTORY_HINT)
		end
		return
	end
	local rh = rowHeight()
	local first = max(1, floor(slider.Y / rh) + 1)
	for i = first, min(#list, first + 7) do
		local row = list[i]
		local y = listTop() + (i - 1) * rh - slider.Y
		if row.kind == "section" then
			UI.text(BONT16, X0 + 20, y + rh - 30, row.label, COLOR_ACCENT)
			Graphics.fillRect(X0 + 20, X1 - 20, y + rh - 6, y + rh - 5, COLOR_DIVIDER)
		elseif row.kind == "hist" then
			drawRowBase(i, y, item == i, rh)
			local e = row.entry
			UI.text(FONT20, X0 + 20, y + 9, e.manga or "?", COLOR_FONT, X1 - X0 - 220)
			local sub = e.chapter or "?"
			if e.status == "failed" and e.err and e.err ~= "" then
				sub = sub .. "  ·  " .. e.err
			elseif e.status == "ok" and (e.sizeBytes or 0) > 0 then
				sub = sub .. "  ·  " .. BytesToStr(e.sizeBytes)
			end
			UI.text(FONT16, X0 + 20, y + 39, sub, e.status == "failed" and COLOR_DANGER or COLOR_SUBFONT, X1 - X0 - 220)
			local label, bg, fg = L().DL_STATUS_OK, COLOR_ACCENT_SOFT, COLOR_SUCCESS
			if e.status == "failed" then
				label, bg, fg = L().DL_STATUS_FAILED, WithAlpha(COLOR_DANGER, 55), COLOR_DANGER
			elseif e.status == "canceled" then
				label, bg, fg = L().DL_STATUS_CANCELED, COLOR_SURFACE2, COLOR_SUBFONT
			end
			local pw = Font.getTextWidth(FONT13, label) + 16
			UI.pill(X1 - 18 - pw, y + 11, label, bg, fg, FONT13)
			UI.textRight(FONT13, X1 - 18, y + 41, Clock.relative(e.t) or "", COLOR_SUBFONT)
		elseif row.kind == "manga" then
			drawRowBase(i, y, item == i, rh)
			local m = row.manga
			if not m.ImageDownload then
				loadMangaImage(m)
				m.ImageDownload = true
				downloadThumbs[#downloadThumbs + 1] = m
			end
			if m.Image and m.Image.e then
				DrawDetailsManga(X0 + 14 + 21, y + 4 + 32, m, 64 / MANGA_HEIGHT)
			else
				UI.shimmer(X0 + 14, y + 4, X0 + 56, y + 68)
			end
			local parser = GetParserByID(m.ParserID)
			local drv = ChapterSaver.getMangaDrive and ChapterSaver.getMangaDrive(m) or "ux0"
			local diskSz = ChapterSaver.getMangaDiskSize and ChapterSaver.getMangaDiskSize(m) or 0
			local rightStr = string.format(L().N_CHAPTERS, row.count) .. (diskSz > 0 and ("  ·  " .. BytesToStr(diskSz)) or "")
			local rw = Font.getTextWidth(BONT16, rightStr)
			UI.text(FONT20, X0 + 70, y + 10, m.Name or "?", COLOR_FONT, X1 - X0 - 110 - rw)
			local srcName = parser and parser.Name or m.ParserID or ""
			UI.text(FONT16, X0 + 70, y + 40, srcName, COLOR_SUBFONT, X1 - X0 - 190 - rw)
			local dx = X0 + 70 + min(X1 - X0 - 190 - rw, Font.getTextWidth(FONT16, srcName)) + 10
			UI.pill(dx, y + 41, drv .. ":", COLOR_SURFACE2, COLOR_SUBFONT, FONT13)
			UI.textRight(BONT16, X1 - 18, y + 25, rightStr, COLOR_SUCCESS)
		else
			local task = row.task
			local isActive = (i == 1)
			drawRowBase(i, y, item == i, rh)
			-- Cover thumbnail on queue cards
			local m = task.Manga
			if m and not m.ImageDownload then
				loadMangaImage(m)
				m.ImageDownload = true
				downloadThumbs[#downloadThumbs + 1] = m
			end
			local tx = X0 + 72
			if m and m.Image and m.Image.e then
				DrawDetailsManga(X0 + 14 + 23, y + 9 + 34, m, 69 / MANGA_HEIGHT)
			else
				UI.shimmer(X0 + 14, y + 9, X0 + 60, y + 78)
			end

			-- Top row: Anime title + right percentage / queue badge
			local frac = task.progress or 0
			if frac == 0 and (task.page_count or 0) > 0 then
				frac = (task.page or 0) / task.page_count
			end
			local badgeText, badgeBg, badgeFg
			if isActive and task.stage ~= "resolving" and task.stage ~= "queued" then
				badgeText = math.floor(frac * 100 + 0.5) .. "%"
				badgeBg, badgeFg = COLOR_ACCENT, COLOR_ON_ACCENT
			elseif isActive then
				badgeText = L().PREPARING or "preparing…"
				badgeBg, badgeFg = COLOR_ACCENT_SOFT, COLOR_ACCENT
			else
				badgeText = "#" .. tostring(i)
				badgeBg, badgeFg = COLOR_SURFACE2, COLOR_SUBFONT
			end
			local bw = Font.getTextWidth(FONT13, badgeText) + 16
			UI.pill(X1 - 18 - bw, y + 8, badgeText, badgeBg, badgeFg, FONT13)
			UI.text(BONT16, tx, y + 7, task.MangaName or "?", COLOR_FONT, X1 - tx - bw - 28)

			-- Second row: Episode name + quality/format pill
			local fmtParts = {}
			if task.quality and task.quality ~= "" then
				fmtParts[#fmtParts + 1] = task.quality
			end
			if task.kind and task.kind ~= "" then
				fmtParts[#fmtParts + 1] = string.upper(task.kind)
			end
			local fmtStr = #fmtParts > 0 and table.concat(fmtParts, " · ") or nil
			local fmtW = fmtStr and (Font.getTextWidth(FONT13, fmtStr) + 16) or 0
			if fmtStr then
				UI.pill(X1 - 18 - fmtW, y + 32, fmtStr, COLOR_SURFACE2, COLOR_SUBFONT, FONT13)
			end
			UI.text(FONT16, tx, y + 31, task.ChapterName or "?", COLOR_SUBFONT, X1 - tx - fmtW - 28)

			-- Third row: Rounded download bar (indeterminate while resolving, determinate while downloading)
			local barY = y + 57
			if isActive and task.stage == "resolving" then
				UI.progressIndeterminate(tx, barY, X1 - 18, 7, COLOR_SURFACE2, COLOR_ACCENT)
			elseif not isActive or task.stage == "queued" then
				UI.progress(tx, barY, X1 - 18, 7, 0, COLOR_SURFACE2, COLOR_SUBFONT)
			else
				UI.progress(tx, barY, X1 - 18, 7, frac, COLOR_SURFACE2, task.stage == "subtitles" and COLOR_SUCCESS or COLOR_ACCENT)
			end

			-- Fourth row: Rich live telemetry (segments / MB / speed / ETA)
			UI.text(FONT13, tx, y + 67, formatDlTelemetry(task, isActive), COLOR_SUBFONT, X1 - tx - 24)
		end
	end
end

local function drawGrid()
	local top = gridTop()
	if #currentMangaList == 0 then
		if status == "LIBRARY" then
			if Database.count() == 0 then
				drawEmpty(L().LIBRARY_EMPTY, L().LIBRARY_EMPTY_HINT)
			else
				drawEmpty(L().LIBRARY_FILTER_EMPTY, L().LIBRARY_FILTER_EMPTY_HINT)
			end
		elseif status == "MANGA" then
			if ParserManager.check(currentMangaList) or manga_load_status == 0 then
				-- skeleton grid while the first page loads
				for i = 1, COLS * 2 do
					local x = GRID_X + ((i - 1) % COLS) * PITCH_X
					local y = top + floor((i - 1) / COLS) * PITCH_Y
					UI.shimmer(x, y, x + MANGA_WIDTH, y + MANGA_HEIGHT)
				end
			else
				drawEmpty(Language[Settings.Language].MESSAGE.NO_CATALOG_MANGA)
			end
		end
		return
	end
	local first = max(1, floor(slider.Y / PITCH_Y) * COLS + 1)
	for i = first, min(#currentMangaList, first + COLS * 3 - 1) do
		local x = GRID_X + ((i - 1) % COLS) * PITCH_X
		local y = top - slider.Y + floor((i - 1) / COLS) * PITCH_Y
		if y < 544 and y + MANGA_HEIGHT > top - 40 then
			local manga = currentMangaList[i]
			DrawManga(x + MANGA_WIDTH / 2, y + MANGA_HEIGHT / 2, manga)
			-- badges
			local bx = x + 6
			if status == "LIBRARY" then
				local c = manga.Counter
				if c and c > 0 then
					bx = bx + UI.tag(bx, y + 6, tostring(c), COLOR_ACCENT, COLOR_ON_ACCENT) + 4
				end
				if Settings.ShowDownloadBadge ~= false and ChapterSaver.hasDownloadsForManga(manga) then
					UI.tag(bx, y + 6, "↓", COLOR_SUCCESS, COLOR_BLACK)
				end
			elseif status == "MANGA" and Database.check(manga) then
				UI.tag(bx, y + 6, L().IN_LIBRARY, COLOR_ACCENT, COLOR_ON_ACCENT)
			end
		end
	end
	local item = mangaSelector:getSelected()
	if item ~= 0 then
		local x = GRID_X + ((item - 1) % COLS) * PITCH_X
		local y = top - slider.Y + floor((item - 1) / COLS) * PITCH_Y
		UI.focusRing(x, y, x + MANGA_WIDTH, y + MANGA_HEIGHT)
	end
	-- loading more indicator at the end of the catalog
	if status == "MANGA" and ParserManager.check(currentMangaList) then
		UI.spinner((X0 + X1) / 2, 510, 10)
	end
	UI.scrollbar(X1 + 6, top, 520, slider.Y, ceil(#currentMangaList / COLS) * PITCH_Y, 524 - top)
end

local function cachedFreeSpaceLabel()
	local drv = Settings.getSaveDrivePath()
	local nowT = UI.time or 0
	if freeSpaceCache.drive ~= drv or nowT - freeSpaceCache.t > 3000 or not freeSpaceCache.text then
		local bytes = getFreeSpace and getFreeSpace(drv .. ":") or 0
		freeSpaceCache.drive = drv
		freeSpaceCache.t = nowT
		freeSpaceCache.text = string.format(L().DL_FREE_SPACE or "%s: %s free", drv, BytesToStr(bytes))
		if bytes < 100 * 1024 * 1024 then
			freeSpaceCache.color = COLOR_DANGER
		elseif bytes < 500 * 1024 * 1024 then
			freeSpaceCache.color = COLOR_WARNING
		else
			freeSpaceCache.color = COLOR_SUBFONT
		end
	end
	return freeSpaceCache.text, freeSpaceCache.color
end

local function drawHeader()
	local LS = Language[Settings.Language]
	local headerH = isGrid() and gridTop() - 6 or listTop() - 4
	if status == "LIBRARY" then
		UI.header(L().LIBRARY, Database.count() > 0 and tostring(Database.count()) or nil, nil, headerH - 1)
		if LibraryRefresh.current then
			local text = string.format(L().REFRESHING, LibraryRefresh.current, LibraryRefresh.total)
			UI.textRight(FONT16, X1 - 30, 22, text, COLOR_SUBFONT)
			UI.spinner(X1 - 12, 32, 7)
		end
		local filter = Settings.LibraryFilter or "All"
		if filter ~= "All" and not LibraryRefresh.current then
			local txt = L().FILTER .. ": " .. (L().FILTER_NAMES[filter] or filter)
			local pw = Font.getTextWidth(FONT13, txt) + 16
			UI.pill(X1 - pw, 20, txt, COLOR_ACCENT_SOFT, COLOR_ACCENT, FONT13)
		end
		if Catalogs.hasCategoryBar() then
			for _, c in ipairs(categoryChipLayout()) do
				UI.chip(c.x, 58, c.tab.name, c.tab.id == currentCategory)
			end
		end
	elseif status == "MANGA" then
		local mode = CatalogModes.getMangaMode()
		local sub = LS.MODES[mode] or mode
		if mode == "Search" then
			sub = sub .. ' "' .. Engines.decodeSearch(CatalogModes.getSearchData() or "") .. '"'
		end
		UI.header(currentParser and currentParser.Name or "", sub, nil, headerH - 1)
	elseif status == "CATALOGS" then
		UI.header(L().BROWSE, LS.PARSERS[Settings.ParserLanguage] or Settings.ParserLanguage, nil, headerH - 1)
	elseif status == "DOWNLOAD" then
		UI.header(L().DOWNLOADS, nil, nil, headerH - 1)
		local fsText, fsCol = cachedFreeSpaceLabel()
		if fsText then
			local pw = Font.getTextWidth(FONT13, fsText) + 18
			UI.pill(X1 - pw, 20, fsText, COLOR_SURFACE2, fsCol, FONT13)
		end
		local view = currentDownloadView()
		for _, chip in ipairs(downloadChips()) do
			UI.chip(chip.x0, 58, chip.label, chip.view == view)
		end
	elseif status == "SETTINGS" then
		local tab = Settings.getTab()
		if Settings.inTab() then
			UI.header(LS.SETTINGS[tab] or tab, nil, nil, headerH - 1)
		else
			UI.header(L().MORE, nil, nil, headerH - 1)
		end
	elseif status == "IMPORT" then
		UI.header(L().IMPORT, Import.getCurrentPathLabel and Import.getCurrentPathLabel() or nil, nil, headerH - 1)
	end
end

function Catalogs.draw()
	Graphics.fillRect(Config.RAIL_WIDTH, 960, 0, 544, COLOR_BACK)
	if status == "SETTINGS" then
		drawSettings(settingSelector:getSelected())
		local contentH = #Settings.list() * ROW_H + (Settings.inTab() and Settings.getTab() == "About" and (CREDITS_H + 24) or 0)
		UI.scrollbar(X1 + 6, LIST_TOP, 520, slider.Y, contentH, 524 - LIST_TOP)
		if Settings.inTab() and Settings.getTab() == "About" then
			drawCredits(LIST_TOP + #Settings.list() * ROW_H - slider.Y + 12)
		end
	elseif status == "CATALOGS" then
		drawSources(parserSelector:getSelected())
		UI.scrollbar(X1 + 6, LIST_TOP, 520, slider.Y, #parsersList * ROW_H, 524 - LIST_TOP)
	elseif status == "IMPORT" then
		drawImport(importSelector:getSelected())
		UI.scrollbar(X1 + 6, LIST_TOP, 520, slider.Y, #Import.listDir() * ROW_H, 524 - LIST_TOP)
	elseif status == "DOWNLOAD" then
		drawDownloads(downloadSelector:getSelected())
		UI.scrollbar(X1 + 6, listTop(), 520, slider.Y, #downloadRows() * rowHeight(), 524 - listTop())
	elseif isGrid() then
		drawGrid()
	end
	-- header band (drawn last so content scrolls beneath it)
	local headerH = isGrid() and gridTop() - 6 or listTop() - 4
	Graphics.fillRect(Config.RAIL_WIDTH, 960, 0, headerH, COLOR_BACK)
	drawHeader()
end

---Frees all images loaded in catalog
function Catalogs.shrink()
	for _, i in ipairs(downloadedImages) do
		freeMangaImage(currentMangaList[i])
	end
	ParserManager.remove(currentMangaList)
	Loading.setStatus("NONE")
end

function Catalogs.terminate()
	Catalogs.shrink()
	downloadedImages = {}
	if status ~= "LIBRARY" then
		currentMangaList = {}
	end
	listVersion = -1
	page = 1
	slider.Y = 0
	slider.V = 0
	manga_load_status = 0
	mangaSelector:resetSelected()
	parserSelector:resetSelected()
	downloadSelector:resetSelected()
	settingSelector:resetSelected()
	importSelector:resetSelected()
end

function Catalogs.getStatus()
	return status
end

---@param newStatus string
function Catalogs.setStatus(newStatus)
	if status == "LIBRARY" and newStatus ~= "LIBRARY" then
		currentMangaList = {}
	end
	if status == "DOWNLOAD" and newStatus ~= "DOWNLOAD" then
		freeDownloadThumbs()
	end
	status = newStatus
	downloadedCache = nil
	chaptersFolderSize = nil
	cacheFolderSize = nil
	freeSpaceCache.t = -99999
	manga_load_status = 0
	smile = smilesList[math.random(1, #smilesList)]
	Catalogs.terminate()
end

-------------------------------------------------------------------------------
-- Category editor (Settings > Library > Edit categories, or library options)
-------------------------------------------------------------------------------
CategoryEditor = {}

local function askName(default)
	local name = TextInput(L().CATEGORY_NAME, default or "", 32)
	if name then
		name = name:gsub("^%s+", ""):gsub("%s+$", "")
		if name ~= "" then
			return name
		end
	end
end

function CategoryEditor.open()
	local items = {{label = "+ " .. L().ADD_CATEGORY, value = "add"}}
	for _, c in ipairs(Database.getCategories()) do
		items[#items + 1] = {label = c.name, value = c.id}
	end
	Dialog.menu(L().EDIT_CATEGORIES, items, function(item)
		if item.value == "add" then
			local name = askName()
			if name then
				Database.addCategory(name)
			end
			CategoryEditor.open()
		else
			local id = item.value
			Dialog.menu(item.label, {
				{label = L().RENAME, value = "rename"},
				{label = L().MOVE_UP, value = "up"},
				{label = L().MOVE_DOWN, value = "down"},
				{label = L().DELETE, value = "delete", danger = true}
			}, function(action)
				if action.value == "rename" then
					local name = askName(item.label)
					if name then
						Database.renameCategory(id, name)
					end
					CategoryEditor.open()
				elseif action.value == "up" or action.value == "down" then
					Database.moveCategory(id, action.value == "up" and -1 or 1)
					CategoryEditor.open()
				elseif action.value == "delete" then
					Dialog.confirm(L().DELETE_CATEGORY_Q, item.label, function()
						Database.removeCategory(id)
						if currentCategory == id then
							currentCategory = 0
						end
						CategoryEditor.open()
					end)
				end
			end)
		end
	end)
end

---Assign categories to a manga (from details screen)
function CategoryEditor.assign(manga)
	local cats = Database.getCategories()
	if #cats == 0 then
		CategoryEditor.open()
		return
	end
	local current = Database.getMangaCategories(manga)
	local items = {}
	for i, c in ipairs(cats) do
		items[i] = {label = c.name, checked = current[c.id] == true, id = c.id}
	end
	Dialog.checklist(L().SET_CATEGORIES, items, function(result)
		local set = {}
		for _, it in ipairs(result) do
			if it.checked then
				set[it.id] = true
			end
		end
		Database.setMangaCategories(manga, set)
	end)
end
