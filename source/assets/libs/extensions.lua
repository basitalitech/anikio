---Otakio extension manager (Mihon-style).
---  * Repositories publish an index.json (see repo/ folder + tools/gen_repo.py)
---  * Extensions are Lua files installed to ux0:data/anikio/extensions/
---  * Built-in repository ships inside the VPK, so the app works offline/out of the box
---  * Classic NOBORU parsers are listed too and run unchanged
Extensions = {}

-- where a source stops in the PC health check (repo index "issue"), shown in words next to its status
local ISSUES = {blocked = true, list = true, chapters = true, pages = true, images = true}

local EXT_DIR = Config.DATA .. "extensions/"
local MANUAL_SUBDIR = "manual/"
local DB_PATH = Config.DATA .. "extensions.dat"
local REPOS_PATH = Config.DATA .. "repos.dat"

local installed = {} -- id -> metadata
local catalog = {} -- merged list of available extension entries
local catalogById = {}
local catalogPos = {} -- id -> position in `catalog` (merging an index on top of another was a search per entry)
local repos = {} -- user repositories {name, url}
local repoStatus = {} -- url -> "ok" | "error" | "loading"
local jobs = {}
local installing = {}
local currentJob = nil
local refreshing = false
local lastRefresh = 0
local version = 0 -- bumps whenever lists change (screens cache on it)

local co_create, co_resume, co_status, co_yield = coroutine.create, coroutine.resume, coroutine.status, coroutine.yield

---Diagnostics written to ux0:data/anikio/log.txt (kept short) so problems on real
---hardware can be reported without a debug console
local LOG_PATH = Config.DATA .. "log.txt"
local logStarted = false
-- lines wait in memory and reach the card in batches (ExtLogFlush, at most once a second from the main loop): every
-- card write paused the frame it happened in, and start-up wrote several (the first one also rewrote the whole file)
local logBuffer = {}
local logFlushClock = nil

