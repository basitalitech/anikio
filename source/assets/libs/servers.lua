---Anikio Self-Hosted Media Servers (Phase 4B):
---  * Jellyfin & Emby connector (auth, libraries, shows/episodes, artwork, Vita-safe H.264/AAC Device Profile, watch-progress sync)
---  * Generic Local HTTP directory index & WebDAV connector (with optional Basic Auth + sidecar .vtt/.srt matching)
---Each configured server registers itself as a native Anikio Parser so it works across Browse, Search, Library, Details, Player, and Downloads.
Servers = {}

local DATA_PATH = (Config and Config.DATA or "ux0:data/anikio/") .. "servers.dat"
local CLIENT_NAME = "Anikio"
local DEVICE_NAME = "PlayStation Vita"
local DEVICE_ID = "anikio-psvita-01"
local CLIENT_VER = (Config and Config.VERSION_NAME) or "0.1.0"

local servers = {}
local serverById = {}

local VIDEO_EXT = { mp4 = true, mkv = true, m4v = true, ts = true, webm = true, m3u8 = true }
local SUB_EXT = { srt = true, vtt = true, ass = true, ssa = true }
local VITA_SAFE_CONTAINERS = { mp4 = true, m4v = true, ts = true, mpegts = true, mkv = true, matroska = true }
local VITA_SAFE_AUDIO = { aac = true, mp3 = true }
local TEXT_SUB_CODECS = { subrip = true, srt = true, webvtt = true, vtt = true, ass = true, ssa = true, mov_text = true }

