-- Unit tests for source/assets/libs/hls.lua
local root = arg and arg[1] or "."
local HLS = dofile(root .. "/source/assets/libs/hls.lua")

local function eq(a, b, msg)
	if a ~= b then
		error((msg or "assertion failed") .. ": expected " .. tostring(b) .. ", got " .. tostring(a), 2)
	end
end

-- 1. URL resolution
eq(HLS.resolveUrl("https://cdn.example.com/a/b/master.m3u8?tok=1", "720p/index.m3u8"),
	"https://cdn.example.com/a/b/720p/index.m3u8", "relative path")
eq(HLS.resolveUrl("https://cdn.example.com/a/b/master.m3u8", "/v2/seg1.ts"),
	"https://cdn.example.com/v2/seg1.ts", "root-relative path")
eq(HLS.resolveUrl("https://cdn.example.com/a/b/master.m3u8", "//mirror.example.com/x.m3u8"),
	"https://mirror.example.com/x.m3u8", "protocol-relative path")
eq(HLS.resolveUrl("https://cdn.example.com/a/b/master.m3u8", "https://other.net/play.m3u8"),
	"https://other.net/play.m3u8", "absolute path")

-- 2. Vita codec safety
eq(HLS.isVitaSafeCodec("avc1.64001f,mp4a.40.2"), true, "H.264 High 8-bit safe")
eq(HLS.isVitaSafeCodec("avc1.6e0028,mp4a.40.2"), false, "H.264 Hi10P unsafe")
eq(HLS.isVitaSafeCodec("hvc1.1.6.L93.90,mp4a.40.2"), false, "HEVC unsafe")
eq(HLS.isVitaSafeCodec("av01.0.04M.08,mp4a.40.2"), false, "AV1 unsafe")
eq(HLS.isVitaSafeCodec(""), true, "unknown codecs assumed safe")

-- 3. Master playlist parsing & Vita-safe 720p selection
local master = [[
#EXTM3U
#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="subs",NAME="English",LANGUAGE="en",DEFAULT=YES,URI="subs/en.vtt"
#EXT-X-STREAM-INF:BANDWIDTH=4500000,RESOLUTION=1920x1080,CODECS="avc1.640028,mp4a.40.2",SUBTITLES="subs"
1080p/index.m3u8
#EXT-X-STREAM-INF:BANDWIDTH=2400000,RESOLUTION=1280x720,CODECS="hvc1.1.6.L93.90,mp4a.40.2"
720p_hevc/index.m3u8
#EXT-X-STREAM-INF:BANDWIDTH=1800000,RESOLUTION=1280x720,CODECS="avc1.64001f,mp4a.40.2",SUBTITLES="subs"
720p_avc/index.m3u8
#EXT-X-STREAM-INF:BANDWIDTH=900000,RESOLUTION=854x480,CODECS="avc1.4d401f,mp4a.40.2"
480p/index.m3u8
]]

eq(HLS.isMaster(master), true, "detects master playlist")
local parsed = HLS.parseMaster(master, "https://stream.example.com/ep1/master.m3u8")
eq(#parsed.variants, 4, "4 variants parsed")
eq(#parsed.subtitles, 1, "1 subtitle track parsed")
eq(parsed.subtitles[1].uri, "https://stream.example.com/ep1/subs/en.vtt", "subtitle URI resolved")

local best720 = HLS.pickBestVariant(parsed.variants, 720)
eq(best720.url, "https://stream.example.com/ep1/720p_avc/index.m3u8", "picks 720p H.264 over 720p HEVC and 1080p")

local best480 = HLS.pickBestVariant(parsed.variants, 480)
eq(best480.url, "https://stream.example.com/ep1/480p/index.m3u8", "respects 480p maxHeight cap")

-- 4. Media playlist parsing
local media = [[
#EXTM3U
#EXT-X-VERSION:3
#EXT-X-TARGETDURATION:6
#EXT-X-MEDIA-SEQUENCE:0
#EXT-X-KEY:METHOD=AES-128,URI="key.bin",IV=0x00000000000000000000000000000001
#EXTINF:5.500,
seg001.ts
#EXTINF:4.500,
seg002.ts
#EXT-X-ENDLIST
]]

local m = HLS.parseMedia(media, "https://stream.example.com/ep1/720p_avc/index.m3u8")
eq(#m.segments, 2, "2 media segments")
eq(m.durationMs, 10000, "total duration 10000ms")
eq(m.endList, true, "VOD endlist detected")
eq(m.segments[1].url, "https://stream.example.com/ep1/720p_avc/seg001.ts", "segment URL resolved")
eq(m.segments[1].key.uri, "https://stream.example.com/ep1/720p_avc/key.bin", "AES key URI resolved")

print("test_hls.lua: ALL PASSED")
