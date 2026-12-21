---Local Video Library Importer (ux0:data/anikio/import/ & uma0:data/anikio/import/).
---Discovers .mp4/.mkv/.m4v/.ts/.webm/.m3u8 videos, matches sidecar .srt/.vtt/.ass subtitles,
---sorts episodes naturally (Ep 02 before Ep 10), and launches directly into VideoPlayer.
Import = {}

local listDirectory = System and System.listDirectory or function() return {} end
local doesDirExist = System and System.doesDirExist or function() return false end

local rootPath = "ux0:data/anikio/import/"
local currentPath = rootPath
local directoryList

local VIDEO_EXT = { mp4 = true, mkv = true, m4v = true, ts = true, webm = true, m3u8 = true }
local SUB_EXT = { srt = true, vtt = true, ass = true, ssa = true }

local function padNumber(n)
	n = n:gsub("^0+", "")
	return #n < 20 and (string.rep("0", 20 - #n) .. n) or n
end

function Import.naturalLess(a, b)
	local ka = tostring(a or ""):lower():gsub("%d+", padNumber)
	local kb = tostring(b or ""):lower():gsub("%d+", padNumber)
	if ka ~= kb then
		return ka < kb
	end
	return tostring(a or "") < tostring(b or "")
end

function Import.getExtension(name)
	return tostring(name or ""):lower():match("%.([a-z0-9]+)$")
end

function Import.isVideoFile(name)
	local ext = Import.getExtension(name)
	return ext ~= nil and VIDEO_EXT[ext] == true
end

function Import.isSubtitleFile(name)
	local ext = Import.getExtension(name)
	return ext ~= nil and SUB_EXT[ext] == true
end

