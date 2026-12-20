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

print("test_extractors.lua: ALL PASSED")
