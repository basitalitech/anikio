---Anikio Watch-Progress Trackers (Phase 6):
---  * AniList (GraphQL API v2 via POST JSON + Bearer token)
---  * MyAnimeList (API v2 via REST + OAuth2 Bearer token & optional refresh token)
---Supports Vita-friendly token-file import (ux0:data/anikio/anilist_token.txt & mal_token.txt),
---on-screen keyboard entry, anime title search & linking from Details, automatic episode sync
---at >=85% watched in VideoPlayer, offline retry queue, and safe link-only Backup/Restore.
Trackers = {}

local DATA_DIR = (Config and Config.DATA) or "ux0:data/anikio/"
local DATA_PATH = DATA_DIR .. "trackers.dat"
local AL_TOKEN_FILE = DATA_DIR .. "anilist_token.txt"
local MAL_TOKEN_FILE = DATA_DIR .. "mal_token.txt"

local ANILIST_API = "https://graphql.anilist.co"
local MAL_API = "https://api.myanimelist.net/v2"
local MAL_TOKEN_URL = "https://myanimelist.net/v1/oauth2/token"

local state = {
	autoSync = true,
	accounts = {},
	links = {},
	pending = {}
}

local function trim(s)
	return (tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

local function animeKeyOf(anime)
	if not anime then
		return nil
	end
	if Database and Database.getKey then
		return Database.getKey(anime)
	end
	if anime.ParserID and anime.Link then
		return (anime.ParserID .. anime.Link):gsub("%p", "")
	end
	return tostring(anime.Name or "")
end

local function log(msg)
	if ExtLog then
		pcall(ExtLog, "trackers: " .. tostring(msg))
	end
end

local function notify(msg, duration)
	if Notifications and Notifications.push then
		Notifications.push(msg, duration or 3500)
	end
end

local function runBg(name, fn)
	if Extensions and Extensions.addJob then
		Extensions.addJob(name, fn)
	else
		local co = coroutine.create(fn)
		coroutine.resume(co)
	end
end

local function isOnline()
	if Threads and Threads.isOnline then
		local ok, online = pcall(Threads.isOnline)
		if ok then
			return online == true
		end
	end
	return true
end

-------------------------------------------------------------------------------
-- Persistence & Backup Helpers (links only; tokens are never exported to backups)
-------------------------------------------------------------------------------

function Trackers.save()
	if FS and FS.saveTable then
		FS.saveTable(DATA_PATH, state)
	end
end

function Trackers.load()
	if FS and FS.loadTable then
		local loaded = FS.loadTable(DATA_PATH)
		if type(loaded) == "table" then
			state.autoSync = loaded.autoSync ~= false
			state.accounts = type(loaded.accounts) == "table" and loaded.accounts or {}
			state.links = type(loaded.links) == "table" and loaded.links or {}
			state.pending = type(loaded.pending) == "table" and loaded.pending or {}
		end
	end
end

function Trackers.reset()
	state = { autoSync = true, accounts = {}, links = {}, pending = {} }
end

function Trackers.getAccount(service)
	return state.accounts and state.accounts[service] or nil
end

function Trackers.setAccount(service, acc)
	state.accounts[service] = acc
	Trackers.save()
end

function Trackers.isConnected(service)
	local acc = Trackers.getAccount(service)
	return type(acc) == "table" and type(acc.token) == "string" and acc.token ~= ""
end

function Trackers.isAutoSync()
	return state.autoSync ~= false
end

function Trackers.setAutoSync(v)
	state.autoSync = v == true
	Trackers.save()
end

function Trackers.getPending()
	return state.pending
end

function Trackers.connectedSummary()
	local names = {}
	if Trackers.isConnected("anilist") then
		names[#names + 1] = "AniList"
	end
	if Trackers.isConnected("mal") then
		names[#names + 1] = "MAL"
	end
	if #names == 0 then
		return "Not connected"
	end
	return table.concat(names, ", ")
end

---Exports only anime->tracker links for Backup.create (never includes OAuth tokens).
function Trackers.exportLinks()
	local out = {}
	for k, v in pairs(state.links or {}) do
		if type(v) == "table" then
			local entry = {}
			for svc, rec in pairs(v) do
				if type(rec) == "table" and rec.mediaId then
					entry[svc] = {
						mediaId = rec.mediaId,
						title = rec.title,
						totalEpisodes = rec.totalEpisodes,
						progress = rec.progress,
						status = rec.status,
						score = rec.score
					}
				end
			end
			if next(entry) ~= nil then
				out[k] = entry
			end
		end
	end
	return out
end

---Merges tracker links from a restored backup without overwriting existing accounts.
function Trackers.importLinks(links)
	if type(links) ~= "table" then
		return
	end
	for k, v in pairs(links) do
		if type(v) == "table" then
			state.links[k] = state.links[k] or {}
			for svc, rec in pairs(v) do
				if type(rec) == "table" and rec.mediaId and not state.links[k][svc] then
					state.links[k][svc] = {
						mediaId = rec.mediaId,
						title = rec.title,
						totalEpisodes = rec.totalEpisodes,
						progress = rec.progress or 0,
						status = rec.status,
						score = rec.score
					}
				end
			end
		end
	end
	Trackers.save()
end

-------------------------------------------------------------------------------
-- Episode Number Parsing & Status Resolution
-------------------------------------------------------------------------------

---Extracts a positive integer episode number from an Anikio episode table.
---@param episode table
---@return integer|nil
function Trackers.parseEpisodeNumber(episode)
	if type(episode) ~= "table" then
		return nil
	end
	if type(episode.EpisodeNumber) == "number" and episode.EpisodeNumber > 0 then
		return math.floor(episode.EpisodeNumber)
	end
	local name = tostring(episode.Name or "")
	if name == "" then
		return nil
	end
	-- S02E05 / S1E12
	local sEp = name:match("[Ss]%d+%s*[Ee][Pp]?%.?%s*(%d+)")
	if sEp then
		return tonumber(sEp)
	end
	-- Episode 12 / Ep. 04 / Ep 7 / E03
	local ep = name:match("[Ee][Pp][Ii][Ss][Oo][Dd][Ee]%s*#?%s*(%d+)")
		or name:match("[Ee][Pp]%.?%s*#?%s*(%d+)")
		or name:match("%f[%w][Ee](%d+)%f[%W]")
		or name:match("#(%d+)")
		or name:match("OVA%s*(%d+)")
	if ep then
		return tonumber(ep)
	end
	-- Trailing or standalone number (avoid matching years like 2024 or resolutions like 720p/1080p)
	local cleaned = name:gsub("%d%d%d%d?[pP]", ""):gsub("[%(%[]%d%d%d%d[%)%]]", "")
	local num = cleaned:match("(%d+)%s*$") or cleaned:match("(%d+)")
	if num then
		local n = tonumber(num)
		if n and n > 0 and n < 5000 then
			return n
		end
	end
	return nil
end

---Computes target list status for a service given watched progress & total episode count.
function Trackers.resolveStatus(progress, totalEpisodes, currentStatus, service)
	local isComplete = type(totalEpisodes) == "number" and totalEpisodes > 0 and progress >= totalEpisodes
	if service == "mal" then
		if isComplete then
			return "completed"
		end
		return (currentStatus == "completed" and "completed") or "watching"
	end
	-- AniList
	if isComplete then
		return "COMPLETED"
	end
	if currentStatus == "REPEATING" then
		return "REPEATING"
	end
	return "CURRENT"
end

-------------------------------------------------------------------------------
-- AniList GraphQL Provider
-------------------------------------------------------------------------------

local function anilistGraphql(token, query, variables)
	if not (Http and Http.request and Json and Json.decode) then
		return nil, "Http/Json unavailable"
	end
	local headers = {
		["Accept"] = "application/json"
	}
	if token and token ~= "" then
		headers["Authorization"] = "Bearer " .. token
	end
	local body, resp = Http.request({
		url = ANILIST_API,
		method = "POST",
		contentType = "json",
		headers = headers,
		body = {
			query = query,
			variables = variables or {}
		}
	})
	if type(body) ~= "string" or body == "" then
		return nil, "Empty response from AniList"
	end
	local ok, decoded = pcall(Json.decode, body, 2000)
	if not ok or type(decoded) ~= "table" then
		return nil, "Invalid JSON from AniList"
	end
	if type(decoded.errors) == "table" and decoded.errors[1] then
		return nil, tostring(decoded.errors[1].message or "AniList GraphQL error")
	end
	if resp and resp.status and resp.status >= 400 then
		return nil, "AniList HTTP " .. tostring(resp.status)
	end
	return decoded.data, nil
end

function Trackers.verifyAniList(token)
	local data, err = anilistGraphql(token, "query { Viewer { id name } }", {})
	if not data or type(data.Viewer) ~= "table" then
		return nil, err or "Failed to verify AniList token"
	end
	return {
		userId = data.Viewer.id,
		username = tostring(data.Viewer.name or "AniList User")
	}, nil
end

function Trackers.searchAniList(query)
	local acc = Trackers.getAccount("anilist")
	local gql = [[
query ($search: String) {
  Page(page: 1, perPage: 10) {
    media(search: $search, type: ANIME) {
      id
      episodes
      seasonYear
      status
      title { romaji english }
    }
  }
}]]
	local data, err = anilistGraphql(acc and acc.token or nil, gql, { search = tostring(query or "") })
	if not data or type(data.Page) ~= "table" or type(data.Page.media) ~= "table" then
		return {}, err
	end
	local out = {}
	for _, m in ipairs(data.Page.media) do
		local t = m.title or {}
		out[#out + 1] = {
			service = "anilist",
			mediaId = tonumber(m.id),
			title = tostring(t.english or t.romaji or "Unknown"),
			altTitle = t.romaji and t.english and t.romaji ~= t.english and t.romaji or nil,
			totalEpisodes = tonumber(m.episodes) or 0,
			year = tonumber(m.seasonYear) or nil,
			airStatus = tostring(m.status or "")
		}
	end
	return out, nil
end

function Trackers.syncAniList(mediaId, progress, status, score)
	local acc = Trackers.getAccount("anilist")
	if not acc or not acc.token or acc.token == "" then
		return false, "AniList not connected"
	end
	local gql = [[
mutation ($mediaId: Int, $progress: Int, $status: MediaListStatus, $scoreRaw: Int) {
  SaveMediaListEntry(mediaId: $mediaId, progress: $progress, status: $status, scoreRaw: $scoreRaw) {
    id
    status
    progress
    score(format: POINT_100)
  }
}]]
	local vars = {
		mediaId = tonumber(mediaId),
		progress = math.max(0, math.floor(tonumber(progress) or 0)),
		status = status or "CURRENT"
	}
	if type(score) == "number" and score > 0 then
		vars.scoreRaw = math.min(100, math.floor(score))
	end
	local data, err = anilistGraphql(acc.token, gql, vars)
	if not data or type(data.SaveMediaListEntry) ~= "table" then
		return false, err or "AniList sync failed"
	end
	return true, data.SaveMediaListEntry
end

-------------------------------------------------------------------------------
-- MyAnimeList API v2 Provider
-------------------------------------------------------------------------------

function Trackers.refreshMalToken()
	local acc = Trackers.getAccount("mal")
	if not acc or not acc.refreshToken or acc.refreshToken == "" or not acc.clientId or acc.clientId == "" then
		return false, "No MAL refresh token configured"
	end
	if not (Http and Http.request and Json and Json.decode) then
		return false, "Http/Json unavailable"
	end
	local body, resp = Http.request({
		url = MAL_TOKEN_URL,
		method = "POST",
		contentType = "form",
		headers = { ["Accept"] = "application/json" },
		body = {
			client_id = acc.clientId,
			grant_type = "refresh_token",
			refresh_token = acc.refreshToken
		}
	})
	local ok, decoded = pcall(Json.decode, body or "", 1000)
	if not ok or type(decoded) ~= "table" or not decoded.access_token then
		return false, "MAL token refresh failed" .. (resp and resp.status and (" (HTTP " .. resp.status .. ")") or "")
	end
	acc.token = decoded.access_token
	if decoded.refresh_token then
		acc.refreshToken = decoded.refresh_token
	end
	if decoded.expires_in and Clock and Clock.now then
		acc.expiresAt = Clock.now() + tonumber(decoded.expires_in)
	end
	Trackers.setAccount("mal", acc)
	return true
end

local function malRequest(method, path, formBody)
	if not (Http and Http.request and Json and Json.decode) then
		return nil, "Http/Json unavailable"
	end
	local acc = Trackers.getAccount("mal")
	if not acc or not acc.token or acc.token == "" then
		return nil, "MyAnimeList not connected"
	end
	if (method == "PATCH" or method == "PUT") and not PATCH_METHOD and not PUT_METHOD then
		return nil, "Engine rebuild required for MAL PATCH/PUT updates"
	end
	local function send()
		local opts = {
			url = MAL_API .. path,
			method = method,
			headers = {
				["Authorization"] = "Bearer " .. acc.token,
				["Accept"] = "application/json"
			}
		}
		if formBody then
			opts.body = formBody
			opts.contentType = "form"
		end
		return Http.request(opts)
	end
	local body, resp = send()
	if resp and resp.status == 401 and acc.refreshToken and acc.refreshToken ~= "" then
		if Trackers.refreshMalToken() then
			acc = Trackers.getAccount("mal")
			body, resp = send()
		end
	end
	if resp and resp.status and resp.status >= 400 then
		return nil, "MAL HTTP " .. tostring(resp.status)
	end
	if type(body) ~= "string" or body == "" then
		return nil, "Empty response from MAL"
	end
	local ok, decoded = pcall(Json.decode, body, 2000)
	if not ok or type(decoded) ~= "table" then
		return nil, "Invalid JSON from MAL"
	end
	if decoded.error then
		return nil, tostring(decoded.message or decoded.error)
	end
	return decoded, nil
end

function Trackers.verifyMal(token)
	if not (Http and Http.request and Json and Json.decode) then
		return nil, "Http/Json unavailable"
	end
	local body, resp = Http.request({
		url = MAL_API .. "/users/@me",
		method = "GET",
		headers = {
			["Authorization"] = "Bearer " .. tostring(token or ""),
			["Accept"] = "application/json"
		}
	})
	if resp and resp.status and resp.status >= 400 then
		return nil, "MAL HTTP " .. tostring(resp.status)
	end
	local ok, decoded = pcall(Json.decode, body or "", 1000)
	if not ok or type(decoded) ~= "table" or not decoded.name then
		return nil, "Failed to verify MAL token"
	end
	return {
		userId = decoded.id,
		username = tostring(decoded.name)
	}, nil
end

function Trackers.searchMal(query)
	local q = Http and Http.encode and Http.encode(tostring(query or "")) or tostring(query or "")
	local data, err = malRequest("GET", "/anime?q=" .. q .. "&limit=10&fields=num_episodes,status,start_season")
	if not data or type(data.data) ~= "table" then
		return {}, err
	end
	local out = {}
	for _, row in ipairs(data.data) do
		local n = row.node or {}
		out[#out + 1] = {
			service = "mal",
			mediaId = tonumber(n.id),
			title = tostring(n.title or "Unknown"),
			totalEpisodes = tonumber(n.num_episodes) or 0,
			year = n.start_season and tonumber(n.start_season.year) or nil,
			airStatus = tostring(n.status or "")
		}
	end
	return out, nil
end

function Trackers.syncMal(mediaId, progress, status, score)
	local form = {
		num_watched_episodes = tostring(math.max(0, math.floor(tonumber(progress) or 0))),
		status = status or "watching"
	}
	if type(score) == "number" and score > 0 then
		-- MAL uses 0-10 integer score
		form.score = tostring(math.min(10, math.max(1, math.floor(score))))
	end
	local method = PATCH_METHOD and "PATCH" or "PUT"
	local data, err = malRequest(method, "/anime/" .. tostring(mediaId) .. "/my_list_status", form)
	if not data then
		return false, err or "MAL sync failed"
	end
	return true, data
end

-------------------------------------------------------------------------------
-- Anime Linking & Watch-Progress Sync Pipeline
-------------------------------------------------------------------------------

function Trackers.getLinks(anime)
	local key = animeKeyOf(anime)
	return key and state.links[key] or nil
end

function Trackers.linkAnime(anime, service, entry)
	local key = animeKeyOf(anime)
	if not key or not service or type(entry) ~= "table" or not entry.mediaId then
		return false
	end
	state.links[key] = state.links[key] or {}
	state.links[key][service] = {
		mediaId = tonumber(entry.mediaId),
		title = tostring(entry.title or anime.Name or ""),
		totalEpisodes = tonumber(entry.totalEpisodes) or 0,
		progress = tonumber(entry.progress) or 0,
		status = entry.status or (service == "mal" and "watching" or "CURRENT"),
		score = tonumber(entry.score) or 0
	}
	Trackers.save()
	return true
end

function Trackers.unlinkAnime(anime, service)
	local key = animeKeyOf(anime)
	if not key or not state.links[key] then
		return
	end
	state.links[key][service] = nil
	if next(state.links[key]) == nil then
		state.links[key] = nil
	end
	Trackers.save()
end

function Trackers.getSummary(anime)
	local links = Trackers.getLinks(anime)
	if not links then
		return nil
	end
	local parts = {}
	if links.anilist then
		local l = links.anilist
		local tot = (l.totalEpisodes or 0) > 0 and ("/" .. tostring(l.totalEpisodes)) or ""
		parts[#parts + 1] = "AL Ep " .. tostring(l.progress or 0) .. tot
	end
	if links.mal then
		local l = links.mal
		local tot = (l.totalEpisodes or 0) > 0 and ("/" .. tostring(l.totalEpisodes)) or ""
		parts[#parts + 1] = "MAL Ep " .. tostring(l.progress or 0) .. tot
	end
	return #parts > 0 and table.concat(parts, " · ") or nil
end

local function enqueuePending(item)
	-- Coalesce duplicate pending entries for the same (service, mediaId), keeping highest episode
	for _, existing in ipairs(state.pending) do
		if existing.service == item.service and existing.mediaId == item.mediaId then
			if (item.episode or 0) > (existing.episode or 0) then
				existing.episode = item.episode
				existing.status = item.status
				existing.queuedAt = item.queuedAt
			end
			Trackers.save()
			return
		end
	end
	state.pending[#state.pending + 1] = item
	Trackers.save()
end

local function syncOne(item)
	local ok, res
	if item.service == "anilist" then
		ok, res = Trackers.syncAniList(item.mediaId, item.episode, item.status, item.score)
	elseif item.service == "mal" then
		ok, res = Trackers.syncMal(item.mediaId, item.episode, item.status, item.score)
	else
		return false, "Unknown tracker service"
	end
	if ok then
		local links = item.animeKey and state.links[item.animeKey]
		local rec = links and links[item.service]
		if rec then
			rec.progress = math.max(rec.progress or 0, item.episode or 0)
			rec.status = item.status or rec.status
			Trackers.save()
		end
		log("synced " .. item.service .. " #" .. tostring(item.mediaId) .. " -> ep " .. tostring(item.episode))
		return true
	end
	log("sync failed (" .. tostring(item.service) .. "): " .. tostring(res))
	return false, res
end

---Called by VideoPlayer when an episode reaches the watched threshold (>=85%).
---@param episode table
function Trackers.onEpisodeWatched(episode)
	if (Settings and Settings.Incognito) or not Trackers.isAutoSync() then
		return 0
	end
	if type(episode) ~= "table" or not episode.Manga then
		return 0
	end
	local key = animeKeyOf(episode.Manga)
	local links = key and state.links[key]
	if not links then
		return 0
	end
	local epNum = Trackers.parseEpisodeNumber(episode)
	if not epNum or epNum <= 0 then
		return 0
	end
	local scheduled = 0
	for _, service in ipairs({"anilist", "mal"}) do
		local rec = links[service]
		if rec and rec.mediaId and Trackers.isConnected(service) then
			if epNum > (rec.progress or 0) then
				local targetStatus = Trackers.resolveStatus(epNum, rec.totalEpisodes, rec.status, service)
				local item = {
					service = service,
					mediaId = rec.mediaId,
					episode = epNum,
					status = targetStatus,
					animeKey = key,
					queuedAt = (Clock and Clock.now and Clock.now()) or 0,
					retries = 0
				}
				scheduled = scheduled + 1
				if isOnline() then
					runBg("tracker sync " .. service, function()
						local ok = syncOne(item)
						if not ok then
							enqueuePending(item)
						end
					end)
				else
					enqueuePending(item)
				end
			end
		end
	end
	return scheduled
end

---Flushes any offline-queued watch-progress updates. Must be called inside a coroutine or via runBg.
function Trackers.flushPendingSync()
	if #state.pending == 0 or not isOnline() then
		return 0
	end
	local remaining = {}
	local synced = 0
	for _, item in ipairs(state.pending) do
		if Trackers.isConnected(item.service) then
			local ok = syncOne(item)
			if ok then
				synced = synced + 1
			else
				item.retries = (item.retries or 0) + 1
				if item.retries < 5 then
					remaining[#remaining + 1] = item
				end
			end
		end
	end
	state.pending = remaining
	Trackers.save()
	return synced
end

function Trackers.flushPending()
	if #state.pending == 0 then
		return
	end
	runBg("tracker flush", function()
		local n = Trackers.flushPendingSync()
		if n > 0 then
			notify("Synced " .. tostring(n) .. " queued tracker update" .. (n == 1 and "" or "s"))
		end
	end)
end

-------------------------------------------------------------------------------
-- Token File Import (Vita-friendly: avoids typing 900-char OAuth tokens on OSK)
-------------------------------------------------------------------------------

function Trackers.parseTokenPayload(raw)
	raw = trim(raw)
	if raw == "" then
		return nil
	end
	if raw:sub(1, 1) == "{" and Json and Json.decode then
		local ok, obj = pcall(Json.decode, raw, 500)
		if ok and type(obj) == "table" and type(obj.access_token or obj.token) == "string" then
			return {
				token = trim(obj.access_token or obj.token),
				refreshToken = obj.refresh_token and trim(obj.refresh_token) or nil,
				clientId = obj.client_id and trim(obj.client_id) or nil
			}
		end
	end
	return { token = raw }
end

function Trackers.importTokenFile(service)
	local path = service == "mal" and MAL_TOKEN_FILE or AL_TOKEN_FILE
	if not (FS and FS.read and FS.exists and FS.exists(path)) then
		return nil, "File not found: " .. path
	end
	local payload = Trackers.parseTokenPayload(FS.read(path))
	if not payload or not payload.token or payload.token == "" then
		return nil, "Empty or invalid token file"
	end
	return payload, path
end

-------------------------------------------------------------------------------
-- Interactive Vita Dialog UI (Settings & Details Linking)
-------------------------------------------------------------------------------

local function connectService(service, payload, tokenFilePath)
	runBg("tracker auth " .. service, function()
		local info, err
		if service == "anilist" then
			info, err = Trackers.verifyAniList(payload.token)
		else
			info, err = Trackers.verifyMal(payload.token)
		end
		if not info then
			notify("Login failed: " .. tostring(err))
			return
		end
		Trackers.setAccount(service, {
			token = payload.token,
			refreshToken = payload.refreshToken,
			clientId = payload.clientId,
			userId = info.userId,
			username = info.username
		})
		if tokenFilePath and FS and FS.delete then
			pcall(FS.delete, tokenFilePath)
		end
		local label = service == "mal" and "MyAnimeList" or "AniList"
		notify("Connected to " .. label .. " as " .. info.username)
	end)
end

local function serviceAccountMenu(service)
	local label = service == "mal" and "MyAnimeList" or "AniList"
	local fileHint = service == "mal" and MAL_TOKEN_FILE or AL_TOKEN_FILE
	local acc = Trackers.getAccount(service)
	local items = {}
	if acc and acc.token then
		items[#items + 1] = { label = "Connected as " .. tostring(acc.username or "User"), sub = "Press X to verify connection", value = "verify" }
		items[#items + 1] = { label = "Sign out of " .. label, value = "logout", danger = true }
	else
		items[#items + 1] = { label = "Import token file (Recommended)", sub = fileHint, value = "import" }
		items[#items + 1] = { label = "Enter access token manually", sub = "Paste OAuth Bearer token", value = "paste" }
	end
	Dialog.menu(label, items, function(item)
		if item.value == "import" then
			local payload, pathOrErr = Trackers.importTokenFile(service)
			if not payload then
				notify(pathOrErr, 5000)
				return
			end
			notify("Verifying " .. label .. " token...")
			connectService(service, payload, pathOrErr)
		elseif item.value == "paste" then
			local tok = TextInput and TextInput(label .. " Access Token", "", 1024, TYPE_LATIN) or ""
			tok = trim(tok)
			if tok == "" then
				return
			end
			notify("Verifying " .. label .. " token...")
			connectService(service, { token = tok }, nil)
		elseif item.value == "verify" then
			notify("Checking " .. label .. "...")
			connectService(service, acc, nil)
		elseif item.value == "logout" then
			Dialog.confirm("Sign out of " .. label .. "?", "Local anime links will be kept.", function()
				Trackers.setAccount(service, nil)
				notify("Signed out of " .. label)
			end)
		end
	end)
end

---Interactive Settings menu (More > Trackers).
function Trackers.settingsMenu()
	if not (Dialog and Dialog.menu) then
		return
	end
	local alAcc = Trackers.getAccount("anilist")
	local malAcc = Trackers.getAccount("mal")
	local items = {
		{
			label = "AniList",
			sub = alAcc and ("Connected: " .. tostring(alAcc.username or "User")) or "Not connected (drop anilist_token.txt)",
			value = "anilist"
		},
		{
			label = "MyAnimeList",
			sub = malAcc and ("Connected: " .. tostring(malAcc.username or "User")) or "Not connected (drop mal_token.txt)",
			value = "mal"
		},
		{
			label = "Auto-sync watched episodes",
			sub = Trackers.isAutoSync() and "On (syncs at >=85% watched)" or "Off",
			value = "autosync"
		}
	}
	if #state.pending > 0 then
		items[#items + 1] = {
			label = "Sync pending updates (" .. tostring(#state.pending) .. ")",
			sub = "Retry queued offline updates now",
			value = "flush"
		}
	end
	Dialog.menu("Trackers", items, function(item)
		if item.value == "anilist" or item.value == "mal" then
			serviceAccountMenu(item.value)
		elseif item.value == "autosync" then
			Trackers.setAutoSync(not Trackers.isAutoSync())
			Trackers.settingsMenu()
		elseif item.value == "flush" then
			Trackers.flushPending()
		end
	end)
end

local function openSearchAndLink(anime, service)
	local label = service == "mal" and "MyAnimeList" or "AniList"
	local defaultQuery = tostring(anime.Name or "")
	local query = TextInput and TextInput("Search " .. label, defaultQuery, 128, TYPE_LATIN) or defaultQuery
	query = trim(query)
	if query == "" then
		return
	end
	notify("Searching " .. label .. "...")
	runBg("tracker search " .. service, function()
		local results, err
		if service == "anilist" then
			results, err = Trackers.searchAniList(query)
		else
			results, err = Trackers.searchMal(query)
		end
		if #results == 0 then
			notify(err and ("Search failed: " .. tostring(err)) or ("No results on " .. label))
			return
		end
		local items = {}
		for _, r in ipairs(results) do
			local meta = {}
			if r.year then meta[#meta + 1] = tostring(r.year) end
			if r.totalEpisodes and r.totalEpisodes > 0 then meta[#meta + 1] = tostring(r.totalEpisodes) .. " ep" end
			if r.airStatus and r.airStatus ~= "" then meta[#meta + 1] = r.airStatus end
			items[#items + 1] = {
				label = r.title,
				sub = table.concat(meta, " · "),
				entry = r
			}
		end
		Dialog.menu("Link " .. label, items, function(chosen)
			if chosen and chosen.entry then
				Trackers.linkAnime(anime, service, chosen.entry)
				notify("Linked to " .. label .. ": " .. chosen.entry.title)
			end
		end)
	end)
end

---Interactive per-anime tracking dialog (Details > Start > Track progress).
function Trackers.linkMenu(anime)
	if not anime or not (Dialog and Dialog.menu) then
		return
	end
	local links = Trackers.getLinks(anime) or {}
	local items = {}
	for _, svc in ipairs({ { id = "anilist", name = "AniList" }, { id = "mal", name = "MyAnimeList" } }) do
		local rec = links[svc.id]
		if rec then
			local tot = (rec.totalEpisodes or 0) > 0 and ("/" .. tostring(rec.totalEpisodes)) or ""
			items[#items + 1] = {
				label = svc.name .. ": " .. tostring(rec.title),
				sub = "Synced Ep " .. tostring(rec.progress or 0) .. tot .. " (" .. tostring(rec.status or "") .. ") · X to unlink/change",
				value = "manage",
				service = svc.id,
				rec = rec
			}
		elseif Trackers.isConnected(svc.id) then
			items[#items + 1] = {
				label = "Link " .. svc.name,
				sub = "Search " .. svc.name .. " for \"" .. tostring(anime.Name or "") .. "\"",
				value = "link",
				service = svc.id
			}
		else
			items[#items + 1] = {
				label = svc.name .. " (Not connected)",
				sub = "Sign in under More > Trackers",
				value = "setup"
			}
		end
	end
	Dialog.menu("Track: " .. tostring(anime.Name or ""), items, function(item)
		if item.value == "link" then
			openSearchAndLink(anime, item.service)
		elseif item.value == "setup" then
			Trackers.settingsMenu()
		elseif item.value == "manage" then
			local subItems = {
				{ label = "Push episode progress now", value = "push" },
				{ label = "Change linked anime", value = "relink" },
				{ label = "Unlink", value = "unlink", danger = true }
			}
			Dialog.menu(item.rec.title, subItems, function(act)
				if act.value == "relink" then
					openSearchAndLink(anime, item.service)
				elseif act.value == "unlink" then
					Trackers.unlinkAnime(anime, item.service)
					notify("Unlinked from " .. (item.service == "mal" and "MyAnimeList" or "AniList"))
				elseif act.value == "push" then
					local epStr = TextInput and TextInput("Watched Episode #", tostring(item.rec.progress or 0), 8, TYPE_NUMBER) or ""
					local n = tonumber(epStr)
					if not n or n < 0 then return end
					local status = Trackers.resolveStatus(n, item.rec.totalEpisodes, item.rec.status, item.service)
					runBg("tracker manual sync", function()
						local ok, err = syncOne({
							service = item.service,
							mediaId = item.rec.mediaId,
							episode = math.floor(n),
							status = status,
							animeKey = animeKeyOf(anime)
						})
						notify(ok and ("Updated progress to Ep " .. math.floor(n)) or ("Sync failed: " .. tostring(err)))
					end)
				end
			end)
		end
	end)
end

return Trackers
