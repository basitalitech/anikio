---Shared Video Host Extractor utilities, P.A.C.K.E.R. JS unpacker, and CryptoNative bridge.
---Site extensions return embed URLs or direct streams; Extractors resolves embed players
---into PS Vita-playable HLS (.m3u8) / MP4 stream candidates with headers and subtitles.
Extractors = {}

local registry = {}

-------------------------------------------------------------------------------
-- Base64 & RC4 (uses CryptoNative when present in Anikio's engine, else Lua)
-------------------------------------------------------------------------------

local B64_CHARS = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local B64_MAP = {}
for i = 1, #B64_CHARS do
	B64_MAP[B64_CHARS:byte(i)] = i - 1
end

---Decodes standard or URL-safe Base64 (with or without '=' padding).
function Extractors.base64Decode(str)
	if type(str) ~= "string" or str == "" then
		return ""
	end
	if CryptoNative and CryptoNative.base64Decode then
		local norm = str:gsub("%-", "+"):gsub("_", "/")
		local rem = #norm % 4
		if rem > 0 then
			norm = norm .. string.rep("=", 4 - rem)
		end
		return CryptoNative.base64Decode(norm)
	end
	local norm = str:gsub("%-", "+"):gsub("_", "/"):gsub("[^A-Za-z0-9+/]", "")
	local out = {}
	local i, n = 1, #norm
	while i <= n do
		local a = B64_MAP[norm:byte(i)] or 0
		local b = B64_MAP[norm:byte(i + 1)] or 0
		local c = norm:byte(i + 2) and B64_MAP[norm:byte(i + 2)] or nil
		local d = norm:byte(i + 3) and B64_MAP[norm:byte(i + 3)] or nil
		local triple = a * 262144 + b * 4096 + (c or 0) * 64 + (d or 0)
		out[#out + 1] = string.char(math.floor(triple / 65536) % 256)
		if c then
			out[#out + 1] = string.char(math.floor(triple / 256) % 256)
		end
		if d then
			out[#out + 1] = string.char(triple % 256)
		end
		i = i + 4
	end
	return table.concat(out)
end

---RC4 stream cipher (symmetric encrypt/decrypt). Uses CryptoNative.rc4 when present.
function Extractors.rc4(data, key)
	if type(data) ~= "string" or type(key) ~= "string" or #key == 0 then
		return ""
	end
	if CryptoNative and CryptoNative.rc4 then
		return CryptoNative.rc4(data, key)
	end
	local S = {}
	for i = 0, 255 do
		S[i] = i
	end
	local j = 0
	local klen = #key
	for i = 0, 255 do
		j = (j + S[i] + key:byte((i % klen) + 1)) % 256
		S[i], S[j] = S[j], S[i]
	end
	local out = {}
	local i = 0
	j = 0
	for n = 1, #data do
		i = (i + 1) % 256
		j = (j + S[i]) % 256
		S[i], S[j] = S[j], S[i]
		local k = S[(S[i] + S[j]) % 256]
		local b = data:byte(n)
		-- Pure-Lua XOR (LuaJIT bit.bxor when available)
		if bit and bit.bxor then
			out[n] = string.char(bit.bxor(b, k))
		else
			local res, p = 0, 1
			local x, y = b, k
			for _ = 1, 8 do
				local rx, ry = x % 2, y % 2
				if rx ~= ry then
					res = res + p
				end
				x = (x - rx) / 2
				y = (y - ry) / 2
				p = p * 2
			end
			out[n] = string.char(res)
		end
	end
	return table.concat(out)
end

---AES decryption bridge to native OpenSSL EVP (required by encrypted anime embeds).
function Extractors.aesDecrypt(cipher, key, iv, mode)
	if CryptoNative and CryptoNative.aesDecrypt then
		return CryptoNative.aesDecrypt(cipher, key, iv or "", mode or "cbc")
	end
	return nil, "CryptoNative.aesDecrypt requires the Anikio native engine"
end

-------------------------------------------------------------------------------
-- Dean Edwards P.A.C.K.E.R. JS unpacker (eval(function(p,a,c,k,e,d)...))
-------------------------------------------------------------------------------

local ALPHABET = "0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ"

local function toBase(num, radix)
	if num == 0 then
		return "0"
	end
	local digits = {}
	local n = num
	while n > 0 do
		local rem = n % radix
		digits[#digits + 1] = ALPHABET:sub(rem + 1, rem + 1)
		n = math.floor(n / radix)
	end
	local out = {}
	for i = #digits, 1, -1 do
		out[#out + 1] = digits[i]
	end
	return table.concat(out)
end

---Unpacks standard Dean Edwards packed JS payloads commonly used by anime embed hosts.
---Returns the unpacked script string, or nil if `src` is not a packed block.
function Extractors.unpackPacker(src)
	if type(src) ~= "string" then
		return nil
	end
	local payload, radixStr, countStr, symtab =
		src:match("}%s*%(%s*'([^']-)'%s*,%s*(%d+)%s*,%s*(%d+)%s*,%s*'([^']-)'%.split%('|'%)")
	if not payload then
		payload, radixStr, countStr, symtab =
			src:match('}%s*%(%s*"([^"]-)"%s*,%s*(%d+)%s*,%s*(%d+)%s*,%s*"([^"]-)"%.split%(\'|"%)|')
	end
	if not payload then
		return nil
	end
	local radix = tonumber(radixStr) or 36
	local count = tonumber(countStr) or 0
	if radix < 2 or radix > 62 then
		return nil
	end
	local words = {}
	local idx = 0
	for word in (symtab .. "|"):gmatch("(.-)|") do
		words[idx] = word
		idx = idx + 1
	end
	local dict = {}
	for c = count - 1, 0, -1 do
		local key = toBase(c, radix)
		local val = words[c]
		if val and val ~= "" then
			dict[key] = val
		end
	end
	local unpacked = payload:gsub("%f[%w_]([%w_]+)%f[^%w_]", function(tok)
		return dict[tok] or tok
	end)
	-- Unescape common JS escapes in single-quoted packed payloads
	unpacked = unpacked:gsub("\\'", "'"):gsub('\\"', '"'):gsub("\\\\", "\\")
	return unpacked
end

-------------------------------------------------------------------------------
-- Stream Normalization, Vita Scoring & Host Extractor Registry
-------------------------------------------------------------------------------

local function parseHeight(quality, height)
	if type(height) == "number" and height > 0 then
		return height
	end
	if type(quality) == "string" then
		local h = quality:match("(%d+)[pP]")
		if h then
			return tonumber(h) or 0
		end
	end
	return 0
end

local function detectFormat(url, fmt)
	if type(fmt) == "string" and fmt ~= "" then
		return fmt:lower()
	end
	local low = (url or ""):lower()
	if low:find("%.m3u8") then
		return "hls"
	elseif low:find("%.mkv") then
		return "mkv"
	end
	return "mp4"
end

---Normalizes a raw stream entry returned by an extension or extractor.
function Extractors.normalizeStream(entry)
	if type(entry) == "string" then
		entry = {url = entry}
	end
	if type(entry) ~= "table" or type(entry.url) ~= "string" or entry.url == "" then
		return nil
	end
	local h = parseHeight(entry.quality, entry.height)
	return {
		url = entry.url,
		quality = entry.quality or (h > 0 and (h .. "p") or "Auto"),
		height = h,
		format = detectFormat(entry.url, entry.format),
		server = entry.server or "Default",
		subOrDub = entry.subOrDub or "sub",
		headers = entry.headers or {},
		subtitles = entry.subtitles or {}
	}
end

---Scores a stream candidate for PS Vita playback (higher is better).
---Prefers <= maxHeight (default 720p), then highest height up to maxHeight, then HLS/MP4.
function Extractors.scoreForVita(stream, maxHeight)
	maxHeight = maxHeight or (Config and Config.MAX_VIDEO_HEIGHT) or 720
	local h = stream.height or 0
	local score = 0
	if h == 0 then
		score = 500 -- Auto / master HLS playlist (will select <= 720p variant)
	elseif h <= maxHeight then
		score = 1000 + h
	else
		-- Above Vita's sweet spot (e.g. 1080p): still playable if H.264 L4.1, but deprioritize
		score = 400 - math.min(300, h - maxHeight)
	end
	if stream.format == "hls" or stream.format == "mp4" then
		score = score + 20
	end
	return score
end

---Normalizes and sorts stream candidates best-first for PS Vita.
function Extractors.sortStreams(streams, maxHeight)
	local out = {}
	for _, s in ipairs(streams or {}) do
		local norm = Extractors.normalizeStream(s)
		if norm then
			out[#out + 1] = norm
		end
	end
	table.sort(out, function(a, b)
		local sa, sb = Extractors.scoreForVita(a, maxHeight), Extractors.scoreForVita(b, maxHeight)
		if sa ~= sb then
			return sa > sb
		end
		return (a.server or "") < (b.server or "")
	end)
	return out
end

---Registers a shared video host extractor (matchFn(url) -> bool, extractFn(url, opts) -> streams[]).
function Extractors.register(name, matchFn, extractFn)
	for i, e in ipairs(registry) do
		if e.name == name then
			registry[i] = {name = name, match = matchFn, extract = extractFn}
			return
		end
	end
	registry[#registry + 1] = {name = name, match = matchFn, extract = extractFn}
end

---Resolves an embed URL through registered host extractors.
function Extractors.extract(embedUrl, opts)
	if type(embedUrl) ~= "string" or embedUrl == "" then
		return {}
	end
	for _, e in ipairs(registry) do
		local ok, matched = pcall(e.match, embedUrl)
		if ok and matched then
			local suc, streams = pcall(e.extract, embedUrl, opts or {})
			if suc and type(streams) == "table" then
				return Extractors.sortStreams(streams, opts and opts.maxHeight)
			end
		end
	end
	-- Direct stream URL passthrough
	if embedUrl:lower():find("%.m3u8") or embedUrl:lower():find("%.mp4") or embedUrl:lower():find("%.mkv") then
		return Extractors.sortStreams({{url = embedUrl, server = opts and opts.server or "Direct", headers = opts and opts.headers}}, opts and opts.maxHeight)
	end
	return {}
end

return Extractors
