-- Unit tests for Phase 6 Watch-Progress Trackers (trackers.lua: AniList & MyAnimeList)
local root = arg and arg[1] or "."

local function eq(a, b, msg)
	if a ~= b then
		error((msg or "assertion failed") .. ": expected " .. tostring(b) .. ", got " .. tostring(a), 2)
	end
end

local savedTables = {}
local deletedFiles = {}
local fileContents = {}
FS = {
	saveTable = function(p, t) savedTables[p] = t end,
	loadTable = function(p) return savedTables[p] end,
	exists = function(p) return fileContents[p] ~= nil end,
	read = function(p) return fileContents[p] end,
	delete = function(p) deletedFiles[p] = true; fileContents[p] = nil end
}

local onlineFlag = true
Threads = {
	isOnline = function() return onlineFlag end
}
Clock = { now = function() return 1700000000 end }
Settings = { Incognito = false }
POST_METHOD = 1
PUT_METHOD = 4
PATCH_METHOD = 20

local httpCalls = {}
local httpResponder = nil
Http = {
	encode = function(s) return (tostring(s):gsub(" ", "%%20")) end,
	request = function(opts)
		httpCalls[#httpCalls + 1] = opts
		if httpResponder then
			return httpResponder(opts)
		end
		return "{}", { status = 200 }
	end
}

-- Load real json.lua and config.lua so GraphQL & MAL payloads are tested end-to-end
dofile(root .. "/source/assets/libs/config.lua")
dofile(root .. "/source/assets/libs/json.lua")
dofile(root .. "/source/assets/libs/trackers.lua")

-- 1. Episode number parsing
eq(Trackers.parseEpisodeNumber({ EpisodeNumber = 7, Name = "Pilot" }), 7, "prefers explicit EpisodeNumber")
eq(Trackers.parseEpisodeNumber({ Name = "Episode 12 - Finale" }), 12, "parses 'Episode 12'")
eq(Trackers.parseEpisodeNumber({ Name = "Ep. 04" }), 4, "parses 'Ep. 04'")
eq(Trackers.parseEpisodeNumber({ Name = "Frieren S02E05 (1080p)" }), 5, "parses S02E05 and ignores 1080p")
eq(Trackers.parseEpisodeNumber({ Name = "OVA 2" }), 2, "parses OVA 2")
eq(Trackers.parseEpisodeNumber({ Name = "Special Preview" }), nil, "returns nil when no episode number")

-- 2. Status resolution
eq(Trackers.resolveStatus(5, 12, nil, "anilist"), "CURRENT", "AniList in-progress -> CURRENT")
eq(Trackers.resolveStatus(12, 12, "CURRENT", "anilist"), "COMPLETED", "AniList final ep -> COMPLETED")
eq(Trackers.resolveStatus(5, 12, "REPEATING", "anilist"), "REPEATING", "AniList preserves REPEATING")
eq(Trackers.resolveStatus(5, 12, nil, "mal"), "watching", "MAL in-progress -> watching")
eq(Trackers.resolveStatus(12, 12, "watching", "mal"), "completed", "MAL final ep -> completed")

-- 3. Token file parsing & import
fileContents["ux0:data/anikio/anilist_token.txt"] = '{"access_token":"al_tok_123"}\n'
local payload, path = Trackers.importTokenFile("anilist")
eq(payload.token, "al_tok_123", "parses JSON token file")
eq(path, "ux0:data/anikio/anilist_token.txt", "returns token file path")

fileContents["ux0:data/anikio/mal_token.txt"] = "mal_raw_token_xyz\n"
local malPayload = Trackers.importTokenFile("mal")
eq(malPayload.token, "mal_raw_token_xyz", "parses raw plaintext token file")

-- 4. AniList verify, search & sync
httpResponder = function(opts)
	if opts.url == "https://graphql.anilist.co" then
		local q = opts.body and opts.body.query or ""
		if q:find("Viewer", 1, true) then
			return '{"data":{"Viewer":{"id":42,"name":"Basit"}}}', { status = 200 }
		elseif q:find("Page", 1, true) then
			return '{"data":{"Page":{"media":[{"id":154587,"episodes":28,"seasonYear":2023,"status":"FINISHED","title":{"romaji":"Sousou no Frieren","english":"Frieren: Beyond Journey\'s End"}}]}}}', { status = 200 }
		elseif q:find("SaveMediaListEntry", 1, true) then
			return '{"data":{"SaveMediaListEntry":{"id":99,"status":"CURRENT","progress":6,"score":0}}}', { status = 200 }
		end
	elseif opts.url:find("api.myanimelist.net/v2/users/@me", 1, true) then
		return '{"id":7,"name":"BasitMAL"}', { status = 200 }
	elseif opts.url:find("api.myanimelist.net/v2/anime?q=", 1, true) then
		return '{"data":[{"node":{"id":52991,"title":"Sousou no Frieren","num_episodes":28,"status":"finished_airing","start_season":{"year":2023}}}]}', { status = 200 }
	elseif opts.url:find("/my_list_status", 1, true) then
		return '{"status":"watching","num_watched_episodes":6}', { status = 200 }
	end
	return "{}", { status = 200 }
end

local alUser = Trackers.verifyAniList("al_tok_123")
eq(alUser.username, "Basit", "verifies AniList viewer")
Trackers.setAccount("anilist", { token = "al_tok_123", userId = 42, username = "Basit" })

local malUser = Trackers.verifyMal("mal_tok_456")
eq(malUser.username, "BasitMAL", "verifies MAL viewer")
Trackers.setAccount("mal", { token = "mal_tok_456", userId = 7, username = "BasitMAL" })
eq(Trackers.connectedSummary(), "AniList, MAL", "reports both connected services")

local alRes = Trackers.searchAniList("Frieren")
eq(#alRes, 1, "AniList search returns 1 match")
eq(alRes[1].mediaId, 154587, "AniList mediaId parsed")
eq(alRes[1].totalEpisodes, 28, "AniList totalEpisodes parsed")

local malRes = Trackers.searchMal("Frieren")
eq(#malRes, 1, "MAL search returns 1 match")
eq(malRes[1].mediaId, 52991, "MAL mediaId parsed")

-- 5. Link anime & auto-sync on watched episode (>=85%)
local anime = { Name = "Frieren", Link = "/anime/frieren", ParserID = "EXT_TEST" }
Trackers.linkAnime(anime, "anilist", alRes[1])
Trackers.linkAnime(anime, "mal", malRes[1])
eq(Trackers.getSummary(anime), "AL Ep 0/28 · MAL Ep 0/28", "summary reflects both links")

httpCalls = {}
local n = Trackers.onEpisodeWatched({ Name = "Episode 6", Manga = anime })
eq(n, 2, "syncs to both AniList and MAL")
eq(Trackers.getLinks(anime).anilist.progress, 6, "updates local AniList progress to 6")
eq(Trackers.getLinks(anime).mal.progress, 6, "updates local MAL progress to 6")

-- Non-regression: watching Ep 4 should not overwrite Ep 6
httpCalls = {}
local nRegress = Trackers.onEpisodeWatched({ Name = "Episode 4", Manga = anime })
eq(nRegress, 0, "does not regress remote progress")
eq(#httpCalls, 0, "makes zero HTTP calls on regression")

-- Incognito suppresses sync
Settings.Incognito = true
eq(Trackers.onEpisodeWatched({ Name = "Episode 7", Manga = anime }), 0, "Incognito suppresses tracker sync")
Settings.Incognito = false

-- 6. Offline queueing + flushPendingSync
onlineFlag = false
httpCalls = {}
eq(Trackers.onEpisodeWatched({ Name = "Episode 7", Manga = anime }), 2, "queues offline syncs for both services")
eq(#Trackers.getPending(), 2, "2 pending items queued while offline")
eq(#httpCalls, 0, "no network calls while offline")

-- Coalescing: watching Ep 8 while still offline replaces Ep 7 in queue
Trackers.onEpisodeWatched({ Name = "Episode 8", Manga = anime })
eq(#Trackers.getPending(), 2, "coalesces pending queue per service/mediaId")
eq(Trackers.getPending()[1].episode, 8, "keeps highest watched episode in pending queue")

onlineFlag = true
local flushed = Trackers.flushPendingSync()
eq(flushed, 2, "flushes both pending updates once back online")
eq(#Trackers.getPending(), 0, "pending queue empty after flush")
eq(Trackers.getLinks(anime).anilist.progress, 8, "progress updated to 8 after flush")

-- 7. Backup export/import keeps links but NEVER leaks secret OAuth tokens
local exported = Trackers.exportLinks()
local exportedStr = Json.encode(exported)
eq(exportedStr:find("al_tok_123", 1, true), nil, "backup export never contains AniList token")
eq(exportedStr:find("mal_tok_456", 1, true), nil, "backup export never contains MAL token")

Trackers.reset()
Trackers.importLinks(exported)
eq(Trackers.getLinks(anime).anilist.mediaId, 154587, "backup import restores AniList link")
eq(Trackers.getLinks(anime).mal.mediaId, 52991, "backup import restores MAL link")

print("test_trackers.lua: ALL PASSED")