local B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local function base64Encode(data)
	if CryptoNative and CryptoNative.base64Encode then
		local ok, res = pcall(CryptoNative.base64Encode, data)
		if ok and res then
			return res
		end
	end
	data = tostring(data or "")
	return ((data:gsub(".", function(x)
		local r, b = "", x:byte()
		for i = 8, 1, -1 do
			r = r .. (b % 2 ^ i - b % 2 ^ (i - 1) > 0 and "1" or "0")
		end
		return r
	end) .. "0000"):gsub("%d%d%d?%d?%d?%d?", function(x)
		if #x < 6 then return "" end
		local c = 0
		for i = 1, 6 do
			c = c + (x:sub(i, i) == "1" and 2 ^ (6 - i) or 0)
		end
		return B64:sub(c + 1, c + 1)
	end) .. ({ "", "==", "=" })[#data % 3 + 1])
end

local function trimSlash(url)
	return tostring(url or ""):gsub("/+$", "")
end

local function urlDecode(s)
	return (tostring(s or ""):gsub("+", " "):gsub("%%(%x%x)", function(h)
		return string.char(tonumber(h, 16))
	end))
end

local function urlEncode(s)
	if Http and Http.encode then
		return Http.encode(s)
	end
	return (tostring(s or ""):gsub("[^%w%-%._~]", function(c)
		return string.format("%%%02X", string.byte(c))
	end))
end

local function padNumber(n)
	n = n:gsub("^0+", "")
	return #n < 20 and (string.rep("0", 20 - #n) .. n) or n
end

local function naturalLess(a, b)
	local ka = tostring(a or ""):lower():gsub("%d+", padNumber)
	local kb = tostring(b or ""):lower():gsub("%d+", padNumber)
	if ka ~= kb then
		return ka < kb
	end
	return tostring(a or "") < tostring(b or "")
end

local function getExt(name)
	return tostring(name or ""):lower():match("%.([a-z0-9]+)%??")
end

local function resolveHttpUrl(baseUrl, href)
	href = tostring(href or ""):match("^%s*(.-)%s*$")
	if href == "" or href:sub(1, 1) == "#" or href:sub(1, 1) == "?" then
		return nil
	end
	if href:match("^https?://") then
		return href
	end
	local scheme, host = baseUrl:match("^(https?)://([^/%?#]+)")
	if not scheme then
		return href
	end
	if href:sub(1, 2) == "//" then
		return scheme .. ":" .. href
	end
	if href:sub(1, 1) == "/" then
		return scheme .. "://" .. host .. href
	end
	local clean = baseUrl:gsub("[#%?].*$", "")
	if clean:sub(-1) ~= "/" then
		clean = clean:match("^(https?://.*/)") or (clean .. "/")
	end
	return clean .. href
end

-------------------------------------------------------------------------------
-- Jellyfin / Emby Device Profile & API helpers
-------------------------------------------------------------------------------

function Servers.buildEmbyAuthHeader(token)
	local hdr = string.format(
		'MediaBrowser Client="%s", Device="%s", DeviceId="%s", Version="%s"',
		CLIENT_NAME, DEVICE_NAME, DEVICE_ID, CLIENT_VER
	)
	if token and token ~= "" then
		hdr = hdr .. string.format(', Token="%s"', token)
	end
	return hdr
end

---Evaluates whether a Jellyfin/Emby MediaSource can be direct-played smoothly on PS Vita hardware:
---H.264 (AVC) 8-bit High Profile <= L4.1, height <= maxHeight (default 720p), AAC/MP3 audio.
---Rejects HEVC/H.265, AV1, VP9, 10-bit H.264 (Hi10P), and Opus/AC3/DTS so the server auto-transcodes.
function Servers.canDirectPlay(mediaSource, maxHeight)
	maxHeight = maxHeight or (Settings and Settings.MaxVideoHeight) or (Config and Config.MAX_VIDEO_HEIGHT) or 720
	if type(mediaSource) ~= "table" then
		return false
	end
	local container = tostring(mediaSource.Container or ""):lower()
	if container ~= "" then
		local okContainer = false
		for part in container:gmatch("[^,]+") do
			if VITA_SAFE_CONTAINERS[part:match("^%s*(.-)%s*$")] then
				okContainer = true
				break
			end
		end
		if not okContainer then
			return false
		end
	end

	local streams = mediaSource.MediaStreams
	if type(streams) ~= "table" or #streams == 0 then
		return false
	end

	local hasVideo = false
	local hasAudio = false
	local audioOk = false
	for _, st in ipairs(streams) do
		local t = tostring(st.Type or "")
		if t == "Video" then
			hasVideo = true
			local codec = tostring(st.Codec or ""):lower()
			if codec ~= "h264" and codec ~= "avc" then
				return false
			end
			local bitDepth = tonumber(st.BitDepth) or 8
			if bitDepth > 8 then
				return false
			end
			local profile = tostring(st.Profile or ""):lower()
			if profile:find("10", 1, true) then
				return false
			end
			local level = tonumber(st.Level) or 41
			if level > 41 then
				return false
			end
			local height = tonumber(st.Height) or 0
			if height > maxHeight then
				return false
			end
		elseif t == "Audio" then
			hasAudio = true
			local codec = tostring(st.Codec or ""):lower()
			if VITA_SAFE_AUDIO[codec] then
				audioOk = true
			end
		end
	end

	if not hasVideo then
		return false
	end
	if hasAudio and not audioOk then
		return false
	end
	return true
end

---Builds playable Vita stream candidates (Direct Play when safe + HLS H.264/AAC Transcode) + text subtitles
---for a Jellyfin/Emby episode item.
function Servers.buildJellyfinStreams(srv, item, maxHeight)
	maxHeight = maxHeight or (Settings and Settings.MaxVideoHeight) or (Config and Config.MAX_VIDEO_HEIGHT) or 720
	local maxWidth = (maxHeight <= 480) and 854 or ((maxHeight <= 544) and 960 or 1280)
	local base = trimSlash(srv.url)
	local itemId = tostring(item.Id or "")
	local token = srv.token or ""
	local authHeaders = {
		["X-Emby-Authorization"] = Servers.buildEmbyAuthHeader(token),
		["X-MediaBrowser-Token"] = token
	}

	local ms = (type(item.MediaSources) == "table" and item.MediaSources[1]) or {}
	local msId = tostring(ms.Id or itemId)
	local durationMs = item.RunTimeTicks and math.floor(tonumber(item.RunTimeTicks) / 10000) or 0

	-- Collect text-based subtitle streams as WebVTT URLs
	local subtitles = {}
	if type(ms.MediaStreams) == "table" then
		for _, st in ipairs(ms.MediaStreams) do
			if st.Type == "Subtitle" then
				local codec = tostring(st.Codec or ""):lower()
				if TEXT_SUB_CODECS[codec] and st.Index ~= nil then
					local subUrl = string.format(
						"%s/Videos/%s/%s/Subtitles/%s/Stream.vtt?api_key=%s",
						base, urlEncode(itemId), urlEncode(msId), tostring(st.Index), urlEncode(token)
					)
					subtitles[#subtitles + 1] = {
						label = st.DisplayTitle or st.Title or st.Language or ("Track " .. tostring(st.Index)),
						lang = st.Language or "",
						format = "vtt",
						url = subUrl,
						headers = authHeaders
					}
				end
			end
		end
	end

	local transcodeBitrate = (maxHeight <= 480) and 1500000 or 2800000
	local hlsUrl = string.format(
		"%s/Videos/%s/master.m3u8?MediaSourceId=%s&DeviceId=%s&VideoCodec=h264&AudioCodec=aac&MaxAudioChannels=2&TranscodingMaxAudioChannels=2&VideoBitDepth=8&Profile=high&Level=41&MaxWidth=%d&MaxHeight=%d&VideoBitrate=%d&AudioBitrate=128000&SegmentContainer=ts&MinSegments=2&BreakOnNonKeyFrames=true&api_key=%s",
		base, urlEncode(itemId), urlEncode(msId), urlEncode(DEVICE_ID),
		maxWidth, maxHeight, transcodeBitrate, urlEncode(token)
	)
	local transcodeStream = {
		url = hlsUrl,
		format = "hls",
		quality = tostring(maxHeight) .. "p (Transcode)",
		height = maxHeight,
		server = srv.name or "Jellyfin",
		headers = authHeaders,
		subtitles = subtitles,
		durationMs = durationMs
	}

	local out = {}
	if Servers.canDirectPlay(ms, maxHeight) then
		local srcH = 0
		for _, st in ipairs(ms.MediaStreams or {}) do
			if st.Type == "Video" and st.Height then
				srcH = tonumber(st.Height) or 0
				break
			end
		end
		local directUrl = string.format(
			"%s/Videos/%s/stream?Static=true&MediaSourceId=%s&DeviceId=%s&api_key=%s",
			base, urlEncode(itemId), urlEncode(msId), urlEncode(DEVICE_ID), urlEncode(token)
		)
		out[#out + 1] = {
			url = directUrl,
			format = "mp4",
			quality = (srcH > 0 and (srcH .. "p") or "Direct") .. " (Direct)",
			height = srcH > 0 and srcH or maxHeight,
			server = srv.name or "Jellyfin",
			headers = authHeaders,
			subtitles = subtitles,
			durationMs = durationMs
		}
	end
	out[#out + 1] = transcodeStream
	return out
end

---Authenticates against a Jellyfin/Emby server via /Users/AuthenticateByName.
---Must be called inside a coroutine when using Http.request.
function Servers.authenticateJellyfin(srv)
	if not (Http and Http.request and Json and Json.decode) then
		return false, "Http/Json unavailable"
	end
	local base = trimSlash(srv.url)
	local body = Http.request({
		url = base .. "/Users/AuthenticateByName",
		method = "POST",
		contentType = "json",
		headers = {
			["X-Emby-Authorization"] = Servers.buildEmbyAuthHeader(nil),
			["Accept"] = "application/json"
		},
		body = {
			Username = srv.username or "",
			Pw = srv.password or ""
		}
	})
	if type(body) ~= "string" or body == "" then
		return false, "Empty response from server"
	end
	local ok, data = pcall(Json.decode, body)
	if not ok or type(data) ~= "table" or not data.AccessToken then
		return false, "Invalid credentials or server response"
	end
	srv.token = data.AccessToken
	srv.userId = (data.User and data.User.Id) or srv.userId or ""
	return true
end

---Reports watch progress back to Jellyfin/Emby asynchronously (non-blocking).
function Servers.reportProgress(episode, positionMs, durationMs, watched)
	if not episode or not episode.ServerId or not episode.ItemId then
		return
	end
	local srv = serverById[episode.ServerId]
	if not srv or (srv.type ~= "jellyfin" and srv.type ~= "emby") or not srv.token or srv.token == "" then
		return
	end
	if not (Threads and Threads.addTask and Json and Json.encode) then
		return
	end
	local base = trimSlash(srv.url)
	local authHdr = "X-Emby-Authorization: " .. Servers.buildEmbyAuthHeader(srv.token)
	local tokHdr = "X-MediaBrowser-Token: " .. srv.token
	local ticks = math.max(0, math.floor((positionMs or 0) * 10000))

	local progressPayload = Json.encode({
		ItemId = episode.ItemId,
		PositionTicks = ticks,
		IsPaused = false,
		PlayMethod = "DirectStream"
	})
	Threads.addTask("srv_prog_" .. tostring(episode.ItemId), {
		Type = "StringRequest",
		Link = base .. "/Sessions/Playing/Progress",
		HttpMethod = POST_METHOD,
		PostData = progressPayload,
		ContentType = JSON,
		Header1 = authHdr,
		Header2 = tokHdr,
		Table = {},
		Index = "body",
		Priority = Threads.BACKGROUND
	})

	if watched and srv.userId and srv.userId ~= "" then
		Threads.addTask("srv_played_" .. tostring(episode.ItemId), {
			Type = "StringRequest",
			Link = string.format("%s/Users/%s/PlayedItems/%s", base, urlEncode(srv.userId), urlEncode(episode.ItemId)),
			HttpMethod = POST_METHOD,
			PostData = "{}",
			ContentType = JSON,
			Header1 = authHdr,
			Header2 = tokHdr,
			Table = {},
			Index = "body",
			Priority = Threads.BACKGROUND
		})
	end
end

-------------------------------------------------------------------------------
-- Generic HTTP Autoindex & WebDAV Directory Parsers
-------------------------------------------------------------------------------

---Parses standard HTML directory listing (<a href="...">) into `{name, url, isDir}` entries.
function Servers.parseHtmlDirectory(html, baseUrl)
	local out, seen = {}, {}
	for href in tostring(html or ""):gmatch('[Hh][Rr][Ee][Ff]%s*=%s*["\']([^"\']+)["\']') do
		if href ~= "../" and href ~= ".." and href ~= "/" and href ~= "./" and not href:match("^%?.*") then
			local resolved = resolveHttpUrl(baseUrl, href)
			if resolved and not seen[resolved] then
				seen[resolved] = true
				local isDir = href:sub(-1) == "/"
				local rawName = href:gsub("/$", ""):match("([^/]+)$") or href
				local name = urlDecode(rawName)
				if name ~= "" and name:sub(1, 1) ~= "." then
					out[#out + 1] = { name = name, url = resolved, isDir = isDir }
				end
			end
		end
	end
	table.sort(out, function(a, b)
		if a.isDir ~= b.isDir then return a.isDir end
		return naturalLess(a.name, b.name)
	end)
	return out
end

---Parses WebDAV PROPFIND XML responses into `{name, url, isDir}` entries.
function Servers.parseWebDavXml(xml, baseUrl)
	local out, seen = {}, {}
	local cleanBase = trimSlash(baseUrl)
	for resp in tostring(xml or ""):gmatch("<[%w_:]*response[^>]*>(.-)</[%w_:]*response>") do
		local href = resp:match("<[%w_:]*href[^>]*>([^<]+)</[%w_:]*href>")
		if href then
			local resolved = resolveHttpUrl(baseUrl, href)
			if resolved and trimSlash(resolved) ~= cleanBase and not seen[resolved] then
				seen[resolved] = true
				local isDir = resp:find("collection", 1, true) ~= nil or href:sub(-1) == "/"
				local rawName = href:gsub("/$", ""):match("([^/]+)$") or href
				local name = urlDecode(rawName)
				if name ~= "" and name:sub(1, 1) ~= "." then
					out[#out + 1] = { name = name, url = resolved, isDir = isDir }
				end
			end
		end
	end
	table.sort(out, function(a, b)
		if a.isDir ~= b.isDir then return a.isDir end
		return naturalLess(a.name, b.name)
	end)
	return out
end

local function buildBasicAuthHeaders(srv)
	if srv.username and srv.username ~= "" then
		return {
			Authorization = "Basic " .. base64Encode(srv.username .. ":" .. (srv.password or ""))
		}
	end
	return {}
end

local function buildHttpEpisodesFromEntries(entries, srv, animeObj)
	local videos, subs = {}, {}
	for _, e in ipairs(entries) do
		if not e.isDir then
			local ext = getExt(e.name)
			if ext and VIDEO_EXT[ext] then
				videos[#videos + 1] = e
			elseif ext and SUB_EXT[ext] then
				subs[#subs + 1] = e
			end
		end
	end
	table.sort(videos, function(a, b) return naturalLess(a.name, b.name) end)
	local headers = buildBasicAuthHeaders(srv)
	local episodes = {}
	for i, vf in ipairs(videos) do
		local base = vf.name:match("^(.*)%..-$") or vf.name
		local baseLow = base:lower()
		local ext = getExt(vf.name) or "mp4"
		local matchedSubs = {}
		for _, sf in ipairs(subs) do
			local sfLow = sf.name:lower()
			local sExt = getExt(sf.name) or "vtt"
			if sfLow == baseLow .. "." .. sExt or sfLow:sub(1, #baseLow + 1) == baseLow .. "." then
				matchedSubs[#matchedSubs + 1] = {
					label = sf.name:match("^" .. base:gsub("(%W)", "%%%1") .. "%.(.+)%..+$") or "Default",
					format = sExt,
					url = sf.url,
					headers = headers
				}
			end
		end
		episodes[i] = {
			Name = base,
			Link = vf.url,
			EpisodeNumber = i,
			Manga = animeObj,
			Streams = {
				{
					url = vf.url,
					format = (ext == "m3u8") and "hls" or ext,
					server = srv.name or "HTTP",
					quality = "Direct",
					headers = headers,
					subtitles = matchedSubs
				}
			}
		}
	end
	return episodes
end

-------------------------------------------------------------------------------
-- Dynamic Parser Registration (Jellyfin / Emby / HTTP / WebDAV)
-------------------------------------------------------------------------------

local function registerJellyfinParser(srv)
	if not Parser or not Parser.new then
		return
	end
	local pid = "SERVER_" .. tostring(srv.id)
	local p = Parser:new(srv.name or "Jellyfin", srv.url, "MULTI", pid, 1)
	p.IsServer = true
	p.ServerType = srv.type

	local function ensureAuth()
		if (not srv.token or srv.token == "") and srv.username and srv.username ~= "" then
			local ok = Servers.authenticateJellyfin(srv)
			if ok then
				Servers.save()
			end
		end
		return srv.token and srv.token ~= "" and srv.userId and srv.userId ~= ""
	end

	local function fetchItems(urlPath, dt)
		if not ensureAuth() then
			dt.NoPages = true
			return
		end
		local base = trimSlash(srv.url)
		local body = Http.get(base .. urlPath, {
			["X-Emby-Authorization"] = Servers.buildEmbyAuthHeader(srv.token),
			["X-MediaBrowser-Token"] = srv.token,
			["Accept"] = "application/json"
		})
		local ok, data = pcall(Json.decode, body or "")
		if not ok or type(data) ~= "table" or type(data.Items) ~= "table" then
			dt.NoPages = true
			return
		end
		for _, item in ipairs(data.Items) do
			local id = tostring(item.Id or "")
			if id ~= "" then
				local cover = string.format("%s/Items/%s/Images/Primary?maxWidth=320&quality=85&api_key=%s", base, urlEncode(id), urlEncode(srv.token))
				local m = CreateManga(item.Name or "Untitled", id, cover, pid, base .. "/web/index.html#!/details?id=" .. id)
				if m then
					m.Data = item.Overview or ""
					dt[#dt + 1] = m
				end
			end
		end
		if #data.Items < 30 then
			dt.NoPages = true
		end
	end

	function p:getPopularAnime(page, dt)
		local startIdx = ((page or 1) - 1) * 30
		local parentParam = (srv.libraryId and srv.libraryId ~= "") and ("&ParentId=" .. urlEncode(srv.libraryId)) or ""
		fetchItems(string.format(
			"/Users/%s/Items?IncludeItemTypes=Series&Recursive=true&SortBy=CommunityRating,SortName&SortOrder=Descending&Fields=Overview&StartIndex=%d&Limit=30%s",
			urlEncode(srv.userId or ""), startIdx, parentParam
		), dt)
	end

	function p:getLatestAnime(page, dt)
		local startIdx = ((page or 1) - 1) * 30
		local parentParam = (srv.libraryId and srv.libraryId ~= "") and ("&ParentId=" .. urlEncode(srv.libraryId)) or ""
		fetchItems(string.format(
			"/Users/%s/Items?IncludeItemTypes=Series&Recursive=true&SortBy=DateCreated,SortName&SortOrder=Descending&Fields=Overview&StartIndex=%d&Limit=30%s",
			urlEncode(srv.userId or ""), startIdx, parentParam
		), dt)
	end

	function p:searchAnime(query, page, dt)
		local startIdx = ((page or 1) - 1) * 30
		fetchItems(string.format(
			"/Users/%s/Items?IncludeItemTypes=Series&Recursive=true&SearchTerm=%s&Fields=Overview&StartIndex=%d&Limit=30",
			urlEncode(srv.userId or ""), urlEncode(query or ""), startIdx
		), dt)
	end

	function p:getEpisodes(anime, dt)
		if not ensureAuth() then
			return
		end
		local base = trimSlash(srv.url)
		local url = string.format(
			"%s/Shows/%s/Episodes?UserId=%s&Fields=MediaSources,Overview,RunTimeTicks",
			base, urlEncode(anime.Link or ""), urlEncode(srv.userId or "")
		)
		local body = Http.get(url, {
			["X-Emby-Authorization"] = Servers.buildEmbyAuthHeader(srv.token),
			["X-MediaBrowser-Token"] = srv.token,
			["Accept"] = "application/json"
		})
		local ok, data = pcall(Json.decode, body or "")
		if not ok or type(data) ~= "table" or type(data.Items) ~= "table" then
			return
		end
		for i, item in ipairs(data.Items) do
			local epNum = tonumber(item.IndexNumber) or i
			local seasonNum = tonumber(item.ParentIndexNumber)
			local label = (seasonNum and string.format("S%02dE%02d - ", seasonNum, epNum) or string.format("Ep %d - ", epNum)) .. (item.Name or ("Episode " .. epNum))
			local durMs = item.RunTimeTicks and math.floor(tonumber(item.RunTimeTicks) / 10000) or 0
			local userData = type(item.UserData) == "table" and item.UserData or {}
			local watchedMs = userData.PlaybackPositionTicks and math.floor(tonumber(userData.PlaybackPositionTicks) / 10000) or 0
			dt[#dt + 1] = {
				Name = label,
				Link = tostring(item.Id or ""),
				ItemId = tostring(item.Id or ""),
				ServerId = srv.id,
				EpisodeNumber = epNum,
				DurationMs = durMs,
				WatchedMs = watchedMs,
				Watched = userData.Played == true,
				Manga = anime,
				_rawItem = item
			}
		end
	end

	function p:getEpisodeStreams(episode, dt)
		if not ensureAuth() then
			return
		end
		local item = episode._rawItem
		if not item then
			local base = trimSlash(srv.url)
			local body = Http.get(
				string.format("%s/Users/%s/Items/%s?Fields=MediaSources,RunTimeTicks", base, urlEncode(srv.userId or ""), urlEncode(episode.ItemId or episode.Link or "")),
				{ ["X-Emby-Authorization"] = Servers.buildEmbyAuthHeader(srv.token), ["X-MediaBrowser-Token"] = srv.token, ["Accept"] = "application/json" }
			)
			local ok, decoded = pcall(Json.decode, body or "")
			if ok and type(decoded) == "table" then
				item = decoded
			end
		end
		if item then
			local list = Servers.buildJellyfinStreams(srv, item)
			for i = 1, #list do
				dt[#dt + 1] = list[i]
			end
		end
	end

	p.getPopularManga = p.getPopularAnime
	p.getLatestManga = p.getLatestAnime
	p.searchManga = p.searchAnime
	p.getChapters = p.getEpisodes
end

local function registerHttpParser(srv)
	if not Parser or not Parser.new then
		return
	end
	local pid = "SERVER_" .. tostring(srv.id)
	local p = Parser:new(srv.name or "HTTP Server", srv.url, "MULTI", pid, 1)
	p.IsServer = true
	p.ServerType = srv.type

	local function listRemote(url)
		local headers = buildBasicAuthHeaders(srv)
		local body = Http.get(url, headers)
		if srv.type == "webdav" and tostring(body):find("<[%w_:]*multistatus") then
			return Servers.parseWebDavXml(body, url)
		end
		return Servers.parseHtmlDirectory(body, url)
	end

	local function listSeries(query, dt)
		local entries = listRemote(srv.url)
		local qLow = query and query:lower() or nil
		local hasDirs = false
		for _, e in ipairs(entries) do
			if e.isDir then
				hasDirs = true
				if not qLow or e.name:lower():find(qLow, 1, true) then
					local m = CreateManga(e.name, e.url, "", pid, e.url)
					if m then
						dt[#dt + 1] = m
					end
				end
			end
		end
		-- Flat directory containing videos directly: expose root as a single playable collection
		if not hasDirs and #entries > 0 then
			local m = CreateManga(srv.name or "Videos", srv.url, "", pid, srv.url)
			if m then
				dt[#dt + 1] = m
			end
		end
		dt.NoPages = true
	end

	function p:getPopularAnime(_, dt) listSeries(nil, dt) end
	function p:getLatestAnime(_, dt) listSeries(nil, dt) end
	function p:searchAnime(q, _, dt) listSeries(q, dt) end

	function p:getEpisodes(anime, dt)
		local entries = listRemote(anime.Link or srv.url)
		local eps = buildHttpEpisodesFromEntries(entries, srv, anime)
		for i = 1, #eps do
			dt[#dt + 1] = eps[i]
		end
	end

	function p:getEpisodeStreams(episode, dt)
		if episode.Streams then
			for i = 1, #episode.Streams do
				dt[#dt + 1] = episode.Streams[i]
			end
		elseif episode.Link then
			dt[#dt + 1] = {
				url = episode.Link,
				format = getExt(episode.Link) == "m3u8" and "hls" or (getExt(episode.Link) or "mp4"),
				server = srv.name or "HTTP",
				quality = "Direct",
				headers = buildBasicAuthHeaders(srv)
			}
		end
	end

	p.getPopularManga = p.getPopularAnime
	p.getLatestManga = p.getLatestAnime
	p.searchManga = p.searchAnime
	p.getChapters = p.getEpisodes
end

-------------------------------------------------------------------------------
-- Lifecycle, Storage & Settings UI
-------------------------------------------------------------------------------

function Servers.registerAll()
	serverById = {}
	for _, srv in ipairs(servers) do
		serverById[srv.id] = srv
		if srv.type == "jellyfin" or srv.type == "emby" then
			registerJellyfinParser(srv)
		elseif srv.type == "http" or srv.type == "webdav" then
			registerHttpParser(srv)
		end
	end
	if ChangeNSFW then
		pcall(ChangeNSFW)
	end
end

function Servers.getAll()
	return servers
end

function Servers.save()
	if FS and FS.saveTable then
		FS.saveTable(DATA_PATH, servers)
	end
end

function Servers.load()
	if FS and FS.loadTable then
		local loaded = FS.loadTable(DATA_PATH)
		if type(loaded) == "table" then
			servers = loaded
		end
	end
	Servers.registerAll()
end

function Servers.add(cfg)
	cfg = cfg or {}
	if not cfg.id or cfg.id == "" then
		cfg.id = "srv_" .. tostring(#servers + 1) .. "_" .. tostring((Clock and Clock.now and Clock.now()) or 0)
	end
	cfg.type = cfg.type or "jellyfin"
	cfg.url = trimSlash(cfg.url or "")
	servers[#servers + 1] = cfg
	Servers.save()
	Servers.registerAll()
	return cfg
end

function Servers.remove(id)
	for i = #servers, 1, -1 do
		if servers[i].id == id then
			table.remove(servers, i)
		end
	end
	Servers.save()
	Servers.registerAll()
end

function Servers.replaceAll(list)
	if type(list) == "table" then
		servers = list
		Servers.save()
		Servers.registerAll()
	end
end

---Interactive Vita settings dialog for managing Jellyfin, Emby, and HTTP/WebDAV servers.
function Servers.menu()
	if not (Dialog and Dialog.menu) then
		return
	end
	local items = {}
	for _, srv in ipairs(servers) do
		items[#items + 1] = {
			label = (srv.name or srv.url) .. " (" .. tostring(srv.type):upper() .. ")",
			sub = srv.url,
			value = srv.id,
			srv = srv
		}
	end
	items[#items + 1] = { label = "+ Add Jellyfin / Emby Server", value = "__add_jf" }
	items[#items + 1] = { label = "+ Add HTTP / WebDAV Server", value = "__add_http" }

	Dialog.menu("Media Servers", items, function(item)
		if item.value == "__add_jf" then
			local url = TextInput("Server URL (e.g. http://192.168.1.10:8096)", "http://", 128, TYPE_LATIN)
			if not url or url == "" or url == "http://" then return end
			local name = TextInput("Server Name", "Jellyfin", 64, TYPE_LATIN)
			local user = TextInput("Username", "", 64, TYPE_LATIN)
			local pass = TextInput("Password (optional if using API key)", "", 128, TYPE_LATIN)
			local token = ""
			if not pass or pass == "" then
				token = TextInput("API Key / Token (optional)", "", 128, TYPE_LATIN) or ""
			end
			Servers.add({
				type = "jellyfin",
				name = (name and name ~= "") and name or "Jellyfin",
				url = url,
				username = user or "",
				password = pass or "",
				token = token
			})
			if Notifications then
				Notifications.push("Added server. Open Browse to connect.")
			end
		elseif item.value == "__add_http" then
			local url = TextInput("HTTP / WebDAV URL (e.g. http://192.168.1.10:8080/anime/)", "http://", 128, TYPE_LATIN)
			if not url or url == "" or url == "http://" then return end
			local name = TextInput("Server Name", "Local HTTP", 64, TYPE_LATIN)
			local user = TextInput("Basic Auth Username (optional)", "", 64, TYPE_LATIN)
			local pass = (user and user ~= "") and (TextInput("Basic Auth Password", "", 128, TYPE_LATIN) or "") or ""
			Servers.add({
				type = "http",
				name = (name and name ~= "") and name or "Local HTTP",
				url = url,
				username = user or "",
				password = pass
			})
			if Notifications then
				Notifications.push("Added HTTP server. Open Browse to connect.")
			end
		elseif item.srv then
			Dialog.confirm("Remove server?", item.srv.name .. "\n" .. item.srv.url, function()
				Servers.remove(item.srv.id)
				if Notifications then
					Notifications.push("Server removed")
				end
			end)
		end
	end)
end

return Servers
