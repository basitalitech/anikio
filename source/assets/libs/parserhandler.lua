--[[
ParserManager is a pack of functions needed to work with
async functions related to parsers, it will help you to
get all available info from parsers, from manga List to
List of links to images of their chapter pages
]]
ParserManager = {}

---Progress of the library refresh (shown in the Library/Updates headers)
LibraryRefresh = {}

local order = {}

local currentTask = nil
local trash = {}
local uniques = {}

local doesFileExist = System.doesFileExist

---Cancels the network request the job's coroutine is waiting for (and nothing else)
local function cancelJobRequest(task)
	local key = task and task.Update and Http.pendingFor(task.Update)
	if key then
		Threads.remove(key)
	end
end

local function hasForegroundWaiting()
	for i = 1, #order do
		if order[i].Type ~= "Skip" and not order[i].Background and not order[i].Deferrable then
			return true
		end
	end
	return false
end

---Updates ParserManager functions
function ParserManager.update()
	if #order == 0 and not currentTask then
		return
	end
	-- a background job (source health check) gives way as soon as the user asks for something; a deferrable one (a
	-- global search's source) goes back to the end of the queue and starts over later
	if currentTask and (currentTask.Background or currentTask.Deferrable) and hasForegroundWaiting() then
		cancelJobRequest(currentTask)
		if currentTask.Deferrable then
			local t = currentTask.Table
			for k = #t, 1, -1 do
				t[k] = nil
			end
			t.NoPages = nil
			currentTask.Update = nil
			order[#order + 1] = currentTask
		else
			uniques[currentTask.Table] = nil
		end
		currentTask = nil
	end
	if not currentTask then
		currentTask = table.remove(order, 1)
		if currentTask.Type == "Skip" then
			currentTask = nil
		else
			currentTask.Update = coroutine.create(currentTask.F)
		end
	else
		if coroutine.status(currentTask.Update) == "dead" then
			if currentTask.Type ~= "UpdateParsers" and currentTask.Type ~= "UpdateCounters" then
				currentTask.Table.Done = true
			end
			if currentTask.Parser and not currentTask.Failed then
				SourceStatus.record(currentTask.Parser, #currentTask.Table > 0)
			end
			uniques[currentTask.Table] = nil
			currentTask = nil
		else
			-- requests made by background jobs wait behind everything the user is looking at; deferrable ones behind what
			-- the user asked for directly
			Threads.defaultPriority = currentTask.Background and Threads.BACKGROUND or (currentTask.Deferrable and Threads.NORMAL) or nil
			local t0 = Diag and Diag.now and Diag.now()
			local _, isSafeToleave = coroutine.resume(currentTask.Update)
			if t0 then
				Diag.slow("parser " .. tostring(currentTask.Type) .. (currentTask.Parser and (" " .. tostring(currentTask.Parser.ID)) or ""), Diag.now() - t0)
			end
			Threads.defaultPriority = nil
			if currentTask.Stop then
				cancelJobRequest(currentTask)
				uniques[currentTask.Table] = nil
				currentTask = nil
			end
			if not _ then
				Console.error(isSafeToleave)
				if currentTask and currentTask.Parser and not currentTask.Failed then
					currentTask.Failed = true
					SourceStatus.record(currentTask.Parser, false)
				end
			end
		end
	end
end

---@param mode string | "Popular" | "Latest" | "Search"
---@param parser Parser
---@param i number
---@param Table table
---@param data string | nil
---@param tag_data string | table | nil
---Puts all manga on `i` page in `mode` to `Table`
---
---`data` is search string works only if `mode` == "Search"
---`tag_data` is search string works only if `mode` == "Search"
function ParserManager.getMangaListAsync(mode, parser, i, Table, data, tag_data)
	if not parser or uniques[Table] then
		return
	end
	Console.write("Task created")
	if mode == "Search" then
		data = data:gsub("%%", "%%%%25"):gsub("!", "%%%%21"):gsub("#", "%%%%23"):gsub("%$", "%%%%24"):gsub("&", "%%%%26"):gsub("'", "%%%%27"):gsub("%(", "%%%%28"):gsub("%)", "%%%%29"):gsub("%*", "%%%%2A"):gsub("%+", "%%%%2B"):gsub(",", "%%%%2C"):gsub("%.", "%%%%2E"):gsub("/", "%%%%2F"):gsub(" ", "%+")
	end
	local T = {
		Type = "MangaList",
		F = function()
			if mode == "Popular" then
				local fn = parser.getPopularAnime or parser.getPopularManga
				if fn then
					fn(parser, i, Table)
				else
					Console.write(parser.Name .. " doesn't support getPopularAnime/getPopularManga", COLOR_GRAY)
				end
			elseif mode == "Latest" then
				local fn = parser.getLatestAnime or parser.getLatestManga
				if fn then
					fn(parser, i, Table)
				else
					Console.write(parser.Name .. " doesn't support getLatestAnime/getLatestManga", COLOR_GRAY)
				end
			elseif mode == "Alphabet" then
				if parser.getAZManga then
					parser:getAZManga(i, Table)
				else
					Console.write(parser.Name .. " doesn't support getAZManga function", COLOR_GRAY)
				end
			elseif mode == "ByLetter" then
				if parser.getLetterManga then
					parser:getLetterManga(i, Table, CatalogModes.getLetter())
				else
					Console.write(parser.Name .. " doesn't support getLetterManga function", COLOR_GRAY)
				end
			elseif mode == "ByTag" then
				if parser.getTagManga then
					parser:getTagManga(i, Table, CatalogModes.getTag())
				else
					Console.write(parser.Name .. " doesn't support getTagManga function", COLOR_GRAY)
				end
			elseif mode == "Search" then
				local fn = parser.searchAnime or parser.searchManga
				if fn then
					fn(parser, data, i, Table, tag_data)
				else
					Console.write(parser.Name .. " doesn't support searchAnime/searchManga", COLOR_GRAY)
				end
			end
		end,
		Table = Table,
		-- the first page of the main listings tells whether the source works (an empty search doesn't)
		Parser = (i == 1 and (mode == "Popular" or mode == "Latest")) and parser or nil
	}
	order[#order + 1] = T
	uniques[Table] = T
end


---@return boolean true while any source request is queued or running
function ParserManager.isBusy()
	return #order > 0 or currentTask ~= nil
end

---@param manga table
---@param Table table
---@param Insert boolean
---Puts all chapters info from `manga` to `Table`, `insert` is priority (`true` for high or `false` for low)
---
---Chapter info table is a list of `{Name: string, Link: string, Manga: table}` values
function ParserManager.getChaptersAsync(manga, Table, Insert)
	local parser = GetParserByID(manga.ParserID)
	if not parser or uniques[Table] then
		return
	end
	local T = {
		Type = "Chapters",
		F = function()
			local fn = parser.getEpisodes or parser.getChapters
			if fn then
				fn(parser, manga, Table)
			end
		end,
		Table = Table,
		Parser = parser
	}
	if Insert then
		table.insert(order, 1, T)
	else
		order[#order + 1] = T
	end
	uniques[Table] = T
end


---@param chapter table
---@param Table table
---@param insert boolean
---Puts all helpful for parser links to `Table`
function ParserManager.prepareChapter(chapter, Table, insert)
	local parser = GetParserByID(chapter.Manga.ParserID)
	if not parser or uniques[Table] then
		return
	end
	local T = {
		Type = "PrepareChapter",
		F = function()
			parser:prepareChapter(chapter, Table)
			-- some sites list pages they don't host yet (empty image urls): drop them so the reader never requests ""
			local n = 0
			for i = 1, #Table do
				local e = Table[i]
				local link = type(e) == "table" and e.Link or e
				if link ~= "" then
					n = n + 1
					Table[n] = e
				end
			end
			for i = #Table, n + 1, -1 do
				Table[i] = nil
			end
		end,
		Table = Table,
		Parser = parser
	}
	if insert then
		table.insert(order, 1, T)
	else
		order[#order + 1] = T
	end
	uniques[Table] = T
end


---@param parserID string
---@param Link string
---@param Table table
---@param insert boolean
---Parses `Link` from prepareChapter function to image link of the page
function ParserManager.loadPageImage(parserID, Link, Table, insert)
	local parser = GetParserByID(parserID)
	if not parser or uniques[Table] then
		return
	end
	local T = {
		Type = "getPageImage",
		F = function()
			parser:loadChapterPage(Link, Table)
			coroutine.yield(true)
			local foo = insert and Threads.insertTask or Threads.addTask
			foo(
				Table,
				{
					Type = "ImageDownload",
					Link = Table.Link,
					Table = Table,
					Index = "Image"
				}
			)
		end,
		Table = Table
	}
	if insert then
		table.insert(order, 1, T)
	else
		order[#order + 1] = T
	end
	uniques[Table] = T
end


---@param parserID string
---@param Link string
---@param Table table
---Parses `Link` from prepareChapter function to image link of the page
function ParserManager.getPageImage(parserID, Link, Table)
	local parser = GetParserByID(parserID)
	if not parser or uniques[Table] then
		return
	end
	local T = {
		Type = "getPageImage",
		F = function()
			parser:loadChapterPage(Link, Table)
		end,
		Table = Table
	}
	table.insert(order, 1, T)
	uniques[Table] = T
end


function ParserManager.updateCounters()
	if uniques["UpdateCounters"] then
		return
	end
	local T = {
		Type = "UpdateCounters",
		F = function()
			local list = Database.getAll()
			local is_wifi_enabled = Threads.isOnline()
			if is_wifi_enabled then
				for j = 1, #list do
					local v = list[j]
					local oldName = v.Name
					Cache.addManga(v)
					local parser = GetParserByID(v.ParserID)
					LibraryRefresh.current, LibraryRefresh.total, LibraryRefresh.name = j, #list, v.Name
					if parser then
						local oldChapters = Cache.loadChapters(v, true)
						local chapters = {}
						local epFn = parser.getEpisodes or parser.getChapters
						local ok, err = pcall(epFn, parser, v, chapters)
						if not ok then
							Console.error(err)
							chapters = {}
						end
						if #chapters > 0 then
							Updates.registerRefresh(v, oldChapters, chapters)
							Cache.saveChapters(v, chapters)
							Cache.loadBookmarks(v)
							v.Counter = #chapters
							local Latest = Cache.getLatestBookmark(v)
							for i = 1, #chapters do
								local key = chapters[i].Link:gsub("%p", "")
								if key == Latest then
									if Cache.getBookmark(chapters[i]) == true then
										v.Counter = #chapters - i
									else
										v.Counter = #chapters - i + 1
									end
									break
								end
							end
						else
							v.Counter = 0
						end
					elseif v.ParserID == "IMPORTED" then
						local chapters = Cache.loadChapters(v, true)
						if #chapters > 0 then
							Cache.loadBookmarks(v)
							v.Counter = #chapters
							local Latest = Cache.getLatestBookmark(v)
							for i = 1, #chapters do
								local key = chapters[i].Link:gsub("%p", "")
								if key == Latest then
									if Cache.getBookmark(chapters[i]) == true then
										v.Counter = #chapters - i
									else
										v.Counter = #chapters - i + 1
									end
									break
								end
							end
						else
							v.Counter = 0
						end
					end
					if oldName ~= v.Name then
						v.PrintName = nil
					end
				end
				Database.save()
				LibraryRefresh.current = nil
			else
				for j = 1, #list do
					local v = list[j]
					local chapters = Cache.loadChapters(v, true)
					if #chapters > 0 then
						Cache.loadBookmarks(v)
						v.Counter = #chapters
						local Latest = Cache.getLatestBookmark(v)
						for i = 1, #chapters do
							local key = chapters[i].Link:gsub("%p", "")
							if key == Latest then
								if Cache.getBookmark(chapters[i]) == true then
									v.Counter = #chapters - i
								else
									v.Counter = #chapters - i + 1
								end
								break
							end
						end
					else
						v.Counter = 0
					end
				end
			end
			Database.touch()
			local fresh = Updates.getUnseen()
			if fresh > 0 then
				Notifications.push(string.format(Language[Settings.Language].OTAKIO.NEW_CHAPTERS_FOUND, fresh))
			else
				Notifications.push(Language[Settings.Language].NOTIFICATIONS.REFRESH_COMPLETED)
			end
		end,
		Table = "UpdateCounters"
	}
	table.insert(order, 1, T)
	uniques["UpdateCounters"] = T
end

---@param Table table
---@return boolean
---Checks if task for `Table` is running or in order
function ParserManager.check(Table)
	return uniques[Table] ~= nil
end

---@param Table table
---Removes task for `Table` from is running or order list
function ParserManager.remove(Table)
	if uniques[Table] then
		if uniques[Table] == currentTask then
			currentTask.Table = trash
			currentTask.Stop = true
			cancelJobRequest(currentTask)
		else
			uniques[Table].Type = "Skip"
		end
		uniques[Table] = nil
	end
end

---Marks the job filling `Table` as background work (lowest network priority, yields to user requests)
---A job that steps aside (back to the end of the queue) whenever the user asks for something else: the sources of a
---global search, so opening one of its results doesn't wait for every other source's search
function ParserManager.setDeferrable(Table)
	if uniques[Table] then
		uniques[Table].Deferrable = true
	end
end

function ParserManager.setBackground(Table)
	if uniques[Table] then
		uniques[Table].Background = true
	end
end

---Clears ParserManager tasks
function ParserManager.clear()
	order = {}
	uniques = {}
	if currentTask then
		currentTask.Stop = true
		Network.stopCurrentDownload()
	end
end


---Recomputes the unread counter of `manga` from a chapter list (after marking chapters)
function ParserManager.recount(manga, chapters)
	local unread = 0
	for i = 1, #chapters do
		if Cache.getBookmark(chapters[i]) ~= true then
			unread = unread + 1
		end
	end
	manga.Counter = unread
	local libManga = Database.getByKey(Database.getKey(manga))
	if libManga then
		libManga.Counter = unread
		Database.save()
	end
end


---Resolves playable video streams for an anime episode in a background coroutine.
---Populates `Table` with Vita-sorted stream entries `{url, quality, format, server, headers, subtitles}`.
function ParserManager.getEpisodeStreams(episode, Table, insert)
	local parser = episode and episode.Manga and GetParserByID(episode.Manga.ParserID)
	if not parser or uniques[Table] then
		return
	end
	local T = {
		Type = "EpisodeStreams",
		F = function()
			local raw = {}
			if parser.getEpisodeStreams then
				parser:getEpisodeStreams(episode, raw)
			elseif episode.Streams then
				for i = 1, #episode.Streams do
					raw[i] = episode.Streams[i]
				end
			end
			local resolved = {}
			for _, item in ipairs(raw) do
				if type(item) == "table" and item.embed then
					local extracted = Extractors.extract(item.embed, {
						server = item.server,
						headers = item.headers,
						maxHeight = Config.MAX_VIDEO_HEIGHT or 720
					})
					for _, s in ipairs(extracted) do
						resolved[#resolved + 1] = s
					end
				else
					resolved[#resolved + 1] = item
				end
			end
			local maxH = (Settings and Settings.MaxVideoHeight) or (Config and Config.MAX_VIDEO_HEIGHT) or 720
			local sorted = Extractors.sortStreams(resolved, maxH)
			-- Expand HLS master playlists into explicit Vita-safe variants (<= maxH H.264) when Http is available
			local finalList = {}
			for _, s in ipairs(sorted) do
				local expanded = false
				if s.format == "hls" and Http and Http.get and HLS and HLS.parseMaster then
					local okBody, body = pcall(Http.get, s.url, s.headers)
					if okBody and type(body) == "string" and HLS.isMaster(body) then
						local master = HLS.parseMaster(body, s.url)
						local safeUnderCap, safeAny = {}, {}
						for _, v in ipairs(master.variants) do
							if v.vitaSafe ~= false then
								local entry = {
									url = v.url,
									quality = v.name or (v.height > 0 and (v.height .. "p") or s.quality),
									height = v.height,
									format = "hls",
									server = s.server,
									subOrDub = s.subOrDub,
									headers = s.headers,
									subtitles = s.subtitles,
									durationMs = s.durationMs
								}
								safeAny[#safeAny + 1] = entry
								if (v.height or 0) <= maxH then
									safeUnderCap[#safeUnderCap + 1] = entry
								end
							end
						end
						-- Drop >720p variants when at least one <=720p variant exists (avoids Vita CDRAM black screen)
						local chosen = #safeUnderCap > 0 and safeUnderCap or safeAny
						for _, entry in ipairs(chosen) do
							finalList[#finalList + 1] = entry
						end
						expanded = (#chosen > 0)
					elseif okBody and type(body) == "string" and HLS.parseMedia then
						-- Media playlist: compute total duration from #EXTINF tags as a reliable hint for VideoPlayer
						local media = HLS.parseMedia(body, s.url)
						if media and media.durationMs and media.durationMs > 0 and (not s.durationMs or s.durationMs <= 0) then
							s.durationMs = media.durationMs
						end
					end
				end
				if not expanded then
					finalList[#finalList + 1] = s
				end
			end
			-- Filter out >maxH direct streams too if <=maxH alternatives exist
			local capped = {}
			for _, s in ipairs(finalList) do
				if (s.height or 0) == 0 or s.height <= maxH then
					capped[#capped + 1] = s
				end
			end
			finalList = Extractors.sortStreams(#capped > 0 and capped or finalList, maxH)
			for i = 1, #finalList do
				Table[i] = finalList[i]
			end
		end,
		Table = Table,
		Parser = parser
	}
	if insert then
		table.insert(order, 1, T)
	else
		order[#order + 1] = T
	end
	uniques[Table] = T
end
