---Anikio global configuration
Config = {
	APP_NAME = "Anikio",
	VERSION = 1.0,
	VERSION_NAME = "1.0.0-rc1",
	TITLE_ID = "ANIK00001",
	-- helper title that installs updates while Anikio is closed (source/updater/)
	UPDATER_TITLE_ID = "ANIK00002",
	DATA = "ux0:data/anikio/",
	-- Engine API level exposed to extensions (index.json "minEngine")
	ENGINE_LEVEL = 1,
	-- The app ships without extensions. Sources come from extension repositories the user adds
	-- (Extensions > Select > Add repository). Test builds may bundle a catalog in app0:repo/.
	OFFICIAL_REPO_URL = "",
	-- Extension repository the first-run setup offers to add (only when the user picks "Install recommended sources")
	EXTENSIONS_REPO = "basitalitech/anikio-extensions",
	BUILTIN_REPO = "app0:repo/",
	-- App updates: latest GitHub release of this repository (its .vpk asset)
	GITHUB_REPO = "basitalitech/anikio",
	-- Image proxy used to convert poster/cover formats the Vita can't decode
	IMAGE_PROXY = "https://wsrv.nl/?url=%s&output=jpg&q=85&we",
	IMAGE_PROXIES = {"https://wsrv.nl/?url=%s&output=jpg&q=85&we", "https://images.weserv.nl/?url=%s&output=jpg&q=85&we"},
	-- Playback defaults (PS Vita 960x544 qHD, H.264 L4.1 hardware decode)
	MAX_VIDEO_HEIGHT = 720,
	DEFAULT_VIDEO_HEIGHT = 720,
	SKIP_INTRO_SECONDS = 85,
	SEEK_STEP_SECONDS = 10,
	WATCHED_THRESHOLD = 0.85,
	-- Layout
	RAIL_WIDTH = 84,
	SCREEN_W = 960,
	SCREEN_H = 544
}
