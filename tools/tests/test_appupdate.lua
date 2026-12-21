-- Unit tests for Phase 6 In-App Self-Updater (appupdate.lua)
local root = arg and arg[1] or "."

local function eq(a, b, msg)
	if a ~= b then
		error((msg or "assertion failed") .. ": expected " .. tostring(b) .. ", got " .. tostring(a), 2)
	end
end

-- Minimal Vita runtime stubs for appupdate.lua
System = {
	doesFileExist = function() return false end,
	doesDirExist = function() return false end,
	deleteFile = function() end,
	createDirectory = function() end,
	rename = function() end,
	openFile = function() return nil end,
	sizeFile = function() return 0 end,
	closeFile = function() end,
	getFreeSpace = function() return 500 * 1024 * 1024 end,
	installApp = function() return true end,
	launchApp = function() end,
	exit = function() end
}
AppTools = { checkApp = function() return false end, removeApp = function() end }
RemoveDirectory = function() end
CopyFile = function() end
Timer = { new = function() return {} end, getTime = function() return 0 end }
Settings = { Language = "English", AppAutoUpdate = true }
Language = { English = { OTAKIO = { CHECKING = "Checking...", APP_UP_TO_DATE = "Up to date" } } }

dofile(root .. "/source/assets/libs/config.lua")
dofile(root .. "/source/assets/libs/appupdate.lua")

-- 1. Semantic version comparison
eq(AppUpdate.newer("1.0.0", "0.1.0"), true, "1.0.0 > 0.1.0")
eq(AppUpdate.newer("v1.0.1", "1.0.0"), true, "v1.0.1 > 1.0.0")
eq(AppUpdate.newer("1.0.0", "1.0.0"), false, "1.0.0 == 1.0.0")
eq(AppUpdate.newer("0.1.0", "1.0.0"), false, "0.1.0 < 1.0.0")
eq(AppUpdate.newer("1.2.0", "1.1.9"), true, "1.2.0 > 1.1.9")

-- 2. GitHub release asset selection (prefers Anikio-*.vpk)
local assets = {
	{ name = "SHA256SUMS.txt", browser_download_url = "https://example.com/SHA256SUMS.txt", size = 128 },
	{ name = "other-tool.vpk", browser_download_url = "https://example.com/other.vpk", size = 1024 },
	{ name = "Anikio-1.0.0.vpk", browser_download_url = "https://example.com/Anikio-1.0.0.vpk", size = 9000000 }
}
local picked = AppUpdate.pickAsset(assets)
eq(picked ~= nil, true, "picks a VPK asset")
eq(picked.name, "Anikio-1.0.0.vpk", "prefers Anikio-*.vpk over other VPKs")

local fallbackPicked = AppUpdate.pickAsset({
	{ name = "SHA256SUMS.txt", browser_download_url = "https://example.com/SHA256SUMS.txt" },
	{ name = "release.vpk", browser_download_url = "https://example.com/release.vpk" }
})
eq(fallbackPicked.name, "release.vpk", "falls back to any .vpk if no Anikio-* prefix")
eq(AppUpdate.pickAsset({ { name = "README.md", browser_download_url = "https://example.com/README.md" } }), nil, "returns nil when no VPK asset")

-- 3. param.sfo (PSF) parser against actual generated source/sce_sys/param.sfo
local fh = io.open(root .. "/source/sce_sys/param.sfo", "rb")
if fh then
	local sfo = fh:read("*a")
	fh:close()
	eq(AppUpdate.sfoValue(sfo, "TITLE_ID"), "ANIK00001", "reads TITLE_ID = ANIK00001 from param.sfo")
	eq(AppUpdate.sfoValue(sfo, "APP_VER") ~= nil, true, "reads APP_VER from param.sfo")
end
eq(AppUpdate.sfoValue("not-a-psf", "TITLE_ID"), nil, "rejects invalid PSF header")

print("test_appupdate.lua: ALL PASSED")
