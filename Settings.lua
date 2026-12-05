-- NaviLyrics settings panel (Esc > Options > AddOns > NaviLyrics, or /navi settings).

local ADDON_NAME, ns = ...

local floor, max, min = math.floor, math.max, math.min
local CHANNELS = { "SFX", "Master", "Ambience", "Dialog", "Music" }

local refreshers = {}   -- functions that reload each control from ns.db

local function Header(panel, text, x, y)
  local fs = panel:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  fs:SetPoint("TOPLEFT", x, y)
  fs:SetText(text)
  local line = panel:CreateTexture(nil, "ARTWORK")
  ns.SetColor(line, 1, 0.82, 0, 0.25)
  line:SetHeight(1)
  line:SetPoint("TOPLEFT", fs, "BOTTOMLEFT", 0, -4)
  line:SetWidth(290)
end

local function Label(panel, text, x, y, template)
  local fs = panel:CreateFontString(nil, "OVERLAY", template or "GameFontHighlightSmall")
  fs:SetPoint("TOPLEFT", x, y)
  fs:SetJustifyH("LEFT")
  fs:SetText(text)
  return fs
end

local function Check(panel, label, key, x, y, onChange)
  local cb = CreateFrame("CheckButton", nil, panel, "UICheckButtonTemplate")
  cb:SetSize(24, 24)
  cb:SetPoint("TOPLEFT", x - 2, y + 2)
  local fs = cb:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
  fs:SetPoint("LEFT", cb, "RIGHT", 2, 1)
  fs:SetText(label)
  cb:SetScript("OnClick", function(self)
    ns.db[key] = self:GetChecked() and true or false
    if onChange then onChange(ns.db[key]) end
  end)
  refreshers[#refreshers + 1] = function() cb:SetChecked(ns.db[key] and true or false) end
  return cb
end

-- Label on top, slider below with the value on its right.
local function SliderRow(panel, label, x, y, minV, maxV, step, get, set, fmt)
  Label(panel, label, x, y, "GameFontHighlight")
  local s = ns.CreateSlider(panel, 210, minV, maxV, step)
  s:SetPoint("TOPLEFT", x + 2, y - 20)
  local value = panel:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  value:SetPoint("LEFT", s, "RIGHT", 12, 0)
  s:SetScript("OnValueChanged", function(self, v, userInput)
    if userInput then set(v) end
    value:SetText(fmt(get()))
  end)
  refreshers[#refreshers + 1] = function() s:SetValue(get()); value:SetText(fmt(get())) end
  return s
end

local function Button(panel, text, x, y, width, onClick)
  local b = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
  b:SetSize(width, 24)
  b:SetPoint("TOPLEFT", x, y)
  b:SetText(text)
  if onClick then b:SetScript("OnClick", onClick) end
  return b
end

local function round(v, places)
  local m = 10 ^ (places or 0)
  return floor(v * m + 0.5) / m
end

function ns.CreateSettings()
  local panel = CreateFrame("Frame", "NaviLyricsSettingsPanel")
  panel.name = "NaviLyrics"
  ns.settingsPanel = panel

  local L, R = 16, 340

  local title = panel:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
  title:SetPoint("TOPLEFT", L, -16)
  title:SetText("NaviLyrics")
  Label(panel, "Music player with synced lyrics", L, -38, "GameFontDisableSmall")

  -----------------------------------------------------------------------
  -- Left: library
  -----------------------------------------------------------------------
  Header(panel, "Your music", L, -66)
  local status = Label(panel, "", L, -90, "GameFontHighlight")
  status:SetWidth(300)
  status:SetSpacing(3)
  refreshers[#refreshers + 1] = function()
    local synced, plain, none = 0, 0, 0
    for _, t in ipairs(ns.tracks) do
      if not t.lyrics or #t.lyrics == 0 then none = none + 1
      elseif t.synced then synced = synced + 1 else plain = plain + 1 end
    end
    status:SetText(("|cffffd100%d|r songs, %d artists, %d albums\n%d with synced lyrics, %d unsynced, %d without\n|cff888888Last updated: %s|r"):format(
      #ns.tracks, #ns.index.artists, #ns.index.albums, synced, plain, none,
      tostring(NaviLyricsLibrary and NaviLyricsLibrary.generated or "never")))
  end

  local help = Label(panel,
    "|cffffd100Adding or removing songs|r\n" ..
    "1. Close WoW (or leave it open).\n" ..
    "2. Run |cffffffffNaviLyrics Companion.exe|r from\n    Interface\\AddOns\\NaviLyrics\\companion\n" ..
    "3. Tick the artists, albums or songs you want and\n    click |cffffffffSend to WoW|r.\n" ..
    "4. Restart WoW to load the new songs.\n\n" ..
    "Lyrics come from .lrc files next to your songs\n(same name), or lyrics saved inside the song.\n\n" ..
    "|cffffd100In game|r\n" ..
    "/navi  -  show or hide the player\n" ..
    "/navi mini  -  mini player\n" ..
    "Library > click an artist, album or genre to play it,\nor > to open it.",
    L, -160)
  help:SetWidth(310)
  help:SetSpacing(2)

  -----------------------------------------------------------------------
  -- Right: sound, lyrics, window
  -----------------------------------------------------------------------
  Header(panel, "Sound", R, -66)
  SliderRow(panel, "Volume", R, -88, 0, 1, 0.05,
    function() return ns.GetVolume() end,
    function(v) ns.SetVolume(v) end,
    function(v) return floor(v * 100 + 0.5) .. "%" end)

  Label(panel, "Play music on the", R, -136, "GameFontHighlight")
  local chan = Button(panel, "", R + 120, -131, 96)
  Label(panel, "channel", R + 222, -136, "GameFontHighlight")
  chan:SetScript("OnClick", function(self)
    local wasPlaying = ns.state.playing
    local i = 1
    for k, c in ipairs(CHANNELS) do if c == ns.db.channel then i = k end end
    ns.db.channel = CHANNELS[i % #CHANNELS + 1]
    self:SetText(ns.db.channel)
    for _, fn in ipairs(refreshers) do fn() end
    ns.OnVolumeChanged()
    if wasPlaying then ns.msg("Channel changed: applies from the next song.") end
  end)
  ns.Tooltip(chan, "Which game sound channel the music uses; the volume slider changes that channel's volume.\n\n" ..
    "SFX (recommended): spell and combat sounds share the slider.\n" ..
    "Master: steadiest, but the slider changes the whole game's volume.\n" ..
    "Ambience: the game fades it when you change area.\n" ..
    "Dialog: NPC voices can cut the song off.\n" ..
    "Music: the game's own music can't be muted separately.")
  refreshers[#refreshers + 1] = function() chan:SetText(ns.db.channel) end

  Check(panel, "Mute the game's music while a song plays", "muteGameMusic", R, -168, function(on)
    if not on then ns.SetGameMusicMuted(false) elseif ns.state.playing then ns.SetGameMusicMuted(true) end
  end)

  Header(panel, "Lyrics", R, -206)
  SliderRow(panel, "Timing  |cff888888(+ = lines show earlier)|r", R, -228, -5, 5, 0.1,
    function() return ns.db.offset end,
    function(v) ns.db.offset = round(v, 1); ns.OnStateChanged() end,
    function(v) return (v > 0 and "+" or "") .. string.format("%.1fs", v) end)
  SliderRow(panel, "Text size", R, -274, 10, 32, 1,
    function() return ns.db.fontSize end,
    function(v) ns.db.fontSize = floor(v + 0.5); ns.ApplyAppearance() end,
    function(v) return tostring(floor(v + 0.5)) end)

  Header(panel, "Window", R, -322)
  SliderRow(panel, "Background opacity", R, -344, 0.2, 1, 0.05,
    function() return ns.db.opacity end,
    function(v) ns.db.opacity = round(v, 2); ns.ApplyAppearance() end,
    function(v) return floor(v * 100 + 0.5) .. "%" end)
  Check(panel, "Lock windows in place", "locked", R, -392, function() ns.ApplyAppearance() end)
  Check(panel, "Show the library next to the player", "showList", R, -418, function(on)
    if ns.ui.list then ns.ui.list:SetShown(on); ns.ui.libBtn:SetActive(on) end
  end)
  Check(panel, "Show the minimap button", "minimapShown", R, -444, function() ns.UpdateMinimapButton() end)
  Button(panel, "Full player", R, -478, 96, function() ns.SetMini(false) end)
  Button(panel, "Mini player", R + 100, -478, 96, function() ns.SetMini(true) end)
  Button(panel, "Reset position", R + 200, -478, 110, function()
    ns.db.point, ns.db.miniPoint = nil, nil
    ns.db.width, ns.db.height = ns.defaults.width, ns.defaults.height
    local f, m = ns.ui.frame, ns.ui.mini
    f:ClearAllPoints(); f:SetPoint("CENTER", UIParent, "CENTER", 200, 0); f:SetSize(ns.db.width, ns.db.height)
    m:ClearAllPoints(); m:SetPoint("CENTER", UIParent, "CENTER", 0, -200)
    ns.SetMini(ns.db.mini)
  end)

  panel:SetScript("OnShow", function()
    for _, fn in ipairs(refreshers) do fn() end
  end)

  if Settings and Settings.RegisterCanvasLayoutCategory then
    local category = Settings.RegisterCanvasLayoutCategory(panel, "NaviLyrics")
    Settings.RegisterAddOnCategory(category)
    ns.settingsCategory = category
  elseif InterfaceOptions_AddCategory then
    InterfaceOptions_AddCategory(panel)
  end
end

function ns.OpenSettings()
  if ns.settingsCategory and Settings and Settings.OpenToCategory then
    Settings.OpenToCategory(ns.settingsCategory:GetID())
  elseif InterfaceOptionsFrame_OpenToCategory then
    InterfaceOptionsFrame_OpenToCategory(ns.settingsPanel)
    InterfaceOptionsFrame_OpenToCategory(ns.settingsPanel)
  end
end
