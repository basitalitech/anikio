utf8ascii = {
	["А"] = "%%C0",
	["Б"] = "%%C1",
	["В"] = "%%C2",
	["Г"] = "%%C3",
	["Д"] = "%%C4",
	["Е"] = "%%C5",
	["Ё"] = "%%A8",
	["Ж"] = "%%C6",
	["З"] = "%%C7",
	["И"] = "%%C8",
	["Й"] = "%%C9",
	["К"] = "%%CA",
	["Л"] = "%%CB",
	["М"] = "%%CC",
	["Н"] = "%%CD",
	["О"] = "%%CE",
	["П"] = "%%CF",
	["Р"] = "%%D0",
	["С"] = "%%D1",
	["Т"] = "%%D2",
	["У"] = "%%D3",
	["Ф"] = "%%D4",
	["Х"] = "%%D5",
	["Ц"] = "%%D6",
	["Ч"] = "%%D7",
	["Ш"] = "%%D8",
	["Щ"] = "%%D9",
	["Ъ"] = "%%DA",
	["Ы"] = "%%DB",
	["Ь"] = "%%DC",
	["Э"] = "%%DD",
	["Ю"] = "%%DE",
	["Я"] = "%%DF",
	["а"] = "%%E0",
	["б"] = "%%E1",
	["в"] = "%%E2",
	["г"] = "%%E3",
	["д"] = "%%E4",
	["е"] = "%%E5",
	["ё"] = "%%B8",
	["ж"] = "%%E6",
	["з"] = "%%E7",
	["и"] = "%%E8",
	["й"] = "%%E9",
	["к"] = "%%EA",
	["л"] = "%%EB",
	["м"] = "%%EC",
	["н"] = "%%ED",
	["о"] = "%%EE",
	["п"] = "%%EF",
	["р"] = "%%F0",
	["с"] = "%%F1",
	["т"] = "%%F2",
	["у"] = "%%F3",
	["ф"] = "%%F4",
	["х"] = "%%F5",
	["ц"] = "%%F6",
	["ч"] = "%%F7",
	["ш"] = "%%F8",
	["щ"] = "%%F9",
	["ъ"] = "%%FA",
	["ы"] = "%%FB",
	["ь"] = "%%FC",
	["э"] = "%%FD",
	["ю"] = "%%FE",
	["я"] = "%%FF"
}

---Folder/file key safe on every file system: bytes outside ASCII (Japanese, Chinese, Cyrillic links) become hex.
---ASCII keys are returned unchanged, so existing libraries keep their folders.
function AsciiKey(s)
	return (string.gsub(s, "[\128-\255]", function(c)
		return string.format("%02x", string.byte(c))
	end))
end

function it_utf8(str)
	return string.gmatch(str, "([%z\1-\127\194-\244][\128-\191]*)")
end

local rawsub, rawfind = string.rawsub, string.find

