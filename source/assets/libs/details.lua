Details = {}

local status = "END"
local selectedManga = nil

local slider = CreateSlider()
local deleteFile = System.deleteFile
local doesFileExist = System.doesFileExist
local isCJK = IsCJK

local descriptionString = nil
local descriptionWordList = {}

local MANGA_COVER_CENTER_POINT = CreatePoint(140, 326 / 2 + 85)
local TOUCH_MODES = TOUCH_MODES
local DESCRIPTION_WIDTH = 670
local LINE_HEIGHT = 22

local chaptersMaxHeightOffset = 0
local descriptionMaxHeightOffset = 0

local fade = 0
local oldFade = 1

local menuIcon = Image:new(Graphics.loadImage("app0:assets/icons/menu.png"))
local sortIcons = {
	["N->1"] = Image:new(Graphics.loadImage("app0:assets/icons/sort-9-1.png")),
	["1->N"] = Image:new(Graphics.loadImage("app0:assets/icons/sort-1-9.png"))
}

local function LO()
	local ls = Language[Settings.Language]
	return ls.ANIKIO or ls.OTAKIO
end

local maxMangaNameTickerTimeMs = 0
local maxMangaNameOffset = 0
local maxChapterNameTickerTimeMs = 0
local maxChapterNameOffset = 0

local fadeTimer = Timer.new()
local mangaNameTickerTimer = Timer.new()
local chapterNameTickerTimer = Timer.new()

local is_notification_showed = false
local is_description_expanded = false
local is_chapter_list_loaded_offline = false
local is_chapter_list_ready = false

local chaptersList = {}
local continueChapterNumber
local EP_PAGE_SIZE = 100
local PAGINATION_H = 38
local epPage = 1

