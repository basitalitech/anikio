-- Unit tests for Phase 4A Local Video Library Importer (import.lua)
local root = arg and arg[1] or "."

local function eq(a, b, msg)
	if a ~= b then
		error((msg or "assertion failed") .. ": expected " .. tostring(b) .. ", got " .. tostring(a), 2)
	end
end

local fakeFS = {
	["ux0:data/anikio/import/"] = {
		{ name = "Frieren", directory = true, size = 0 }
	},
	["ux0:data/anikio/import/Frieren/"] = {
		{ name = "Episode 10.mp4", directory = false, size = 120000000 },
		{ name = "Episode 2.mp4", directory = false, size = 110000000 },
		{ name = "Episode 2.vtt", directory = false, size = 2000 },
		{ name = "Episode 2.en.srt", directory = false, size = 2500 },
		{ name = "Episode 1.mkv", directory = false, size = 130000000 },
		{ name = "cover.jpg", directory = false, size = 50000 }
	}
}

local fakeFiles = {
	["ux0:data/anikio/import/Frieren/Episode 2.vtt"] = "WEBVTT\n\n00:00:01.000 --> 00:00:03.000\nDefault VTT\n",
	["ux0:data/anikio/import/Frieren/Episode 2.en.srt"] = "1\n00:00:01,000 --> 00:00:03,000\nEnglish SRT\n"
}

System = {
	listDirectory = function(path)
		if path:sub(-1) ~= "/" then path = path .. "/" end
		local src = fakeFS[path] or {}
		local copy = {}
		for i, v in ipairs(src) do
			copy[i] = { name = v.name, directory = v.directory, size = v.size }
		end
		return copy
	end,
	doesDirExist = function(path)
		if path == "uma0:" then return false end
		return fakeFS[path] ~= nil or fakeFS[path .. "/"] ~= nil
	end
}
FS = {
	read = function(path) return fakeFiles[path] end
}

MENU, READER, PLAYER = 0, 1, 2
AppMode = MENU
local loadedEps, loadedIdx = nil, nil
VideoPlayer = {
	load = function(eps, idx)
		loadedEps = eps
		loadedIdx = idx
		AppMode = PLAYER
	end
}

dofile(root .. "/source/assets/libs/import.lua")

eq(Import.isVideoFile("ep1.mp4"), true, "detects .mp4")
eq(Import.isVideoFile("ep2.MKV"), true, "detects .MKV case-insensitively")
eq(Import.isVideoFile("ep3.vtt"), false, "does not treat .vtt as video")
eq(Import.isSubtitleFile("ep3.srt"), true, "detects .srt subtitle")
eq(Import.naturalLess("Episode 2.mp4", "Episode 10.mp4"), true, "natural sort puts Ep 2 before Ep 10")

-- Enter Frieren folder
local rootList = Import.listDir()
eq(#rootList, 1, "lists Frieren directory")
Import.go(rootList[1])

local dirList = Import.listDir()
-- Index 1 is "...", followed by naturally sorted files
eq(dirList[1].name, "...", "parent entry at index 1")
eq(dirList[2].name, "Episode 1.mkv", "Episode 1.mkv sorted first")
eq(dirList[3].name, "Episode 2.mp4", "Episode 2.mp4 sorted before Episode 10.mp4")

-- Open Episode 2.mp4 -> launches VideoPlayer with all 3 episodes + 2 sidecar subs on Ep 2
Import.go(dirList[3])
eq(AppMode, PLAYER, "switches to PLAYER mode")
eq(#loadedEps, 3, "passes all 3 sibling episodes")
eq(loadedIdx, 2, "selects Episode 2 (index 2)")
eq(loadedEps[1].Name, "Episode 1", "Ep 1 title")
eq(loadedEps[2].Name, "Episode 2", "Ep 2 title")
eq(loadedEps[3].Name, "Episode 10", "Ep 10 title")
eq(#loadedEps[2].Streams[1].subtitles, 2, "matches both .vtt and .en.srt sidecar subtitles")
eq(loadedEps[2].Streams[1].subtitles[1].label, "Default", "exact basename sub labeled Default")
eq(loadedEps[2].Streams[1].subtitles[2].lang, "en", "language-tagged sub extracts lang 'en'")

print("test_import_video.lua: ALL PASSED")