---UTF-8 aware string.sub: the same rules as Lua's (characters i to j, negative positions counted from the end),
---but counting characters instead of bytes, so a cut never splits a multi-byte character. ASCII strings go
---straight to C. Otakio's own code uses string.rawsub for byte offsets.
---(NOBORU's version read j as a count of characters after i and ignored negative values: an extension written in
---plain Lua, like `s:sub(1, -2)`, got the whole string back.)
function string.sub(str, i, j)
	i, j = i or 1, j or -1
	if not rawfind(str, "[\128-\255]") then
		return rawsub(str, i, j)
	end
	local chars = {}
	for c in it_utf8(str) do
		chars[#chars + 1] = c
	end
	local n = #chars
	if i < 0 then
		i = math.max(n + i + 1, 1)
	elseif i == 0 then
		i = 1
	end
	if j < 0 then
		j = n + j + 1
	elseif j > n then
		j = n
	end
	if i > j then
		return ""
	end
	return table.concat(chars, "", i, j)
end

---@param t table
---@return string
---Converts table to string
function table.serialize(t, fast)
	local concat = table.concat
	local type = type
	-- inside a coroutine (background saves) big tables give the frame back every few hundred entries
	local canYield = coroutine.running() ~= nil
	local entries = 0
	-- Escape every control character: descriptions with "\r\n" used to produce
	-- files that `load` could not read back (broken chapter caches / libraries).
	local function quote(str)
		return '"' .. str:gsub('[%c"\\]', function(c)
			if c == '"' then
				return '\\"'
			elseif c == "\\" then
				return "\\\\"
			elseif c == "\n" then
				return "\\n"
			end
			return "\\" .. string.byte(c)
		end) .. '"'
	end
	local function serialize(_t, _tab)
		local P = {}
		for k, v in pairs(_t) do
			entries = entries + 1
			if canYield and entries % 400 == 0 then
				coroutine.yield(false)
			end
			local key
			if type(k) == "string" then
				if fast or not k:find("^[%a_][%w_]-$") then
					key = "[" .. quote(k) .. "] = "
				else
					key = k .. " = "
				end
			else
				key = "[" .. k .. "] = "
			end
			if type(v) == "string" then
				P[#P + 1] = key .. quote(v)
			elseif type(v) == "table" then
				P[#P + 1] = key .. serialize(v, _tab + 1)
			elseif type(v) == "number" then
				-- nan/inf are not valid Lua literals
				P[#P + 1] = key .. ((v ~= v or v == math.huge or v == -math.huge) and "0" or tostring(v))
			elseif type(v) == "boolean" then
				P[#P + 1] = key .. tostring(v)
			else
				P[#P + 1] = key .. '"' .. tostring(v) .. '"'
			end
		end
		return #P > 0 and "{\n" .. string.rep("\t", _tab) .. concat(P, ",\n" .. string.rep("\t", _tab)) .. "\n" .. string.rep("\t", _tab - 1) .. "}" or "{ }"
	end
	return serialize(t, 1)
end

function table.next(old_value, values)
	local found = false
	for i = 1, #values do
		if found then
			return values[i]
		else
			found = old_value == values[i]
		end
	end
	return values[1]
end

---@param t table
---Reverses table
function table.reverse(t)
	local i, j = 1, #t
	while i < j do
		t[i], t[j] = t[j], t[i]
		i = i + 1
		j = j - 1
	end
end

---@param t table
---@return table
---Creates copyied table
function table.clone(t)
	local pairs = pairs
	local type = type
	local function clone(_t)
		local new_t = {}
		for k, v in pairs(_t) do
			if type(v) == "table" then
				new_t[k] = clone(v)
			else
				new_t[k] = v
			end
		end
		return new_t
	end
	return clone(t)
end

local a2u8 = {
	[128] = "\208\130",
	[129] = "\208\131",
	[130] = "\226\128\154",
	[131] = "\209\147",
	[132] = "\226\128\158",
	[133] = "\226\128\166",
	[134] = "\226\128\160",
	[135] = "\226\128\161",
	[136] = "\226\130\172",
	[137] = "\226\128\176",
	[138] = "\208\137",
	[139] = "\226\128\185",
	[140] = "\208\138",
	[141] = "\208\140",
	[142] = "\208\139",
	[143] = "\208\143",
	[144] = "\209\146",
	[145] = "\226\128\152",
	[146] = "\226\128\153",
	[147] = "\226\128\156",
	[148] = "\226\128\157",
	[149] = "\226\128\162",
	[150] = "\226\128\147",
	[151] = "\226\128\148",
	[152] = "\194\152",
	[153] = "\226\132\162",
	[154] = "\209\153",
	[155] = "\226\128\186",
	[156] = "\209\154",
	[157] = "\209\156",
	[158] = "\209\155",
	[159] = "\209\159",
	[160] = "\194\160",
	[161] = "\209\142",
	[162] = "\209\158",
	[163] = "\208\136",
	[164] = "\194\164",
	[165] = "\210\144",
	[166] = "\194\166",
	[167] = "\194\167",
	[168] = "\208\129",
	[169] = "\194\169",
	[170] = "\208\132",
	[171] = "\194\171",
	[172] = "\194\172",
	[173] = "\194\173",
	[174] = "\194\174",
	[175] = "\208\135",
	[176] = "\194\176",
	[177] = "\194\177",
	[178] = "\208\134",
	[179] = "\209\150",
	[180] = "\210\145",
	[181] = "\194\181",
	[182] = "\194\182",
	[183] = "\194\183",
	[184] = "\209\145",
	[185] = "\226\132\150",
	[186] = "\209\148",
	[187] = "\194\187",
	[188] = "\209\152",
	[189] = "\208\133",
	[190] = "\209\149",
	[191] = "\209\151"
}

local byte = string.byte
local char = string.char

-- AnsiToUtf8 and u8c are globals of the NOBORU parser API: legacy parsers (ux0:data/anikio/parsers) call them
function AnsiToUtf8(s)
	local r, b = {}, nil
	for i = 1, s and #s or 0 do
		b = byte(s, i)
		if b < 128 then
			r[#r + 1] = char(b)
		else
			if b > 239 then
				r[#r + 1] = "\209"
				r[#r + 1] = char(b - 112)
			elseif b > 191 then
				r[#r + 1] = "\208"
				r[#r + 1] = char(b - 48)
			elseif a2u8[b] then
				r[#r + 1] = a2u8[b]
			else
				r[#r + 1] = "_"
			end
		end
	end
	return table.concat(r)
end

function u8c(code)
	if code <= 0x7F then
		return char(code)
	elseif code <= 0x7FF then
		return char(0xC0 + math.floor(code / 0x40), 0x80 + (code % 0x40))
	elseif code <= 0xFFFF then
		return char(0xE0 + math.floor(code / 0x1000), 0x80 + (math.floor(code / 0x40) % 0x40), 0x80 + (code % 0x40))
	elseif code <= 0x10FFFF then
		local b3 = 0x80 + (code % 0x40)
		code = math.floor(code / 0x40)
		local b2 = 0x80 + (code % 0x40)
		code = math.floor(code / 0x40)
		local b1 = 0x80 + (code % 0x40)
		code = math.floor(code / 0x40)
		local b0 = 0xF0 + code
		return char(b0, b1, b2, b3)
	end
end

---@param time number @ in range of [0..1]
---Function to get easing value in range [0..1]
function EaseInOutCubic(time)
	return time < 0.5 and 4 * time * time * time or (time - 1) * (2 * time - 2) * (2 * time - 2) + 1
end

---@param x number
---@return number
---Returns sign of number `x`
function math.sign(x)
	return x > 0 and 1 or x < 0 and -1 or 0
end

function CloneColorWithNewAlpha(color, new_alpha)
	return Color.new(Color.getR(color), Color.getG(color), Color.getB(color), new_alpha)
end

---@param str string
---@return table
---Breaks text into lines
function ToLines(str)
	if string.rawsub(str, -1) ~= "\n" then
		str = str .. "\n"
	end
	local lines = {}
	for line in str:gmatch("(.-)\n") do
		lines[#lines + 1] = line
	end
	return lines
end