---Writes the waiting log lines now. The first write of a session also keeps only the last 300 lines of the file.
function ExtLogFlush()
	if #logBuffer == 0 then
		return
	end
	local text = table.concat(logBuffer, "\n") .. "\n"
	logBuffer = {}
	if not logStarted then
		logStarted = true
		local kept = {}
		local old = FS.read(LOG_PATH)
		if old then
			for l in old:gmatch("[^\n]+") do
				kept[#kept + 1] = l
			end
		end
		local keep = math.max(0, 300 - select(2, text:gsub("\n", "")))
		local first = math.max(1, #kept - keep + 1)
		FS.write(LOG_PATH, table.concat(kept, "\n", first, #kept) .. (#kept >= first and "\n" or "") .. text)
	else
		FS.append(LOG_PATH, text)
	end
end

---Called every frame: flushes the waiting lines once a second (start-up lines wait until the Library shows)
function ExtLogUpdate()
	if #logBuffer == 0 then
		return
	end
	logFlushClock = logFlushClock or Timer.new()
	if Timer.getTime(logFlushClock) >= 1000 then
		Timer.reset(logFlushClock)
		ExtLogFlush()
	end
end

function ExtLog(msg)
	local line = (Clock and Clock.date and Clock.date("%Y-%m-%d %H:%M:%S") or "") .. "  " .. tostring(msg)
	logBuffer[#logBuffer + 1] = line
	if #logBuffer >= 50 then
		ExtLogFlush()
	end
	if Console then
		Console.write(line)
	end
end

local function L()
	return Language[Settings.Language].OTAKIO
end

local function touch()
	version = version + 1
end

function Extensions.getVersion()
	return version
end

-------------------------------------------------------------------------------
-- persistence
-------------------------------------------------------------------------------

local function saveInstalled()
	-- manual extensions are found again on every start (ux0:data/anikio/extensions/manual/), never stored
	local list = {}
	for id, meta in pairs(installed) do
		if not meta.manual then
			list[id] = meta
		end
	end
	FS.saveTable(DB_PATH, list)
end

local function saveRepos()
	FS.saveTable(REPOS_PATH, repos)
end

-- the built-in entry exists only in builds that bundle a catalog (app0:repo/) or set an official URL
local hasBuiltin = nil
local function builtinAvailable()
	if hasBuiltin == nil then
		hasBuiltin = (Config.OFFICIAL_REPO_URL or "") ~= "" or FS.exists(Config.BUILTIN_REPO .. "index.json")
	end
	return hasBuiltin
end

function Extensions.getRepos()
	local list = {}
	if builtinAvailable() then
		list[1] = {name = "Otakio", url = Config.OFFICIAL_REPO_URL, builtin = true}
	end
	for _, r in ipairs(repos) do
		list[#list + 1] = r
	end
	return list
end

---"user/repo", "github.com/user/repo" or any URL -> the index.json URL the app downloads ("" when empty)
function Extensions.normalizeRepoUrl(url)
	url = (url or ""):gsub("^%s+", ""):gsub("%s+$", "")
	if url == "" then
		return ""
	end
	-- GitHub shorthand: "user/repo" or "github.com/user/repo" -> raw index.json on the main branch
	local owner, name = url:match("^([%w%-_%.]+)/([%w%-_%.]+)/?$")
	if not owner then
		owner, name = url:match("^https?://github%.com/([%w%-_%.]+)/([%w%-_%.]+)/?$")
		if not owner then
			owner, name = url:match("^github%.com/([%w%-_%.]+)/([%w%-_%.]+)/?$")
		end
	end
	if owner and not owner:find("%.") then
		url = "https://raw.githubusercontent.com/" .. owner .. "/" .. name .. "/main/index.json"
	end
	if not url:find("^https?://") then
		url = "https://" .. url
	end
	if not url:find("%.json$") then
		url = url:gsub("/+$", "") .. "/index.json"
	end
	return url
end

---True for the Otakio extension repository (the one the first-run setup offers)
function Extensions.isOfficialRepo(url)
	return Extensions.normalizeRepoUrl(url):lower() == Extensions.normalizeRepoUrl(Config.EXTENSIONS_REPO):lower()
end

function Extensions.addRepo(url)
	url = Extensions.normalizeRepoUrl(url)
	if url == "" then
		return false
	end
	for _, r in ipairs(repos) do
		if r.url == url then
			return false
		end
	end
	repos[#repos + 1] = {name = url:match("^https?://([^/]+)") or url, url = url}
	saveRepos()
	Extensions.refresh(true)
	return true
end

function Extensions.removeRepo(url)
	for i, r in ipairs(repos) do
		if r.url == url then
			table.remove(repos, i)
			saveRepos()
			Extensions.refresh(true)
			return true
		end
	end
	return false
end

---True when the Otakio extension repository is there (bundled in the app or added by the user)
function Extensions.hasOfficialRepo()
	for _, r in ipairs(Extensions.getRepos()) do
		if r.builtin or Extensions.isOfficialRepo(r.url) then
			return true
		end
	end
	return false
end

---Adds the Otakio extension repository (if missing) and installs its recommended sources for the active
---languages; adult ones only when allowed. Used by the first-run setup and by Extensions when it is missing.
function Extensions.installOfficial()
	if not Extensions.addRepo(Config.EXTENSIONS_REPO) then
		Extensions.refresh(true)
	end
	Extensions.installRecommended(function(e)
		return IsExtensionLangEnabled(e.lang, e.langs) and (Settings.NSFW or not e.nsfw)
	end)
end

---@return boolean true when at least one extension repository is configured
function Extensions.hasRepos()
	return #Extensions.getRepos() > 0
end

function Extensions.getRepoStatus(url)
	return repoStatus[url]
end

-------------------------------------------------------------------------------
-- background jobs (coroutines resumed from the main loop)
-------------------------------------------------------------------------------

local function addJob(name, fn)
	jobs[#jobs + 1] = {name = name, co = co_create(fn)}
end

---Runs `fn` as a background job of this queue (a coroutine: network calls wait by yielding)
function Extensions.addJob(name, fn)
	addJob(name, fn)
end

function Extensions.update()
	if not currentJob then
		currentJob = table.remove(jobs, 1)
		if not currentJob then
			return
		end
	end
	local t0 = Diag and Diag.now and Diag.now()
	local ok, err = co_resume(currentJob.co)
	if t0 then
		Diag.slow("extension job " .. tostring(currentJob.name), Diag.now() - t0)
	end
	if not ok then
		ExtLog("job " .. tostring(currentJob.name) .. " crashed: " .. tostring(err))
		if currentJob.name == "install" then
			for id in pairs(installing) do
				installing[id] = nil
			end
		end
	end
	if co_status(currentJob.co) == "dead" then
		currentJob = nil
	end
end

function Extensions.isBusy(name)
	if currentJob and (not name or currentJob.name == name) then
		return true
	end
	for _, j in ipairs(jobs) do
		if not name or j.name == name then
			return true
		end
	end
	return false
end

-------------------------------------------------------------------------------
-- loading installed extensions
-------------------------------------------------------------------------------

-------------------------------------------------------------------------------
-- sandbox: an extension only reads websites and builds manga lists. It gets the app's globals minus everything that
-- touches files, app data or code loading; Settings is read-only; load/loadstring compile into the same sandbox.
-------------------------------------------------------------------------------

local BLOCKED = {
	FS = true, io = true, os = true, dofile = true, loadfile = true, require = true, package = true, debug = true,
	setfenv = true, getfenv = true, rawset = true, collectgarbage = true,
	Cache = true, Database = true, ChapterSaver = true, Backup = true, Import = true, Extensions = true,
	CustomSettings = true, CustomCovers = true, AppUpdate = true, Updates = true, Setup = true,
	RemoveDirectory = true, CopyFile = true, AppTools = true
}

local readOnlySettings = setmetatable({}, {
	__index = function(_, k)
		return Settings[k]
	end,
	__newindex = function()
	end
})

local function sandboxEnv()
	local env = {}
	local function compileHere(chunk, name)
		local f, err
		if type(chunk) == "string" then
			f, err = loadstring(chunk, name)
		else
			f, err = load(chunk, name)
		end
		if f then
			setfenv(f, env)
		end
		return f, err
	end
	env.load, env.loadstring = compileHere, compileHere
	env.Settings = readOnlySettings
	env._G = env
	return setmetatable(env, {
		__index = function(_, k)
			if BLOCKED[k] then
				return nil
			end
			return _G[k]
		end
	})
end

---Compiles and runs an extension file inside its own sandbox
function RunSandboxed(path)
	local data = FS.read(path)
	if not data then
		error("can't read " .. tostring(path))
	end
	-- "-- @api N" in the header: the extension uses engine features this app may not have yet
	local api = tonumber(data:sub(1, 2048):match("%-%-%s*@api%s+(%d+)"))
	if api and api > Config.ENGINE_LEVEL then
		error(string.format("needs a newer Otakio (extension API %d, this app has %d)", api, Config.ENGINE_LEVEL))
	end
	local f, err = loadstring(data, "@" .. path)
	if not f then
		error(err)
	end
	setfenv(f, sandboxEnv())
	return f()
end

---Loads an extension file, tagging every Parser it creates with the extension id
local function loadExtensionFile(id, path)
	CURRENT_EXTENSION_ID = id
	local ok, err = pcall(RunSandboxed, path)
	CURRENT_EXTENSION_ID = nil
	if not ok then
		ExtLog("can't load extension " .. id .. ": " .. tostring(err))
		if installed[id] then
			installed[id].error = tostring(err)
		end
		return false
	end
	if installed[id] then
		installed[id].error = nil
	end
	return true
end

---Header of a hand-installed extension: "-- @id x", "-- @name x", "-- @lang x", "-- @version n", "-- @nsfw true"
local function readHeader(data)
	local h = {}
	for line in data:sub(1, 2048):gmatch("[^\n]+") do
		local k, v = line:match("^%-%-%s*@(%w+)%s+(.-)%s*$")
		if k then
			h[k] = v
		elseif not line:match("^%s*%-%-") and not line:match("^%s*$") then
			break
		end
	end
	return h
end

---A multi-language extension's languages from its index entry ("langs": ["en", "es"]); nil when absent or invalid
local function validLangs(list)
	if type(list) ~= "table" then
		return nil
	end
	local out = {}
	for _, l in ipairs(list) do
		if type(l) == "string" and l:match("^[%w%-]+$") then
			out[#out + 1] = l
		end
	end
	return #out > 0 and out or nil
end

---Extensions the user copied by hand to ux0:data/anikio/extensions/manual/ (optional; any repository-free .lua with
---the header above). They load like installed ones, are labelled "Manual" and are never updated by the app.
local function loadManual()
	local dir = EXT_DIR .. MANUAL_SUBDIR
	for _, f in ipairs(FS.list(dir)) do
		if not f.directory and f.name:find("%.lua$") then
			local data = FS.read(dir .. f.name) or ""
			local h = readHeader(data)
			local id = h.id or ("manual." .. f.name:gsub("%.lua$", ""):gsub("[^%w]", ""):lower())
			if not installed[id] then
				installed[id] = {
					id = id,
					name = h.name or f.name:gsub("%.lua$", ""),
					lang = h.lang or "all",
					version = tonumber(h.version) or 0,
					nsfw = h.nsfw == "true",
					engine = "native",
					origin = "manual",
					compat = "full",
					repo = "Manual",
					manual = true,
					file = MANUAL_SUBDIR .. f.name,
					date = Clock.now()
				}
				loadExtensionFile(id, dir .. f.name)
				ExtLog("manual extension " .. id .. " (" .. f.name .. ")")
			end
		end
	end
end

-- engine patches (defined below, after the download helpers)
local loadPatches, syncPatches

function Extensions.loadInstalled()
	FS.mkdir(EXT_DIR)
	installed = FS.loadTable(DB_PATH) or {}
	repos = FS.loadTable(REPOS_PATH) or {}
	-- before any extension: their parsers are built from the (patched) engines
	loadPatches()
	for id, meta in pairs(installed) do
		local path = EXT_DIR .. meta.file
		if FS.exists(path) then
			loadExtensionFile(id, path)
		else
			installed[id] = nil
		end
	end
	loadManual()
	touch()
end

function Extensions.getInstalled()
	return installed
end

function Extensions.isInstalled(id)
	return installed[id] ~= nil
end

function Extensions.countInstalled()
	local n = 0
	for _ in pairs(installed) do
		n = n + 1
	end
	return n
end

-------------------------------------------------------------------------------
-- repositories
-------------------------------------------------------------------------------

-- repositories whose index was downloaded in the last refresh (an installed extension missing from one of them
-- was removed from the repository; offline, nothing is known)
local onlineRepos = {}

local function mergeIndex(index, repo, base)
	if type(index) ~= "table" or type(index.extensions) ~= "table" then
		return 0
	end
	if (index.minEngine or 1) > Config.ENGINE_LEVEL then
		Notifications.pushUnique(string.format(L().REPO_NEEDS_UPDATE, repo.name))
	end
	local n, newer = 0, 0
	local canYield = coroutine.running() ~= nil
	for k, e in ipairs(index.extensions) do
		if canYield and k % 20 == 0 then
			co_yield(false) -- 50 entries per step took ~100-140 ms on the Vita (startup hitches): 20 stay near 50 ms
		end
		if type(e) == "table" and (tonumber(e.api) or 1) > Config.ENGINE_LEVEL then
			newer = newer + 1 -- made for a newer Otakio: not offered here
		elseif type(e) == "table" and e.id and e.name and (e.file or e.url) then
			local source = e.url or (base .. e.file)
			local entry = {
				id = e.id,
				name = e.name,
				lang = e.lang or "all",
				langs = validLangs(e.langs),
				version = tonumber(e.version) or 1,
				nsfw = e.nsfw and true or false,
				engine = e.engine,
				baseUrl = e.baseUrl,
				source = source,
				origin = e.origin,
				compat = e.compat or "full",
				relay = e.relay and true or nil,
				health = e.health,
				issue = ISSUES[e.issue] and e.issue or nil,
				movedTo = type(e.movedTo) == "string" and e.movedTo:match("^https?://[^/?#]+$") or nil,
				checked = e.checked,
				recommended = e.recommended == true or nil,
				sha256 = type(e.sha256) == "string" and e.sha256 or nil,
				repo = repo.name,
				repoUrl = repo.url
			}
			local old = catalogById[e.id]
			if not old or entry.version > old.version then
				local pos = old and catalogPos[e.id]
				if pos and catalog[pos] == old then
					catalog[pos] = entry
				else
					catalog[#catalog + 1] = entry
					catalogPos[e.id] = #catalog
				end
				catalogById[e.id] = entry
			end
			n = n + 1
		end
	end
	if newer > 0 then
		ExtLog(repo.name .. ": " .. newer .. " extensions need a newer Otakio")
		Notifications.pushUnique(string.format(L().REPO_NEEDS_UPDATE, repo.name))
	end
	return n
end

local function validIndex(index)
	return type(index) == "table" and type(index.extensions) == "table"
end

---Mihon/Tachiyomi repositories (index.min.json) list Android APKs. Otakio can't run those,
---but every source whose site has a Lua equivalent in the catalog is compatible.
---Returns the extension list of a Mihon index in either format:
---  v1 (index.min.json): [{pkg, sources = [{baseUrl}]}]
---  v2 (index.json):     {extensionList = {extensions = [{packageName, sources = [{homeUrl}]}]}}
local function mihonExtensions(index)
	if type(index) ~= "table" then
		return nil
	end
	if type(index[1]) == "table" and index[1].pkg ~= nil and type(index[1].sources) == "table" then
		return index
	end
	local list = type(index.extensionList) == "table" and index.extensionList.extensions
	if type(list) == "table" and type(list[1]) == "table" and type(list[1].sources) == "table" then
		return list
	end
end

local function isMihonIndex(index)
	return mihonExtensions(index) ~= nil
end

local function hostOf(url)
	return ((url or ""):lower():gsub("^%a+://", ""):gsub("^www%.", ""):match("^[^/]+") or "")
end

---@return integer compatible, integer total
local function matchMihonIndex(index, repo)
	local byHost = {}
	for _, e in ipairs(catalog) do
		if e.baseUrl and e.baseUrl ~= "" and e.compat ~= "broken" then
			byHost[hostOf(e.baseUrl)] = byHost[hostOf(e.baseUrl)] or e
		end
	end
	local total, matched = 0, 0
	for _, ext in ipairs(mihonExtensions(index) or {}) do
		for _, src in ipairs(type(ext.sources) == "table" and ext.sources or {}) do
			total = total + 1
			local e = byHost[hostOf(src.baseUrl or src.homeUrl)]
			if e then
				matched = matched + 1
				e.alsoIn = e.alsoIn or {}
				e.alsoIn[repo.name] = true
			end
		end
	end
	return matched, total
end

-- the last index of each repository, kept on the card: at start-up a recent one is used instead of downloading it
-- again (the official index changes once a day; the Extensions tab and a manual refresh always download)
local INDEX_CACHE = "ux0:data/anikio/repocache/"

local function indexCachePath(url)
	return INDEX_CACHE .. (url:gsub("^%a+://", ""):gsub("[^%w%.%-]", "_")) .. ".json"
end

---Returns the index and whether it is an old copy kept on the card (no network: `offline`, or the download failed)
local function fetchIndex(url, maxAge, offline)
	local path = indexCachePath(url)
	local body, stale
	if offline then
		body, stale = FS.read(path) or "", true
		if body == "" then
			return nil
		end
		ExtLog("repo " .. url .. ": offline, using the copy on the card")
	elseif maxAge then
		local stamp = tonumber(FS.read(path .. ".time") or "")
		if stamp and Clock.now() - stamp >= 0 and Clock.now() - stamp < maxAge then
			body = FS.read(path)
			if body and body ~= "" then
				ExtLog("repo " .. url .. ": cached copy (" .. math.floor((Clock.now() - stamp) / 60) .. " min old)")
			end
		end
	end
	if not body or body == "" then
		body = Http.get(url)
		if type(body) == "string" and body ~= "" then
			if not FS.exists(INDEX_CACHE) then
				FS.mkdir(INDEX_CACHE)
			end
			FS.write(path, body)
			FS.write(path .. ".time", tostring(Clock.now()))
		else
			-- no network (or the site is down): an old copy beats an empty catalog
			body, stale = FS.read(path) or "", true
			if body ~= "" then
				ExtLog("repo " .. url .. ": download failed, using the copy on the card")
			end
		end
	end
	if body == "" then
		ExtLog("repo " .. url .. ": empty response")
		return nil
	end
	local index = Json.decode(body, 1500)
	if not validIndex(index) and not isMihonIndex(index) then
		ExtLog("repo " .. url .. ": not a valid index (" .. body:sub(1, 60):gsub("%c", " ") .. ")")
		return nil
	end
	return index, stale
end

---Reloads all repository indexes. `force` ignores the 10 minute cache.
-- NOBORU parsers whose site API is gone, replaced by an Otakio native extension
local REPLACED_BY = {
	["noboru.mangadex"] = "otakio.mangadex",
	["noboru.mangadexdif"] = "otakio.mangadex",
	["noboru.mangakakalot"] = "otakio.mangakakalot",
	["noboru.mangasee"] = "otakio.weebcentral",
	["noboru.myhentaigalleryen"] = "otakio.myhentaigallery",
	["noboru.heavenmangaesp"] = "otakio.heavenmanga",
	["noboru.inmangaspa"] = "otakio.inmanga",
	["noboru.vercomicspornoesp"] = "otakio.vercomicsporno",
	["kei.es.mhscans"] = "otakio.mhscans",
	["kei.en.keroscans"] = "otakio.keroscans",
	["kei.es.mangatv"] = "otakio.mangatv"
}

local function migrateReplaced()
	for old, new in pairs(REPLACED_BY) do
		if installed[old] and catalogById[new] then
			ExtLog("replacing " .. old .. " with " .. new)
			Extensions.uninstall(old)
			if not installed[new] then
				Extensions.install(catalogById[new])
			end
		end
	end
end

local refreshAgain = false

---Reloads every repository index. `force` skips the 10 minute guard; `maxAge` (seconds) lets a recent copy of an index
---on the card stand in for the download (start-up)
function Extensions.refresh(force, maxAge)
	if refreshing then
		-- a repository was added while a refresh runs: do another pass when this one ends
		refreshAgain = refreshAgain or force
		return
	end
	if not force and lastRefresh > 0 and Clock.now() - lastRefresh < 600 then
		return
	end
	refreshing = true
	addJob("refresh", function()
		local refreshClock = Timer.new()
		local ok, err = pcall(function()
		local newCatalog, newById = {}, {}
		catalog, catalogById, catalogPos = newCatalog, newById, {}
		onlineRepos = {}
		local first = Extensions.getRepos()[1]
		local official = first and first.builtin and first or nil
		-- 1. the copy bundled in the VPK (test builds) is the baseline (works offline)
		if official then
			local data = FS.read(Config.BUILTIN_REPO .. "index.json")
			co_yield(false)
			local builtin = data and Json.decode(data, 1500)
			if validIndex(builtin) then
				local n = mergeIndex(builtin, official, Config.BUILTIN_REPO)
				repoStatus[official.url] = "offline"
				ExtLog("built-in repo: " .. n .. " extensions")
			else
				repoStatus[official.url] = "error"
				ExtLog("built-in repo unreadable (" .. tostring(data and #data or "missing") .. " bytes)")
			end
		end
		co_yield(false)
		local online = Threads.isOnline()
		-- 2. official repo online: only adds newer versions on top of the built-in copy
		if official and official.url ~= "" then
			local index, stale = fetchIndex(official.url, maxAge, not online)
			if index then
				mergeIndex(index, official, (official.url:gsub("[^/]+$", "")))
				-- an old copy can't tell which extensions were removed since (Extensions.isRemoved)
				repoStatus[official.url] = stale and "offline" or "ok"
				onlineRepos[official.name] = not stale or nil
			end
		end
		co_yield(false)
		-- 3. user repositories
		for _, repo in ipairs(repos) do
			repoStatus[repo.url] = "loading"
			local index, stale = fetchIndex(repo.url, maxAge, not online)
			if index and isMihonIndex(index) then
				local matched, total = matchMihonIndex(index, repo)
				repoStatus[repo.url] = "mihon:" .. matched .. "/" .. total
				if type(index.name) == "string" and repo.name ~= index.name then
					repo.name = index.name
					saveRepos()
				end
				ExtLog("Mihon repo " .. repo.url .. ": " .. matched .. "/" .. total .. " sources have a Lua equivalent")
			elseif index then
				if not stale and Extensions.isOfficialRepo(repo.url) then
					syncPatches(index.patches, (repo.url:gsub("[^/]+$", "")))
				end
				mergeIndex(index, repo, (repo.url:gsub("[^/]+$", "")))
				repoStatus[repo.url] = stale and "offline" or "ok"
				onlineRepos[repo.name] = not stale or nil
				if index.name and repo.name ~= index.name then
					repo.name = index.name
					saveRepos()
				end
			else
				repoStatus[repo.url] = "error"
			end
			co_yield(false)
		end
		migrateReplaced()
		-- sites the daily check found at a new address: requests follow them without a new extension version
		-- (offline only the bundled copy is known: the moves kept from last time stay)
		if SourcePrefs and SourcePrefs.setMoves and next(onlineRepos) then
			local moves = {}
			for _, e in ipairs(catalog) do
				if e.movedTo and e.baseUrl then
					moves[e.baseUrl] = e.movedTo
				end
			end
			SourcePrefs.setMoves(moves)
		end
		table.sort(catalog, function(a, b)
			if a.lang ~= b.lang then
				return a.lang < b.lang
			end
			return a.name:lower() < b.name:lower()
		end)
		lastRefresh = Clock.now()
		local updates = Extensions.countUpdates()
		if updates > 0 then
			Notifications.pushUnique(string.format(L().EXT_UPDATES_AVAILABLE, updates))
			if Settings.AutoUpdateExtensions then
				Extensions.updateAll()
			end
		end
		end)
		if not ok then
			ExtLog("refresh failed: " .. tostring(err))
		else
			ExtLog("extension catalog: " .. #catalog .. " entries in " .. math.floor(Timer.getTime(refreshClock)) .. " ms")
		end
		Timer.destroy(refreshClock)
		refreshing = false
		touch()
		if refreshAgain then
			refreshAgain = false
			Extensions.refresh(true)
		end
	end)
end

function Extensions.isRefreshing()
	return refreshing
end

function Extensions.getCatalog()
	return catalog
end

function Extensions.getEntry(id)
	return catalogById[id]
end

---Installed extension that its repository no longer lists (closed site, removed upstream, opt-out).
---It keeps working; the Extensions screen labels it so the user can uninstall it.
function Extensions.isRemoved(id)
	local meta = installed[id]
	return meta ~= nil and not meta.manual and catalogById[id] == nil and meta.repo ~= nil and onlineRepos[meta.repo] == true
end

function Extensions.hasUpdate(id)
	local meta, entry = installed[id], catalogById[id]
	return meta ~= nil and not meta.manual and entry ~= nil and entry.version > (meta.version or 0)
end

function Extensions.countUpdates()
	local n = 0
	for id in pairs(installed) do
		if Extensions.hasUpdate(id) then
			n = n + 1
		end
	end
	return n
end

-------------------------------------------------------------------------------
-- install / update / uninstall
-------------------------------------------------------------------------------

function Extensions.isInstalling(id)
	return installing[id] == true
end

---True while anything is being installed, refreshed or queued (the app update waits for it)
function Extensions.isWorking()
	return refreshing or Extensions.isBusy() or next(installing) ~= nil
end

local function disableParsersOf(id)
	DisableParsersOfExtension(id)
end

local function downloadTo(source, dest)
	if source:find("^app0:") then
		return FS.copy(source, dest)
	end
	local key = {}
	FS.delete(dest)
	Threads.insertTask(key, {Type = "FileDownload", Link = source, Path = dest})
	while Threads.check(key) do
		co_yield(false)
	end
	return FS.exists(dest)
end

local function validate(path)
	local data = FS.read(path) or ""
	if #data < 20 then
		return false
	end
	if not (data:find("Parser:new", 1, true) or data:find("Engines%.")) then
		return false
	end
	return load(data) ~= nil
end

-------------------------------------------------------------------------------
-- engine patches: fixes for the theme engines (engines*.lua) that the official catalog publishes in its index.json
-- ("patches"), so a site theme that changes its pages can be fixed for every source built on it without a new app
-- version. A patch is a Lua file run in the extension sandbox that replaces or wraps Engines.* functions. Only the
-- official repository can publish them, each needs its sha256, `minApp`/`maxApp` limit it to the app versions it was
-- written for (the next release carries the fix itself), and one the catalog stops listing is removed.
-------------------------------------------------------------------------------

local PATCH_DIR = Config.DATA .. "patches/"
local PATCH_DB = Config.DATA .. "patches.dat"
local patches = {} -- id -> {id, version, file, sha256, minApp, maxApp}
local pristine = nil -- Engines as the app shipped it (patches always apply on top of this)

---"1.1.5" <= "1.1.10"
local function versionLE(a, b)
	local pa, pb = {}, {}
	for n in tostring(a):gmatch("%d+") do
		pa[#pa + 1] = tonumber(n)
	end
	for n in tostring(b):gmatch("%d+") do
		pb[#pb + 1] = tonumber(n)
	end
	for i = 1, math.max(#pa, #pb) do
		local x, y = pa[i] or 0, pb[i] or 0
		if x ~= y then
			return x < y
		end
	end
	return true
end

local function patchFits(p)
	return (type(p.minApp) ~= "string" or versionLE(p.minApp, Config.VERSION_NAME))
		and (type(p.maxApp) ~= "string" or versionLE(Config.VERSION_NAME, p.maxApp))
end

---Puts Engines (and the tables in it, like Engines.util) back as the app shipped them
local function resetEngines()
	if not pristine then
		pristine = {}
		for k, v in pairs(Engines) do
			local copy = nil
			if type(v) == "table" then
				copy = {}
				for k2, v2 in pairs(v) do
					copy[k2] = v2
				end
			end
			pristine[k] = {value = v, copy = copy}
		end
		return
	end
	for k in pairs(Engines) do
		if not pristine[k] then
			Engines[k] = nil
		end
	end
	for k, saved in pairs(pristine) do
		if saved.copy then
			for k2 in pairs(saved.value) do
				if saved.copy[k2] == nil then
					saved.value[k2] = nil
				end
			end
			for k2, v2 in pairs(saved.copy) do
				saved.value[k2] = v2
			end
		end
		Engines[k] = saved.value
	end
end

local function applyPatches()
	resetEngines()
	local ids = {}
	for id, p in pairs(patches) do
		if patchFits(p) then
			ids[#ids + 1] = id
		end
	end
	table.sort(ids)
	for _, id in ipairs(ids) do
		local ok, err = pcall(RunSandboxed, PATCH_DIR .. patches[id].file)
		ExtLog(ok and ("engine patch " .. id .. " v" .. patches[id].version) or ("engine patch " .. id .. " failed: " .. tostring(err)))
	end
end

function loadPatches()
	patches = FS.loadTable(PATCH_DB) or {}
	local any = false
	for id, p in pairs(patches) do
		if type(p) ~= "table" or type(p.file) ~= "string" or not FS.exists(PATCH_DIR .. p.file) then
			patches[id] = nil
		else
			any = true
		end
	end
	if any then
		applyPatches()
	end
end

---Parsers already built keep the engine functions they were made with: build every installed extension again
local function reloadInstalled()
	for id, meta in pairs(installed) do
		disableParsersOf(id)
		loadExtensionFile(id, EXT_DIR .. meta.file)
		co_yield(false)
	end
end

---Brings the patches in line with the official index (`list`, its "patches"; `base` the index's folder). Runs in the
---refresh job.
function syncPatches(list, base)
	local wanted, changed = {}, false
	for _, e in ipairs(type(list) == "table" and list or {}) do
		if type(e) == "table" and type(e.id) == "string" and e.id:match("^[%w%._%-]+$") and type(e.file) == "string"
			and e.file:match("^[%w%._%-/]+%.lua$") and not e.file:find("..", 1, true) and type(e.sha256) == "string"
			and (tonumber(e.api) or 1) <= Config.ENGINE_LEVEL and patchFits(e) then
			wanted[e.id] = true
			local have, version, sha = patches[e.id], tonumber(e.version) or 1, e.sha256:lower()
			if not have or have.version ~= version or have.sha256 ~= sha then
				if not FS.exists(PATCH_DIR) then
					FS.mkdir(PATCH_DIR)
				end
				local file = e.id .. ".lua"
				local tmp = PATCH_DIR .. file .. ".part"
				if downloadTo(base .. e.file, tmp) and Sha256(FS.read(tmp) or "") == sha then
					FS.delete(PATCH_DIR .. file)
					FS.copy(tmp, PATCH_DIR .. file)
					patches[e.id] = {id = e.id, version = version, file = file, sha256 = sha, minApp = e.minApp, maxApp = e.maxApp}
					changed = true
				else
					ExtLog("engine patch " .. e.id .. ": download failed or sha256 mismatch")
				end
				FS.delete(tmp)
			end
		end
	end
	for id, p in pairs(patches) do
		if not wanted[id] then
			FS.delete(PATCH_DIR .. p.file)
			patches[id] = nil
			changed = true
			ExtLog("engine patch " .. id .. " withdrawn")
		end
	end
	if changed then
		FS.saveTable(PATCH_DB, patches)
		applyPatches()
		reloadInstalled()
	end
end

---@param entry table catalog entry
function Extensions.install(entry)
	if not entry or installing[entry.id] then
		return
	end
	installing[entry.id] = true
	touch()
	addJob("install", function()
		local file = entry.id:gsub("[^%w%._%-]", "_") .. ".lua"
		local tmp = EXT_DIR .. file .. ".part"
		local ok = downloadTo(entry.source, tmp)
		local valid = ok and validate(tmp)
		if not ok then
			ExtLog("install " .. entry.id .. ": download failed from " .. tostring(entry.source))
		elseif not valid then
			ExtLog("install " .. entry.id .. ": invalid file (" .. tostring(#(FS.read(tmp) or "")) .. " bytes) from " .. tostring(entry.source))
		elseif entry.sha256 then
			-- the repository index pins the file's hash: a changed or corrupted download is never loaded
			local got = Sha256(FS.read(tmp) or "")
			if got ~= entry.sha256:lower() then
				valid = false
				ExtLog("install " .. entry.id .. ": sha256 mismatch (expected " .. entry.sha256 .. ", got " .. got .. ")")
			end
		end
		if ok and valid then
			local dest = EXT_DIR .. file
			local wasInstalled = installed[entry.id] ~= nil
			if wasInstalled then
				disableParsersOf(entry.id)
			end
			FS.delete(dest)
			FS.copy(tmp, dest)
			FS.delete(tmp)
			installed[entry.id] = {
				id = entry.id,
				name = entry.name,
				lang = entry.lang,
				version = entry.version,
				nsfw = entry.nsfw,
				engine = entry.engine,
				relay = entry.relay,
				origin = entry.origin,
				compat = entry.compat,
				health = entry.health,
				issue = entry.issue,
				repo = entry.repo,
				file = file,
				date = Clock.now()
			}
			loadExtensionFile(entry.id, dest)
			saveInstalled()
			ExtLog("installed " .. entry.id .. " v" .. tostring(entry.version))
			Notifications.push(string.format(wasInstalled and L().EXT_UPDATED or L().EXT_INSTALLED, entry.name))
		else
			FS.delete(tmp)
			Notifications.push(string.format(L().EXT_INSTALL_FAILED, entry.name))
		end
		installing[entry.id] = nil
		touch()
	end)
end

function Extensions.uninstall(id)
	local meta = installed[id]
	if not meta then
		return
	end
	disableParsersOf(id)
	FS.delete(EXT_DIR .. meta.file)
	installed[id] = nil
	saveInstalled()
	touch()
	Notifications.push(string.format(L().EXT_UNINSTALLED, meta.name))
end

---Queues the install of every recommended extension that `accept(entry)` allows (first-run setup).
---Runs as a job after any pending refresh, so the catalog is loaded by then.
function Extensions.installRecommended(accept)
	local function run()
		-- a repository added while a refresh was running gets a second refresh pass, queued after this job:
		-- go behind it, or the catalog would not have the new repository yet
		if refreshing or refreshAgain then
			addJob("recommended", run)
			return
		end
		local n, found, have = 0, false, 0
		for _, e in ipairs(catalog) do
			if e.recommended then
				found = true
				if not accept or accept(e) then
					if installed[e.id] or installing[e.id] then
						-- installed, or already queued (the option picked twice)
						have = have + 1
					else
						Extensions.install(e)
						n = n + 1
					end
				end
			end
		end
		if n > 0 then
			Notifications.push(string.format(L().RECOMMENDED_QUEUED, n))
		elseif not found then
			-- the repository could not be read (no connection): it stays added, Repositories offers this again
			Notifications.push(L().RECOMMENDED_NONE)
		elseif have > 0 then
			Notifications.push(L().RECOMMENDED_ALL_INSTALLED)
		else
			Notifications.push(L().RECOMMENDED_NONE_LANG)
		end
	end
	addJob("recommended", run)
	touch()
end

function Extensions.updateAll()
	for id in pairs(installed) do
		if Extensions.hasUpdate(id) then
			Extensions.install(catalogById[id])
		end
	end
end

---Imports parsers from a NOBORU installation (ux0:data/noboru/parsers) as local extensions
function Extensions.importNoboruParsers()
	local dir = "ux0:data/noboru/parsers/"
	local count = 0
	for _, f in ipairs(FS.list(dir)) do
		if not f.directory and f.name:find("%.lua$") then
			local id = "noboru.local." .. f.name:gsub("%.lua$", ""):gsub("[^%w]", ""):lower()
			local file = id .. ".lua"
			if FS.copy(dir .. f.name, EXT_DIR .. file) then
				installed[id] = {id = id, name = f.name:gsub("%.lua$", ""), lang = "all", version = 0, engine = "noboru", origin = "noboru", compat = "full", repo = "Lua", file = file, date = Clock.now()}
				loadExtensionFile(id, EXT_DIR .. file)
				count = count + 1
			end
		end
	end
	saveInstalled()
	touch()
	return count
end
