-- @id anikio.sample.openmovies
-- @name Open Animation Samples (Test)
-- @lang en
-- @version 1
-- @nsfw false
-- @baseUrl https://test-streams.mux.dev
--
-- Reference Anikio Lua extension for local testing and extension development.
-- Copy to ux0:data/anikio/extensions/manual/sample_openmovies.lua to test
-- Browse -> Details -> Episodes -> Stream Resolution -> VideoPlayer + VTT subtitles.

local p = Parser:new("Open Animation Samples", "https://test-streams.mux.dev", "ENG", "ANIKIO_SAMPLE_OPEN", 1)

local CATALOG = {
	{
		Name = "Big Buck Bunny (Blender Open Movie)",
		Link = "/bbb",
		ImageLink = "https://peach.blender.org/wp-content/uploads/title_anouncement.jpg",
		Description = "Open-source animated short by the Blender Institute. Ideal for testing 720p H.264 HLS streaming and seeking on PS Vita.",
		Episodes = {
			{
				Name = "Episode 1 — Main Feature (HLS Test)",
				Link = "/bbb/ep1",
				DurationMs = 596000,
				Streams = {
					{
						url = "https://test-streams.mux.dev/x36xhzz/x36xhzz.m3u8",
						quality = "720p",
						format = "hls",
						server = "Mux HLS",
						subOrDub = "sub",
						headers = { ["Referer"] = "https://test-streams.mux.dev/" },
						subtitles = {
							{
								label = "English (Sample VTT)",
								lang = "en",
								format = "vtt",
								text = "WEBVTT\n\n00:00:01.000 --> 00:00:06.000\nWelcome to Anikio on PlayStation Vita!\n\n00:00:07.000 --> 00:00:14.000\nHardware H.264 HLS + VTT subtitles active.\n"
							}
						}
					}
				}
			}
		}
	},
	{
		Name = "Sintel (Blender Open Movie)",
		Link = "/sintel",
		ImageLink = "https://durian.blender.org/wp-content/uploads/2010/06/sintel_poster.jpg",
		Description = "Fantasy animated short by the Blender Foundation. Includes multi-resolution HLS test feed.",
		Episodes = {
			{
				Name = "Episode 1 — Full Short (HLS)",
				Link = "/sintel/ep1",
				DurationMs = 888000,
				Streams = {
					{
						url = "https://cdn.bitmovin.com/content/assets/sintel/hls/playlist.m3u8",
						quality = "720p",
						format = "hls",
						server = "Bitmovin HLS",
						subOrDub = "sub",
						headers = {}
					}
				}
			}
		}
	}
}

function p:getPopularAnime(page, dt)
	if page > 1 then
		dt.NoPages = true
		return
	end
	for _, item in ipairs(CATALOG) do
		dt[#dt + 1] = CreateManga(item.Name, item.Link, item.ImageLink, p.ID, item.Link)
	end
	dt.NoPages = true
end

p.getLatestAnime = p.getPopularAnime

function p:searchAnime(query, page, dt)
	if page > 1 then
		dt.NoPages = true
		return
	end
	local q = (query or ""):lower()
	for _, item in ipairs(CATALOG) do
		if q == "" or item.Name:lower():find(q, 1, true) then
			dt[#dt + 1] = CreateManga(item.Name, item.Link, item.ImageLink, p.ID, item.Link)
		end
	end
	dt.NoPages = true
end

function p:getEpisodes(anime, dt)
	for _, item in ipairs(CATALOG) do
		if item.Link == anime.Link then
			dt.Description = item.Description
			for _, ep in ipairs(item.Episodes) do
				dt[#dt + 1] = {
					Name = ep.Name,
					Link = ep.Link,
					DurationMs = ep.DurationMs,
					Manga = anime
				}
			end
			return
		end
	end
end

function p:getEpisodeStreams(episode, dt)
	for _, item in ipairs(CATALOG) do
		for _, ep in ipairs(item.Episodes) do
			if ep.Link == episode.Link then
				for _, s in ipairs(ep.Streams) do
					dt[#dt + 1] = s
				end
				return
			end
		end
	end
end

return p