---Lightweight check (no disk reads) whether a video file has any matching sidecar subtitle in `dirEntries`
function Import.hasSidecarSubtitles(videoName, dirEntries)
	local base = tostring(videoName or ""):match("^(.*)%..-$") or tostring(videoName or "")
	local baseLow = base:lower()
	for i = 1, #(dirEntries or {}) do
		local f = dirEntries[i]
		if f and not f.directory and Import.isSubtitleFile(f.name) then
			local low = f.name:lower()
			local ext = Import.getExtension(f.name)
			if low == baseLow .. "." .. ext or low:sub(1, #baseLow + 1) == baseLow .. "." then
				return true
			end
		end
	end
	return false
end

local function normalizePath(p)
	return (p:gsub("^ux0:data/anikio/import/uma0:data/anikio/import/", "uma0:data/anikio/import/"))
end

local function ensureTrailingSlash(p)
	if p == "" or p:sub(-1) == "/" then
		return p
	end
	return p .. "/"
end

local function readSubtitleFile(fullPath)
	if FS and FS.read then
		local ok, content = pcall(FS.read, fullPath)
		if ok and type(content) == "string" and content ~= "" then
			return content
		end
	end
	return nil
end

---Matches sidecar subtitle files (.srt/.vtt/.ass/.ssa) sharing the video's base filename.
---Supports exact matches (`Ep01.vtt`) and language-tagged matches (`Ep01.en.srt`, `Ep01.English.vtt`).
function Import.findSidecarSubtitles(dirPath, videoName, dirEntries)
	dirPath = ensureTrailingSlash(dirPath)
	local base = tostring(videoName or ""):match("^(.*)%..-$") or tostring(videoName or "")
	local baseLow = base:lower()
	local entries = dirEntries or listDirectory(dirPath) or {}
	local subs = {}
	for i = 1, #entries do
		local f = entries[i]
		if f and not f.directory and Import.isSubtitleFile(f.name) then
			local low = f.name:lower()
			local ext = Import.getExtension(f.name)
			local matched, tag = false, nil
			if low == baseLow .. "." .. ext then
				matched = true
				tag = "Default"
			elseif low:sub(1, #baseLow + 1) == baseLow .. "." then
				local mid = f.name:sub(#base + 2, #f.name - #ext - 1)
				if mid and mid ~= "" then
					matched = true
					tag = mid
				end
			end
			if matched then
				local fullSubPath = dirPath .. f.name
				local text = readSubtitleFile(fullSubPath)
				subs[#subs + 1] = {
					label = tag or ext:upper(),
					lang = (tag and tag ~= "Default") and tag or "",
					format = ext,
					path = fullSubPath,
					text = text
				}
			end
		end
	end
	table.sort(subs, function(a, b)
		return Import.naturalLess(a.label, b.label)
	end)
	return subs
end

---Builds a naturally sorted list of playable episode entries from all video files in `dirPath`.
function Import.buildEpisodeList(dirPath, dirEntries, seriesName, mangaObj)
	dirPath = ensureTrailingSlash(dirPath)
	local entries = dirEntries or listDirectory(dirPath) or {}
	local videos = {}
	for i = 1, #entries do
		local f = entries[i]
		if f and not f.directory and Import.isVideoFile(f.name) then
			videos[#videos + 1] = f
		end
	end
	table.sort(videos, function(a, b)
		return Import.naturalLess(a.name, b.name)
	end)

	local folderTitle = seriesName or dirPath:match("([^/]+)/$") or "Local Video"
	local anime = mangaObj or {
		Name = folderTitle,
		Link = "local:" .. dirPath,
		ImageLink = "",
		ParserID = "IMPORTED",
		Location = dirPath:find("^uma0:") and "uma0" or "ux0"
	}

	local episodes = {}
	for i, vf in ipairs(videos) do
		local fullPath = dirPath .. vf.name
		local ext = Import.getExtension(vf.name) or "mp4"
		local title = vf.name:match("^(.*)%..-$") or vf.name
		local subs = Import.findSidecarSubtitles(dirPath, vf.name, entries)
		episodes[i] = {
			Name = title,
			Link = fullPath,
			Path = fullPath,
			EpisodeNumber = i,
			Manga = anime,
			Streams = {
				{
					url = fullPath,
					format = (ext == "m3u8") and "hls" or ext,
					server = "Local",
					quality = "Local",
					subtitles = subs
				}
			}
		}
	end
	return episodes
end

---Resets cached directory listing (useful after changing folder or adding files).
function Import.invalidate()
	directoryList = nil
end

---@return table
---Gives folder & video list of opened directory.
---Table elements: {`name`: string, `directory`: boolean, `active`: boolean, `size`: number}
function Import.listDir()
	local realNow = normalizePath(currentPath)
	if realNow:find("^uma0:") and not doesDirExist("uma0:") then
		currentPath = rootPath
		directoryList = nil
		if Notifications and Notifications.push then
			Notifications.push("External storage (uma0:) unmounted")
		end
	end
	if directoryList == nil then
		local realDir = normalizePath(currentPath)
		local list = listDirectory(realDir) or {}
		local dirs, files = {}, {}
		for i = 1, #list do
			local file = list[i]
			file.active = file.directory or Import.isVideoFile(file.name)
			if not file.directory and file.active then
				file.hasSubs = Import.hasSidecarSubtitles(file.name, list)
				file.ext = (Import.getExtension(file.name) or ""):upper()
			end
			if file.directory then
				dirs[#dirs + 1] = file
			else
				files[#files + 1] = file
			end
		end
		table.sort(dirs, function(a, b) return Import.naturalLess(a.name, b.name) end)
		table.sort(files, function(a, b)
			if a.active ~= b.active then
				return a.active
			end
			return Import.naturalLess(a.name, b.name)
		end)

		local newList = {}
		for i = 1, #dirs do newList[#newList + 1] = dirs[i] end
		for i = 1, #files do newList[#newList + 1] = files[i] end

		if currentPath ~= rootPath then
			table.insert(newList, 1, {
				name = "...",
				directory = true,
				active = true,
				size = 0
			})
		elseif doesDirExist("uma0:") then
			table.insert(newList, 1, {
				name = "uma0:data/anikio/import",
				directory = true,
				active = false,
				size = 0
			})
		end
		directoryList = newList
	end
	return directoryList
end

---@param item table
---Opens `item` directory or plays local video file in VideoPlayer (with sibling episodes & sidecar subs).
function Import.go(item)
	if not item then
		return
	end
	if item.name == "..." and currentPath ~= rootPath then
		Import.back()
	elseif item.directory then
		currentPath = currentPath .. item.name .. "/"
		directoryList = nil
	elseif Import.isVideoFile(item.name) then
		local realDir = normalizePath(currentPath)
		if realDir:find("^uma0:") and not doesDirExist("uma0:") then
			currentPath = rootPath
			directoryList = nil
			if Notifications and Notifications.push then
				Notifications.push("External storage (uma0:) unmounted")
			end
			return
		end
		local entries = listDirectory(realDir) or {}
		local episodes = Import.buildEpisodeList(realDir, entries)
		local selectedIdx = 1
		local targetPath = ensureTrailingSlash(realDir) .. item.name
		for i, ep in ipairs(episodes) do
			if ep.Path == targetPath then
				selectedIdx = i
				break
			end
		end
		if #episodes > 0 and VideoPlayer and VideoPlayer.load then
			VideoPlayer.load(episodes, selectedIdx, {
				streams = episodes[selectedIdx].Streams
			})
			AppMode = PLAYER
		end
	end
end

---@param item table
---@return boolean
---Gives `true` if selected `item` is importable
function Import.canImport(item)
	return item and item.name ~= "..." and item.active == true
end

---@param item table
---@return string
---Returns fullpath of given item
function Import.getPath(item)
	return item and (normalizePath(currentPath) .. item.name)
end

---@return string
---Folder shown in the Import header
function Import.getCurrentPathLabel()
	return normalizePath(currentPath)
end

---@return boolean
---True when the current folder has nothing that can be played or imported
function Import.isEmpty()
	for _, item in ipairs(Import.listDir()) do
		if item.active and item.name ~= "..." then
			return false
		end
	end
	return true
end

---Go parent directory of current directory if it is possible
function Import.back()
	if currentPath ~= rootPath then
		if currentPath == "ux0:data/anikio/import/uma0:data/anikio/import/" then
			currentPath = "ux0:data/anikio/import/"
		else
			currentPath = currentPath:match("(.*/).-/$") or rootPath
		end
		directoryList = nil
	end
end

---@return boolean
---Says does current directory has accessible parent directory
function Import.canBack()
	return currentPath ~= rootPath
end