local function getTotalPages()
	return math.max(1, math.ceil(#chaptersList / EP_PAGE_SIZE))
end

local function isPaginated()
	return #chaptersList > EP_PAGE_SIZE
end

local function getPaginationHeight()
	return isPaginated() and PAGINATION_H or 0
end

local function getListTopOffset()
	return chaptersMaxHeightOffset + getPaginationHeight()
end

local function getPageBounds()
	local total = #chaptersList
	if total == 0 then
		return 0, 0
	end
	local pages = getTotalPages()
	if epPage > pages then
		epPage = pages
	elseif epPage < 1 then
		epPage = 1
	end
	local offset = (epPage - 1) * EP_PAGE_SIZE
	return offset, math.min(EP_PAGE_SIZE, total - offset)
end

local function pageRowToReal(row)
	local total = #chaptersList
	if total == 0 or not row or row < 1 then
		return 0
	end
	local offset, count = getPageBounds()
	if row > count then
		return 0
	end
	local displayIdx = offset + row
	if Settings.ChapterSorting == "N->1" then
		return total - displayIdx + 1
	end
	return displayIdx
end

local function realToPageRow(realIdx)
	local total = #chaptersList
	if total == 0 or not realIdx or realIdx < 1 or realIdx > total then
		return 0
	end
	local displayIdx = Settings.ChapterSorting == "N->1" and (total - realIdx + 1) or realIdx
	local offset, count = getPageBounds()
	local row = displayIdx - offset
	if row >= 1 and row <= count then
		return row
	end
	return 0
end

local function paginationChips()
	local total = #chaptersList
	local pages = getTotalPages()
	if pages <= 1 then
		return {}
	end
	local chips = {}
	local y0 = 95 + chaptersMaxHeightOffset + 4
	local y1 = y0 + 28
	local x = 270
	chips[#chips + 1] = {id = "prev", label = "‹", page = math.max(1, epPage - 1), disabled = epPage <= 1, x0 = x, x1 = x + 30, y0 = y0, y1 = y1}
	x = x + 36
	local maxVisible = 5
	local startP = math.max(1, epPage - math.floor(maxVisible / 2))
	local endP = math.min(pages, startP + maxVisible - 1)
	startP = math.max(1, endP - maxVisible + 1)
	local rev = Settings.ChapterSorting == "N->1"
	for p = startP, endP do
		local firstIdx = (p - 1) * EP_PAGE_SIZE + 1
		local lastIdx = math.min(total, p * EP_PAGE_SIZE)
		local label
		if rev then
			local hi = total - firstIdx + 1
			local lo = total - lastIdx + 1
			label = lo == hi and tostring(hi) or (hi .. "–" .. lo)
		else
			label = firstIdx == lastIdx and tostring(firstIdx) or (firstIdx .. "–" .. lastIdx)
		end
		local w = math.max(66, Font.getTextWidth(FONT13, label) + 20)
		if x + w > 910 then
			break
		end
		chips[#chips + 1] = {id = "page", label = label, page = p, active = (p == epPage), x0 = x, x1 = x + w, y0 = y0, y1 = y1}
		x = x + w + 6
	end
	chips[#chips + 1] = {id = "next", label = "›", page = math.min(pages, epPage + 1), disabled = epPage >= pages, x0 = x, x1 = x + 30, y0 = y0, y1 = y1}
	return chips
end

local detailsSelector =
	Selector:new(
	-1,
	1,
	-3,
	3,
	function()
		return math.floor((slider.Y - 20 + 90) / 80)
	end
)

local function setPage(p)
	local pages = getTotalPages()
	p = math.max(1, math.min(pages, p))
	if p ~= epPage then
		epPage = p
		slider.Y = -15
		slider.V = 0
		detailsSelector:resetSelected()
	end
end

---Updates scrolling movement
local function updateScrolling()
	local _, pageCount = getPageBounds()
	local topOff = getListTopOffset()
	local selectedItem = detailsSelector.getSelected()
	if selectedItem ~= 0 then
		slider.Y = slider.Y + (selectedItem * 80 - (544 - topOff) / 2 - slider.Y) / 5
	end
	slider.Y = slider.Y + slider.V
	slider.V = slider.V / 1.12
	if math.abs(slider.V) < 0.1 then
		slider.V = 0
	end
	if slider.Y < -15 then
		slider.Y = -15
		slider.V = 0
	elseif slider.Y > (pageCount * 80 - 464 + topOff) then
		slider.Y = math.max(-15, pageCount * 80 - 464 + topOff)
		slider.V = 0
	end
end

local easingFunction = EaseInOutCubic

---Updates animation of fade in or out
local function updateAnimations()
	if status == "START" then
		fade = easingFunction(math.min((Timer.getTime(fadeTimer) / 500), 1))
	elseif status == "WAIT" then
		if fade == 0 then
			status = "END"
		end
		fade = 1 - easingFunction(math.min((Timer.getTime(fadeTimer) / 500), 1))
	end
	if Timer.getTime(mangaNameTickerTimer) > 3500 + maxMangaNameTickerTimeMs then
		Timer.reset(mangaNameTickerTimer)
	end
	if Timer.getTime(chapterNameTickerTimer) > 3500 + maxChapterNameTickerTimeMs then
		Timer.reset(chapterNameTickerTimer)
	end
	if ParserManager.check(chaptersList) then
		Loading.setStatus("WHITE", 580, 250)
	else
		Loading.setStatus("NONE")
	end
end

---Updates `chaptersMaxHeightOffset` depending on if description is expanded
local function updateMangaDescriptionMaxHeight()
	if #descriptionWordList > 0 then
		local linesCount = is_description_expanded and #descriptionWordList or math.min(2, #descriptionWordList)
		local finalOffset = linesCount * LINE_HEIGHT + LINE_HEIGHT + 10
		if linesCount ~= #descriptionWordList or linesCount > 2 then
			finalOffset = finalOffset + LINE_HEIGHT
			chaptersMaxHeightOffset = math.max(LINE_HEIGHT * 4 + 10, math.min(chaptersMaxHeightOffset + (math.min(LINE_HEIGHT * (linesCount + 2) + 10, 544 - 95) - chaptersMaxHeightOffset) / 8, math.min(LINE_HEIGHT * (#descriptionWordList + 2) + 10, 544 - 95)))
			if not is_description_expanded then
				descriptionMaxHeightOffset = descriptionMaxHeightOffset - descriptionMaxHeightOffset / 8
			end
		else
			chaptersMaxHeightOffset = finalOffset
		end
	else
		chaptersMaxHeightOffset = 0
	end
end

---@param newDescription string
---Updates `descriptionString` and `descriptionWordList`
---This function analizing `newDescription` and creates data to make something like `align-text:justify` on css
local function updateMangaDescription(newDescription)
	descriptionString = (newDescription or ""):gsub("^%s+", ""):gsub("%s+$", "")
	local wordList = {}
	for word in descriptionString:gmatch("[^ ]+") do
		local newWord = ""
		-- one UTF-8 character at a time (string.sub is UTF-8 aware but restarts from the first character on each call)
		for s in it_utf8(word) do
			if isCJK(s) or s == "\n" then
				if newWord ~= "" then
					wordList[#wordList + 1] = newWord
					newWord = ""
				end
				wordList[#wordList + 1] = s
			else
				if s:match("[%.,]") then
					newWord = newWord .. s
					wordList[#wordList + 1] = newWord
					newWord = ""
				else
					newWord = newWord .. s
				end
			end
		end
		if newWord ~= "" then
			wordList[#wordList + 1] = newWord
		end
	end
	local lines = {}
	if #wordList > 0 then
		local w = 0
		lines[1] = {}
		for n = 1, #wordList do
			local word = wordList[n]
			local wordWidth = Font.getTextWidth(FONT16, word)
			if word == "\n" then
				w = 0
				lines[#lines].SpaceWidth = 4
				lines[#lines + 1] = {}
			elseif w + wordWidth + 4 > DESCRIPTION_WIDTH then
				w = wordWidth
				local spaceWidth = 0
				for i = 1, #lines[#lines] do
					spaceWidth = spaceWidth + lines[#lines][i].Width
				end
				spaceWidth = (DESCRIPTION_WIDTH - spaceWidth) / #lines[#lines]
				lines[#lines].SpaceWidth = spaceWidth
				lines[#lines + 1] = {}
			else
				w = w + wordWidth + 4
			end
			if word ~= "\n" then
				lines[#lines][#lines[#lines] + 1] = {Word = word, Width = wordWidth}
			end
		end
		lines[#lines].SpaceWidth = 4
	end
	descriptionWordList = lines
end

---Updates `chaptersList` when it's ready
local function updateChaptersList()
	if not is_chapter_list_loaded_offline and not ParserManager.check(chaptersList) then
		if #chaptersList > 0 then
			if Cache.isCached(chaptersList[1].Manga) then
				is_chapter_list_loaded_offline = true
				Cache.saveChapters(chaptersList[1].Manga, chaptersList)
			end
			local manga = chaptersList[1].Manga
			local function linkKey(l)
				return type(l) == "table" and l.Link or l
			end
			if manga.NewImageLink and linkKey(manga.NewImageLink) ~= linkKey(selectedManga.ImageLink) then
				local cover_path = "ux0:data/anikio/cache/" .. Cache.getKey(selectedManga) .. "/cover.image"
				if doesFileExist(cover_path) then
					deleteFile(cover_path)
				end
				selectedManga.ImageLink = manga.NewImageLink
				selectedManga.ImageDownload = nil
			end
		end
	end
	if not is_chapter_list_ready and not ParserManager.check(chaptersList) then
		is_chapter_list_ready = true
		if Settings.LoadSummary then
			updateMangaDescription(chaptersList.Description or "")
		else
			updateMangaDescription("")
		end
	end
end

---Sets Continue button to latest read chapter in given `Manga`
local function updateContinueChapterNumber()
	if AppMode == MENU and not continueChapterNumber and not ParserManager.check(chaptersList) then
		continueChapterNumber = 0
		if #chaptersList > 0 then
			chaptersList[1].Manga.Counter = #chaptersList
			local latestChapter = Cache.getLatestBookmark(selectedManga)
			for i = 1, #chaptersList do
				local key = chaptersList[i].Link:gsub("%p", "")
				if latestChapter == key then
					local bookmark = Cache.getBookmark(chaptersList[i])
					if bookmark == true then
						continueChapterNumber = i + 1
						if not chaptersList[continueChapterNumber] then
							continueChapterNumber = i
						end
						chaptersList[1].Manga.Counter = #chaptersList - i
					else
						continueChapterNumber = i
						chaptersList[1].Manga.Counter = #chaptersList - i + 1
					end
					break
				end
			end
			if continueChapterNumber > 0 then
				local continueChapterName = chaptersList[continueChapterNumber].Name or ("Chapter " .. continueChapterNumber)
				maxChapterNameTickerTimeMs = 25 * string.len(continueChapterName)
				maxChapterNameOffset = math.max(Font.getTextWidth(FONT16, continueChapterName) - 220, 0)
				Timer.reset(chapterNameTickerTimer)
			end
		end
	end
end

---@param manga table
---Sets `manga` to details
function Details.setManga(manga)
	if manga then
		Diag.trail("details", tostring(manga.ParserID) .. " / " .. tostring(manga.Name))
	end
	if manga then
		selectedManga = manga
		status = "START"
		oldFade = 1
		slider.Y = -50

		maxMangaNameTickerTimeMs = 50 * string.len(manga.Name)
		maxMangaNameOffset = math.max(Font.getTextWidth(BONT30, manga.Name) - 960 + 88 + 88 + 88, 0)

		chaptersList = {}
		epPage = 1
		detailsSelector:resetSelected()

		if Cache.isCached(selectedManga) and not Cache.BookmarksLoaded(selectedManga) then
			Cache.loadBookmarks(selectedManga)
		elseif Database.check(selectedManga) then
			Cache.addManga(selectedManga, chaptersList)
		end

		continueChapterNumber = nil

		if Threads.isOnline() and GetParserByID(manga.ParserID) then
			-- first in line: what's on screen goes before queued work (a global search's sources...)
			ParserManager.getChaptersAsync(manga, chaptersList, true)
			is_chapter_list_loaded_offline = false
		else
			chaptersList = Cache.loadChapters(manga)
			is_chapter_list_loaded_offline = true
		end
		is_chapter_list_ready = false
		is_notification_showed = false
		is_description_expanded = false

		descriptionWordList = {}
		descriptionMaxHeightOffset = 0

		Timer.reset(fadeTimer)
		Timer.reset(mangaNameTickerTimer)
	end
end

---Adds / Removes Manga from library
local function addToLibrary()
	if Database.check(selectedManga) then
		Database.removeManga(selectedManga)
		Notifications.push(Language[Settings.Language].NOTIFICATIONS.REMOVED_FROM_LIBRARY)
	else
		Database.addManga(selectedManga)
		Cache.addManga(selectedManga)
		Notifications.push(Language[Settings.Language].NOTIFICATIONS.ADDED_TO_LIBRARY)
		if #Database.getCategories() > 0 then
			CategoryEditor.assign(selectedManga)
		end
	end
end

---@param item integer
---Download / Stop Download / Delete `chaptersList[item]` episode (with confirmation before deleting)
local function downloadChapter(item)
	local is_wifi_enabled = Threads.isOnline()
	item = chaptersList[item]
	if item then
		Cache.addManga(selectedManga, chaptersList)
		Cache.makeHistory(selectedManga)
		if not ChapterSaver.check(item) then
			if ChapterSaver.is_downloading(item) then
				Dialog.confirm(LO().DL_CANCEL_Q or "Cancel download?", item.Name or "", function()
					ChapterSaver.stop(item)
				end)
			elseif is_wifi_enabled then
				ChapterSaver.downloadChapter(item)
			else
				Notifications.pushUnique(Language[Settings.Language].SETTINGS.NoConnection, nil, "warn")
			end
		else
			Dialog.confirm(LO().DL_DELETE_CHAPTER or "Delete this downloaded episode?", item.Name or "", function()
				ChapterSaver.delete(item)
			end)
		end
	end
end

---@param item integer
---Opens VideoPlayer via unified launcher (offline stream first, then extension/server stream resolution)
local function readChapter(item)
	if chaptersList[item] and VideoPlayer and VideoPlayer.playEpisode then
		VideoPlayer.playEpisode(chaptersList, item, selectedManga)
		continueChapterNumber = nil
	end
end

---@param oldPad table
---@param pad table
---@param oldTouch table
---@param touch table
---Updates input for Details menu
function Details.input(oldPad, pad, oldTouch, touch)
	if status == "START" then
		local topOff = getListTopOffset()
		local _, pageCount = getPageBounds()
		local oldTouchMode = TOUCH_MODES.MODE
		if TOUCH_MODES.MODE == TOUCH_MODES.NONE and touch.x and touch.x > 240 then -- from the first frame, as in catalogs.lua
			TOUCH_MODES.MODE = TOUCH_MODES.READ
			slider.TouchY = touch.y
		elseif TOUCH_MODES.MODE ~= TOUCH_MODES.NONE and not touch.x then
			if TOUCH_MODES.MODE == TOUCH_MODES.READ and oldTouch.x then
				if isPaginated() and oldTouch.x > 265 and oldTouch.x < 955 and oldTouch.y > 95 + chaptersMaxHeightOffset and oldTouch.y <= 95 + topOff then
					for _, c in ipairs(paginationChips()) do
						if not c.disabled and oldTouch.x >= c.x0 and oldTouch.x <= c.x1 then
							setPage(c.page)
							break
						end
					end
				elseif oldTouch.x > 320 and oldTouch.x < 955 and oldTouch.y > 90 + topOff then
					local row = math.floor((slider.Y + oldTouch.y - 20 - topOff) / 80)
					local id = pageRowToReal(row)
					if id > 0 then
						if oldTouch.x < 866 or selectedManga.ParserID == "IMPORTED" then
							readChapter(id)
						else
							downloadChapter(id)
						end
					end
				elseif oldTouch.x > 270 and oldTouch.x < 960 and oldTouch.y > 90 and oldTouch.y <= 90 + chaptersMaxHeightOffset then
					is_description_expanded = not is_description_expanded
				end
			end
			TOUCH_MODES.MODE = TOUCH_MODES.NONE
		end
		local is_description_scrollable = not (is_description_expanded and #descriptionWordList >= 13)
		if is_description_scrollable then
			if isPaginated() then
				if Controls.check(pad, SCE_CTRL_LEFT) and not Controls.check(oldPad, SCE_CTRL_LEFT) then
					setPage(epPage - 1)
				elseif Controls.check(pad, SCE_CTRL_RIGHT) and not Controls.check(oldPad, SCE_CTRL_RIGHT) then
					setPage(epPage + 1)
				else
					local lrMask = SCE_CTRL_LEFT + SCE_CTRL_RIGHT
					local pNoLR = Controls.check(pad, SCE_CTRL_LEFT) and (pad - SCE_CTRL_LEFT) or pad
					pNoLR = Controls.check(pNoLR, SCE_CTRL_RIGHT) and (pNoLR - SCE_CTRL_RIGHT) or pNoLR
					local oNoLR = Controls.check(oldPad, SCE_CTRL_LEFT) and (oldPad - SCE_CTRL_LEFT) or oldPad
					oNoLR = Controls.check(oNoLR, SCE_CTRL_RIGHT) and (oNoLR - SCE_CTRL_RIGHT) or oNoLR
					local _ = lrMask
					detailsSelector:input(pageCount, oNoLR, pNoLR, touch.x)
				end
			else
				detailsSelector:input(pageCount, oldPad, pad, touch.x)
			end
		else
			if Controls.check(pad, SCE_CTRL_UP) then
				descriptionMaxHeightOffset = math.max(descriptionMaxHeightOffset - 3, 0)
			elseif Controls.check(pad, SCE_CTRL_DOWN) then
				descriptionMaxHeightOffset = math.min(descriptionMaxHeightOffset + 3, math.max(0, #descriptionWordList * LINE_HEIGHT - (544 - 95 - 24 - 24 - 10)))
			end
		end
		if oldTouch.x and not touch.x then
			if oldTouch.x > 20 and oldTouch.x < 260 and oldTouch.y > 416 and oldTouch.y < 475 then
				addToLibrary()
			elseif oldTouch.x > 20 and oldTouch.x < 260 and oldTouch.y > 480 then
				if continueChapterNumber then
					readChapter(continueChapterNumber > 0 and continueChapterNumber or 1)
				end
			elseif oldTouch.x > 960 - 88 and oldTouch.y < 90 and is_chapter_list_ready and oldTouchMode == TOUCH_MODES.READ then
				Details.actionsMenu()
			elseif oldTouch.x > 960 - 88 - 88 and oldTouch.y < 90 and oldTouchMode == TOUCH_MODES.READ then
				SettingsFunctions.ChapterSorting()
				Settings.save()
				epPage = 1
				slider.Y = -15
				detailsSelector:resetSelected()
			end
		elseif Controls.check(pad, SCE_CTRL_TRIANGLE) and not Controls.check(oldPad, SCE_CTRL_TRIANGLE) then
			addToLibrary()
		elseif is_description_scrollable and Controls.check(pad, SCE_CTRL_CROSS) and not Controls.check(oldPad, SCE_CTRL_CROSS) then
			local id = pageRowToReal(detailsSelector.getSelected())
			if id > 0 then
				readChapter(id)
			end
		elseif Controls.check(pad, SCE_CTRL_CIRCLE) and not Controls.check(oldPad, SCE_CTRL_CIRCLE) or (touch.x and not oldTouch.x and touch.x < 88 and touch.y < 90) then
			status = "WAIT"
			Loading.setStatus("NONE")
			ParserManager.remove(chaptersList)
			Timer.reset(fadeTimer)
			oldFade = fade
		elseif is_description_scrollable and Controls.check(pad, SCE_CTRL_SQUARE) and not Controls.check(oldPad, SCE_CTRL_SQUARE) and selectedManga.ParserID ~= "IMPORTED" then
			local id = pageRowToReal(detailsSelector.getSelected())
			if id > 0 then
				downloadChapter(id)
			end
		elseif Controls.check(pad, SCE_CTRL_SELECT) and not Controls.check(oldPad, SCE_CTRL_SELECT) then
			if continueChapterNumber then
				readChapter(continueChapterNumber > 0 and continueChapterNumber or 1)
			end
		elseif Controls.check(pad, SCE_CTRL_START) and not Controls.check(oldPad, SCE_CTRL_START) and is_chapter_list_ready then
			Details.actionsMenu()
		elseif Controls.check(pad, SCE_CTRL_RTRIGGER) and not Controls.check(oldPad, SCE_CTRL_RTRIGGER) and is_chapter_list_ready then
			SettingsFunctions.ChapterSorting()
			Settings.save()
			epPage = 1
			slider.Y = -15
			detailsSelector:resetSelected()
		elseif Controls.check(pad, SCE_CTRL_LTRIGGER) and not Controls.check(oldPad, SCE_CTRL_LTRIGGER) and is_chapter_list_ready then
			is_description_expanded = not is_description_expanded
		end
		local newItemID = 0
		if TOUCH_MODES.MODE == TOUCH_MODES.READ then
			if math.abs(slider.V) > 0.1 or math.abs(touch.y - slider.TouchY) > 10 then
				TOUCH_MODES.MODE = TOUCH_MODES.SLIDE
			else
				if oldTouch.x and oldTouch.x > 320 and oldTouch.x < 900 and oldTouch.y > 90 + topOff then
					local row = math.floor((slider.Y - 20 + oldTouch.y - topOff) / 80)
					local id = pageRowToReal(row)
					if id > 0 and chaptersList[id] then
						newItemID = id
					end
				end
			end
		elseif TOUCH_MODES.MODE == TOUCH_MODES.SLIDE then
			if touch.x and oldTouch.x then
				slider.V = oldTouch.y - touch.y
			end
		end
		if slider.ItemID > 0 and newItemID > 0 and slider.ItemID ~= newItemID then
			TOUCH_MODES.MODE = TOUCH_MODES.SLIDE
		else
			slider.ItemID = newItemID
		end
	end
end

---Updates Animations and Events for Details menu
function Details.update()
	if status ~= "END" then
		updateAnimations()
		updateMangaDescriptionMaxHeight()
		updateScrolling()
		updateChaptersList()
		updateContinueChapterNumber()
	end
end

---Draws Details menu
function Details.draw()
	if status ~= "END" then
		local M = oldFade * fade
		local Alpha = 255 * M

		local backgroundColor = WithAlpha(COLOR_BACK, Alpha)
		local textColor = WithAlpha(COLOR_FONT, Alpha)
		local secondTextColor = WithAlpha(COLOR_SUBFONT, Alpha)
		local addMangaButtonColor = WithAlpha(COLOR_SURFACE2, Alpha)
		local removeMangaButtonColor = WithAlpha(COLOR_DANGER, Alpha)
		local continueButtonColor = WithAlpha(COLOR_ACCENT, Alpha)
		local accentColor = WithAlpha(COLOR_ACCENT, Alpha)

		Graphics.fillRect(20, 260, 90, 544, backgroundColor)
		local topOff = getListTopOffset()
		local _, pageCount = getPageBounds()
		local start = math.max(1, math.floor(slider.Y / 80) + 1)
		local shift = (1 - M) * 544
		local y = shift - slider.Y + start * 80 + topOff
		local inLib = Database.check(selectedManga)
		local color = inLib and removeMangaButtonColor or addMangaButtonColor
		local text = inLib and Language[Settings.Language].DETAILS.REMOVE_FROM_LIBRARY or Language[Settings.Language].DETAILS.ADD_TO_LIBRARY
		local btnTextCol = inLib and WithAlpha(COLOR_WHITE, Alpha) or textColor
		UI.roundRect(20, shift + 418, 260, shift + 472, 12, color)
		local triW = ButtonsIcons.Triangle and Graphics.getImageWidth(ButtonsIcons.Triangle.e) or 16
		local libLabel = UI.ellipsize(BONT16, text, 200)
		local libTotalW = triW + 8 + Font.getTextWidth(BONT16, libLabel)
		local libX = math.floor(140 - libTotalW / 2)
		if ButtonsIcons.Triangle then
			Graphics.drawImage(libX, shift + 437, ButtonsIcons.Triangle.e)
		end
		Font.print(BONT16, libX + triW + 8, shift + 434, libLabel, btnTextCol)

		if continueChapterNumber and #chaptersList > 0 then
			local onAccentAlpha = WithAlpha(COLOR_ON_ACCENT, Alpha)
			UI.roundRect(20, shift + 480, 260, shift + 536, 12, continueButtonColor)
			local continueButtonText = Language[Settings.Language].DETAILS.START
			local chapterName
			local dy = 0
			if continueChapterNumber > 0 and chaptersList[continueChapterNumber] and (continueChapterNumber == 1 and Cache.getBookmark(chaptersList[continueChapterNumber]) or continueChapterNumber ~= 1) then
				continueButtonText = Language[Settings.Language].DETAILS.CONTINUE
				dy = -9
				chapterName = chaptersList[continueChapterNumber].Name or ("Episode " .. continueChapterNumber)
			end
			local selW = ButtonsIcons.Select and Graphics.getImageWidth(ButtonsIcons.Select.e) or 28
			local cLabel = UI.ellipsize(BONT16, continueButtonText, 180)
			local cTotalW = selW + 8 + Font.getTextWidth(BONT16, cLabel)
			local cX = math.floor(140 - cTotalW / 2)
			if ButtonsIcons.Select then
				Graphics.drawImage(cX, shift + 501 + dy, ButtonsIcons.Select.e)
			end
			Font.print(BONT16, cX + selW + 8, shift + 498 + dy, cLabel, onAccentAlpha)
			if chapterName then
				local subEp = UI.ellipsize(FONT13, chapterName, 224)
				Font.print(FONT13, math.floor(140 - Font.getTextWidth(FONT13, subEp) / 2), shift + 514, subEp, onAccentAlpha)
			end
		end
		Graphics.fillRect(0, 20, 90, 544, backgroundColor)
		DrawDetailsManga(MANGA_COVER_CENTER_POINT.x, MANGA_COVER_CENTER_POINT.y + 544 * (1 - M), selectedManga, 326 / MANGA_HEIGHT)
		if COLOR_DIVIDER then
			Graphics.fillEmptyRect(MANGA_COVER_CENTER_POINT.x - 109, MANGA_COVER_CENTER_POINT.x + 109, MANGA_COVER_CENTER_POINT.y - 163 + 544 * (1 - M), MANGA_COVER_CENTER_POINT.y + 163 + 544 * (1 - M), WithAlpha(COLOR_DIVIDER, Alpha))
		end
		Graphics.fillRect(260, 955, 90, 95, backgroundColor)
		Graphics.fillRect(260, 955, 95 + topOff, 544, backgroundColor)
		-- selection / touch highlight sits under the row text
		local selectedItem = detailsSelector.getSelected()
		for k, highlighted in ipairs({selectedItem, slider.ItemID}) do
			if highlighted and highlighted ~= 0 then
				local row = k == 1 and highlighted or realToPageRow(highlighted)
				if row > 0 then
					local hy = shift - slider.Y + row * 80 + topOff
					if hy + 80 > 95 + topOff and hy < 544 then
						UI.listHighlight(270, math.max(hy + 3, 95 + topOff), 950, hy + 77, k == 1)
					end
				end
			end
		end
		for n = start, math.min(pageCount, start + 8) do
			if y + 80 > 95 + topOff then
				local i = pageRowToReal(n)
				local ep = chaptersList[i]
				local bookmark = Cache.getBookmark(ep)
				local epProg = Cache.getEpisodeProgress and Cache.getEpisodeProgress(ep) or nil
				local isDownloaded = selectedManga.ParserID ~= "IMPORTED" and ChapterSaver.check(ep)
				local dlInfo = selectedManga.ParserID ~= "IMPORTED" and not isDownloaded and ChapterSaver.is_downloading(ep) or nil
				local chapterName = UI.ellipsize(BONT16, ep.Name or ("Episode " .. i), 540)
				local date = ep.Date
				local watched = bookmark == true or (epProg and epProg.watched)
				local inProgress = epProg and not epProg.watched and (epProg.posMs or 0) > 0

				if inProgress then
					Font.print(BONT16, 290, y + 12, chapterName, textColor)
					local progLabel = FormatDurationMs(epProg.posMs) .. ((epProg.durMs or 0) > 0 and (" / " .. FormatDurationMs(epProg.durMs)) or "")
					local subTxt = progLabel .. (date and ("  ·  " .. date) or "")
					Font.print(FONT16, 290, y + 38, subTxt, accentColor)
					if isDownloaded then
						UI.pill(290 + Font.getTextWidth(FONT16, subTxt) + 10, y + 39, "OFFLINE", WithAlpha(COLOR_SUCCESS, math.floor(45 * M)), WithAlpha(COLOR_SUCCESS, Alpha), FONT13)
					end
					if not dlInfo and (epProg.durMs or 0) > 0 then
						local frac = math.max(0, math.min(1, epProg.posMs / epProg.durMs))
						UI.progress(290, y + 66, 830, 4, frac, WithAlpha(COLOR_SURFACE2, Alpha), accentColor)
					end
				elseif watched then
					Font.print(BONT16, 290, y + 14, chapterName, secondTextColor)
					local subTxt = Language[Settings.Language].DETAILS.DONE .. (date and ("  ·  " .. date) or "")
					Font.print(FONT16, 290, y + 42, subTxt, secondTextColor)
					if isDownloaded then
						UI.pill(290 + Font.getTextWidth(FONT16, subTxt) + 10, y + 43, "OFFLINE", WithAlpha(COLOR_SUCCESS, math.floor(45 * M)), WithAlpha(COLOR_SUCCESS, Alpha), FONT13)
					end
				else
					UI.roundRect(276, y + 23, 282, y + 29, 3, accentColor)
					if date or isDownloaded or dlInfo then
						Font.print(BONT16, 290, y + 14, chapterName, textColor)
						local sx = 290
						if date then
							Font.print(FONT16, sx, y + 42, date, secondTextColor)
							sx = sx + Font.getTextWidth(FONT16, date) + 10
						end
						if isDownloaded then
							UI.pill(sx, y + 43, "OFFLINE", WithAlpha(COLOR_SUCCESS, math.floor(45 * M)), WithAlpha(COLOR_SUCCESS, Alpha), FONT13)
						elseif dlInfo then
							local stLabel = dlInfo.stage == "queued" and (LO().QUEUED or "queued") or (dlInfo.stage == "resolving" and (LO().PREPARING or "preparing…") or nil)
							if stLabel then
								Font.print(FONT13, sx, y + 45, stLabel, accentColor)
							end
						end
					else
						Font.print(BONT16, 290, y + 28, chapterName, textColor)
					end
				end

				-- Inline episode download progress bar
				if dlInfo then
					local frac = dlInfo.progress or 0
					if frac == 0 and dlInfo.page_count and dlInfo.page_count > 0 then
						frac = (dlInfo.page or 0) / dlInfo.page_count
					end
					if dlInfo.stage == "resolving" then
						UI.progressIndeterminate(290, y + 66, 830, 5, WithAlpha(COLOR_SURFACE2, Alpha), accentColor)
					elseif dlInfo.stage == "queued" then
						UI.progress(290, y + 66, 830, 5, 0, WithAlpha(COLOR_SURFACE2, Alpha), accentColor)
					else
						UI.progress(290, y + 66, 830, 5, frac, WithAlpha(COLOR_SURFACE2, Alpha), accentColor)
					end
				end
			end
			y = y + 80
			if y > 544 then
				break
			end
		end
		y = shift - slider.Y + start * 80 + topOff
		for n = start, math.min(pageCount, start + 8) do
			if y + 80 > 95 + topOff then
				local i = pageRowToReal(n)
				if selectedManga.ParserID ~= "IMPORTED" then
					if ChapterSaver.check(chaptersList[i]) then
						if CheckIcon and CheckIcon.e then
							Graphics.drawImage(920 - 14 - 18, y + 40 - 12, CheckIcon.e, WithAlpha(COLOR_SUCCESS, Alpha))
						end
					else
						local dl = ChapterSaver.is_downloading(chaptersList[i])
						if dl then
							if dl.stage == "resolving" then
								UI.spinner(920 - 20, y + 40, 8, accentColor)
							else
								local pct = math.floor(100 * (dl.progress or (dl.page_count and dl.page_count > 0 and (dl.page / dl.page_count) or 0)) + 0.5)
								local txt = pct .. "%"
								local tw = Font.getTextWidth(BONT16, txt)
								Font.print(BONT16, 920 - tw / 2 - 18, y + 29, txt, accentColor)
							end
						else
							Graphics.drawImage(920 - 14 - 18, y + 40 - 12, DownloadIcon.e, secondTextColor)
						end
					end
				end
			end
			y = y + 80
		end
		if status == "START" and #chaptersList == 0 and not ParserManager.check(chaptersList) then
			UI.emptyState(610, 300, Language[Settings.Language].WARNINGS.NO_CHAPTERS, nil, "(￣ω￣)")
			if not is_notification_showed then
				is_notification_showed = true
			end
		end
		local item = detailsSelector.getSelected()
		if item ~= 0 then
			y = shift - slider.Y + item * 80 + topOff
			if y + 80 > 95 + topOff and selectedManga.ParserID ~= "IMPORTED" then
				Graphics.drawImage(929, y + 7, ButtonsIcons.Square.e)
			end
		end
		if isPaginated() then
			local barY = 95 + chaptersMaxHeightOffset
			Graphics.fillRect(260, 955, barY, barY + PAGINATION_H, backgroundColor)
			local onAccentAlpha = WithAlpha(COLOR_ON_ACCENT, Alpha)
			local surf2Alpha = WithAlpha(COLOR_SURFACE2, Alpha)
			for _, c in ipairs(paginationChips()) do
				local bg = c.active and accentColor or surf2Alpha
				local fg = c.active and onAccentAlpha or (c.disabled and WithAlpha(COLOR_SUBFONT, math.floor(Alpha * 0.45)) or textColor)
				UI.roundRect(c.x0, c.y0, c.x1, c.y1, 8, bg)
				local tw = Font.getTextWidth(FONT13, c.label)
				Font.print(FONT13, math.floor((c.x0 + c.x1 - tw) / 2), c.y0 + 7, c.label, fg)
			end
			local pHint = string.format("%d/%d", epPage, getTotalPages())
			Font.print(FONT13, 948 - Font.getTextWidth(FONT13, pHint), barY + 11, pHint, secondTextColor)
			if COLOR_DIVIDER then
				Graphics.fillRect(270, 950, barY + PAGINATION_H - 1, barY + PAGINATION_H, WithAlpha(COLOR_DIVIDER, Alpha))
			end
		end
		if #descriptionWordList > 0 and chaptersMaxHeightOffset > 0 then
			local descriptionLinesCount = is_description_expanded and #descriptionWordList or math.min(2, #descriptionWordList)
			if descriptionLinesCount ~= #descriptionWordList or descriptionLinesCount > 2 then
				Graphics.fillRect(260, 955, 95, 95 + chaptersMaxHeightOffset - LINE_HEIGHT - 10, backgroundColor)
			else
				Graphics.fillRect(260, 955, 95, 95 + chaptersMaxHeightOffset, backgroundColor)
			end
			local descriptionYOffset = 95 - descriptionMaxHeightOffset
			Graphics.fillRect(270, 274, descriptionYOffset + 3, descriptionYOffset + 19, accentColor)
			Font.print(BONT16, 282, descriptionYOffset, Language[Settings.Language].DETAILS.SUMMARY, accentColor)
			descriptionYOffset = descriptionYOffset + LINE_HEIGHT
			for i = 1, #descriptionWordList do
				if descriptionYOffset + LINE_HEIGHT >= 95 then
					local line = descriptionWordList[i]
					local x = 270
					for j = 1, #line do
						Font.print(FONT16, x, descriptionYOffset, line[j].Word, textColor)
						x = x + line.SpaceWidth + line[j].Width
					end
				end
				descriptionYOffset = descriptionYOffset + LINE_HEIGHT
				if descriptionLinesCount ~= #descriptionWordList or descriptionLinesCount > 2 then
					if descriptionYOffset >= 95 + chaptersMaxHeightOffset - LINE_HEIGHT - 10 then
						break
					end
				end
			end
			if descriptionLinesCount ~= #descriptionWordList or descriptionLinesCount > 2 then
				Graphics.fillRect(260, 955, 95 + chaptersMaxHeightOffset - LINE_HEIGHT - 10, 95 + chaptersMaxHeightOffset, backgroundColor)
				if descriptionLinesCount ~= #descriptionWordList then
					Font.print(BONT16, 270, 95 + chaptersMaxHeightOffset - LINE_HEIGHT - 10, Language[Settings.Language].DETAILS.EXPAND, accentColor)
					Graphics.drawImage(math.ceil(270 + Font.getTextWidth(BONT16, Language[Settings.Language].DETAILS.EXPAND) + 8), 95 + chaptersMaxHeightOffset - LINE_HEIGHT - 10, ButtonsIcons.L.e)
				elseif descriptionLinesCount > 2 then
					Font.print(BONT16, 270, 95 + chaptersMaxHeightOffset - LINE_HEIGHT - 10, Language[Settings.Language].DETAILS.SHRINK, accentColor)
					Graphics.drawImage(math.ceil(270 + Font.getTextWidth(BONT16, Language[Settings.Language].DETAILS.SHRINK) + 8), 95 + chaptersMaxHeightOffset - LINE_HEIGHT - 10, ButtonsIcons.L.e)
				end
			end
		end
		Graphics.fillRect(88, 960 - 88 - 88, 0, 90, backgroundColor)
		local mangaNameTickerX = maxMangaNameOffset * math.min(math.max(0, Timer.getTime(mangaNameTickerTimer) - 1500), maxMangaNameTickerTimeMs) / maxMangaNameTickerTimeMs
		Font.print(BONT30, 88 - mangaNameTickerX, 70 * M - 63, selectedManga.Name, textColor)
		-- source and chapter count (the raw URL stays available in the actions menu)
		local parser = GetAnyParserByID(selectedManga.ParserID)
		local subtitle = parser and parser.Name or ""
		if #chaptersList > 0 then
			subtitle = subtitle .. (subtitle ~= "" and "  ·  " or "") .. string.format(LO().N_CHAPTERS or "%d", #chaptersList)
		end
		local trackSummary = Trackers and Trackers.getSummary and Trackers.getSummary(selectedManga)
		if trackSummary then
			subtitle = subtitle .. (subtitle ~= "" and "  ·  " or "") .. trackSummary
		end
		Font.print(FONT16, 88, 70 * M - 22, UI.ellipsize(FONT16, subtitle, 960 - 88 - 88 - 88 - 16), secondTextColor)
		Graphics.fillRect(0, 88, 0, 90, backgroundColor)
		Graphics.drawImage(32, 90 * M - 50 - 12, BackIcon.e, textColor)
		Graphics.fillRect(960 - 88 - 88, 960, 0, 90, backgroundColor)
		if sortIcons[Settings.ChapterSorting] then
			Graphics.drawImage(960 - 88 - 32 - 24, 33, sortIcons[Settings.ChapterSorting].e, textColor)
			Graphics.drawImage(960 - 88 - 32 - 24, 5 - (1 - M) * 32, ButtonsIcons.R.e)
		end
		if is_chapter_list_ready then
			Graphics.drawImage(960 - 32 - 24, 33, menuIcon.e, textColor)
			Graphics.drawImage(960 - 32 - 24 - 12, 5 - (1 - M) * 32, ButtonsIcons.Start.e)
		end
		if COLOR_DIVIDER then
			Graphics.fillRect(0, 960, 89, 90, WithAlpha(COLOR_DIVIDER, Alpha))
		end
		Graphics.fillRect(954, 960, 90, 544, backgroundColor)
		if status == "START" and pageCount > 5 then
			UI.scrollbar(954, 94 + topOff, 538, slider.Y + 15, pageCount * 80, 544 - (94 + topOff))
		end
	end
end

---@return '"START"' | '"WAIT"' | '"END"'
---Gives status of Details menu
function Details.getStatus()
	return status
end

---@return number
---Gives fade
function Details.getFade()
	return fade * oldFade
end

---@return table
---Gives `seletctedManga` loaded in Details menu
function Details.getManga()
	return selectedManga
end

---@return integer|nil index of the highlighted chapter in chapter list order
function Details.getSelectedChapterIndex()
	local id = detailsSelector.getSelected()
	if id == 0 then
		return nil
	end
	local real = pageRowToReal(id)
	return real > 0 and real or nil
end

---Forces "Continue" button & counters to be recalculated (after marking chapters)
function Details.refreshProgress()
	continueChapterNumber = nil
end


---Mihon-like chapter actions (Start button / menu icon)
function Details.actionsMenu()
	if not selectedManga then
		return
	end
	local O = Language[Settings.Language].OTAKIO
	local E = Language[Settings.Language].EXTRA
	local imported = selectedManga.ParserID == "IMPORTED"
	local selectedIndex = Details.getSelectedChapterIndex()
	local items = {}
	if Database.check(selectedManga) then
		items[#items + 1] = {label = O.SET_CATEGORIES, value = "categories"}
	end
	if Trackers and Trackers.linkMenu then
		local trackSub = Trackers.getSummary and Trackers.getSummary(selectedManga) or "Link AniList / MyAnimeList"
		items[#items + 1] = {label = "Track progress", sub = trackSub, value = "track"}
	end
	items[#items + 1] = {label = O.MARK_ALL_READ, value = "allread"}
	items[#items + 1] = {label = O.MARK_ALL_UNREAD, value = "allunread"}
	if selectedIndex and chaptersList[selectedIndex] then
		items[#items + 1] = {label = O.MARK_PREVIOUS_READ, sub = chaptersList[selectedIndex].Name, value = "prevread"}
	end
	if not imported then
		items[#items + 1] = {label = O.DOWNLOAD_NEXT_5, value = "next5"}
		items[#items + 1] = {label = O.DOWNLOAD_UNREAD, value = "unread"}
		items[#items + 1] = {label = E.DownloadAll or "Download all", value = "all"}
		items[#items + 1] = {label = E.CancelAll or "Cancel downloads", value = "cancel"}
		items[#items + 1] = {label = E.RemoveAll or "Remove downloads", value = "remove", danger = true}
		items[#items + 1] = {label = Language[Settings.Language].SETTINGS.ResetCover or "Reset cover", value = "cover"}
	end
	local function download(filter, limit)
		local is_wifi_enabled = Threads.isOnline()
		if not is_wifi_enabled then
			Notifications.pushUnique(Language[Settings.Language].SETTINGS.NoConnection)
			return
		end
		Cache.addManga(selectedManga, chaptersList)
		local n = 0
		for i = 1, #chaptersList do
			local chapter = chaptersList[i]
			if filter(chapter) and not ChapterSaver.is_downloading(chapter) and not ChapterSaver.check(chapter) then
				ChapterSaver.downloadChapter(chapter, true)
				n = n + 1
				if limit and n >= limit then
					break
				end
			end
		end
		Notifications.push(string.format(O.QUEUED_N, n))
	end
	local function isUnread(chapter)
		return Cache.getBookmark(chapter) ~= true
	end
	Dialog.menu(selectedManga.Name, items, function(item)
		local v = item.value
		if v == "categories" then
			CategoryEditor.assign(selectedManga)
		elseif v == "track" then
			if Trackers and Trackers.linkMenu then
				Trackers.linkMenu(selectedManga)
			end
		elseif v == "allread" then
			Cache.markChapters(chaptersList, true)
		elseif v == "allunread" then
			Cache.markChapters(chaptersList, nil)
		elseif v == "prevread" then
			local list = {}
			for i = 1, selectedIndex do
				list[i] = chaptersList[i]
			end
			Cache.markChapters(list, true)
		elseif v == "next5" then
			download(isUnread, 5)
		elseif v == "unread" then
			download(isUnread)
		elseif v == "all" then
			download(function() return true end)
		elseif v == "cancel" then
			ChapterSaver.stopList(chaptersList, true)
		elseif v == "remove" then
			Dialog.confirm(E.RemoveAll or "Remove", selectedManga.Name, function()
				ChapterSaver.stopList(chaptersList, true)
				for i = 1, #chaptersList do
					ChapterSaver.delete(chaptersList[i], true)
				end
			end)
		elseif v == "cover" then
			local key = Cache.getKey(selectedManga)
			for _, name in ipairs({"cover.image", "custom_cover.image"}) do
				local path = "ux0:data/anikio/cache/" .. key .. "/" .. name
				if doesFileExist(path) then
					deleteFile(path)
				end
			end
			selectedManga.ImageDownload = nil
			Notifications.push(Language[Settings.Language].NOTIFICATIONS.COVER_SET_COMPLETED, nil, "success")
		end
		if v == "allread" or v == "allunread" or v == "prevread" then
			Details.refreshProgress()
			ParserManager.recount(selectedManga, chaptersList)
		end
	end)
end
