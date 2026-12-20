-- Unit tests for source/assets/libs/extractors.lua
local root = arg and arg[1] or "."
local Extractors = dofile(root .. "/source/assets/libs/extractors.lua")

local function eq(a, b, msg)
	if a ~= b then
		error((msg or "assertion failed") .. ": expected " .. tostring(b) .. ", got " .. tostring(a), 2)
	end
end

-- 1. Base64 (standard + URL-safe unpadded)
eq(Extractors.base64Decode("SGVsbG8sIEFuaWtpbyE="), "Hello, Anikio!", "standard base64")
eq(Extractors.base64Decode("SGVsbG8sIEFuaWtpbyE"), "Hello, Anikio!", "unpadded base64")

-- 2. RC4 round-trip
local plain = "https://cdn.example.com/stream/ep01.m3u8"
local enc = Extractors.rc4(plain, "vita-secret-key")
eq(Extractors.rc4(enc, "vita-secret-key"), plain, "RC4 symmetric round-trip")

-- 3. Dean Edwards P.A.C.K.E.R. JS unpacker
local packed = "eval(function(p,a,c,k,e,d){return p}('0 1=\"2://3.4/5.6\";',7,7,'var|file|https|cdn|example|video|m3u8'.split('|'),0,{}))"
eq(Extractors.unpackPacker(packed), 'var file="https://cdn.example/video.m3u8";', "P.A.C.K.E.R. unpack")

-- 4. Stream normalization & Vita-optimal sorting (720p > 480p > Auto > 1080p)
local sorted = Extractors.sortStreams({
	{url = "https://cdn.example/1080.m3u8", quality = "1080p", server = "S1"},
	{url = "https://cdn.example/480.m3u8", quality = "480p", server = "S2"},
	{url = "https://cdn.example/720.m3u8", quality = "720p", server = "S3"},
	{url = "https://cdn.example/auto.m3u8", quality = "Auto", server = "S4"}
}, 720)
eq(sorted[1].quality, "720p", "720p ranked #1 for Vita")
eq(sorted[2].quality, "480p", "480p ranked #2")
eq(sorted[3].quality, "Auto", "Auto ranked #3")
eq(sorted[4].quality, "1080p", "1080p deprioritized below 720p")

-- 5. Host extractor registry
Extractors.register("mockhost", function(url) return url:find("mockhost%.tv") ~= nil end, function(url)
	return {{url = "https://cdn.mockhost.tv/ep1/720.m3u8", quality = "720p", server = "MockHost", headers = {Referer = url}}}
end)
local res = Extractors.extract("https://mockhost.tv/e/abc123")
eq(#res, 1, "registered extractor matched")
eq(res[1].format, "hls", "format detected as hls")
eq(res[1].headers.Referer, "https://mockhost.tv/e/abc123", "Referer preserved")

-- 6. Generic packed JWPlayer HTML extraction + VTT subtitles
local embedHtml = [[
<script>
eval(function(p,a,c,k,e,d){return p}('0.1({2:[{3:"4://5.6.7/8/9.a"}],b:[{3:"4://5.6.7/8/c.d",e:"f"}]});',16,16,'jwplayer|setup|sources|file|https|cdn|filemoon|sx|hls|master|m3u8|tracks|en|vtt|label|English'.split('|'),0,{}))
</script>
]]
local extracted = Extractors.extractFromHtml(embedHtml, "https://filemoon.sx/e/xyz", {server = "Filemoon"})
eq(#extracted, 1, "1 HLS extracted from packed JWPlayer")
eq(extracted[1].url, "https://cdn.filemoon.sx/hls/master.m3u8", "unpacked HLS URL matches")
eq(extracted[1].headers.Referer, "https://filemoon.sx/e/xyz", "embed Referer attached")
eq(extracted[1].headers.Origin, "https://filemoon.sx", "Origin header attached")
eq(#extracted[1].subtitles, 1, "VTT subtitle extracted")
eq(extracted[1].subtitles[1].label, "English", "subtitle label preserved")

-- 7. StreamTape split robotlink extraction
local stHtml = [[<script>document.getElementById('robotlink').innerHTML = '//streamtape.com/get_video?id=' + 'xxxabc123&expires=999'.substring(3);</script>]]
local stRes = Extractors.parseStreamTapeHtml(stHtml, "https://streamtape.com/e/abc123")
eq(#stRes, 1, "StreamTape URL extracted")
eq(stRes[1].url, "https://streamtape.com/get_video?id=abc123&expires=999&stream=1", "StreamTape substring applied")

print("test_extractors.lua: ALL PASSED")
