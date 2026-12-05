-- NaviLyrics windows: full player (lyrics), library browser, mini player.

local ADDON_NAME, ns = ...

local floor, max, min, abs = math.floor, math.max, math.min, math.abs

local HEADER_H = 58
local FOOTER_H = 92
local LINE_GAP = 10
local LIST_W = 310
local ROW_H = 34
local AR, AG, AB = 1, 0.82, 0   -- accent (gold)

---------------------------------------------------------------------------
-- Widget helpers
---------------------------------------------------------------------------
local function SetColor(tex, r, g, b, a)
  if tex.SetColorTexture then tex:SetColorTexture(r, g, b, a or 1) else tex:SetTexture(r, g, b, a or 1) end
end
ns.SetColor = SetColor

local function AddBorder(f, r, g, b, a)
  local function edge(p1, p2, horizontal)
    local t = f:CreateTexture(nil, "BORDER")
    SetColor(t, r, g, b, a)
    t:SetPoint(p1)
    t:SetPoint(p2)
    if horizontal then t:SetHeight(1) else t:SetWidth(1) end
  end
  edge("TOPLEFT", "TOPRIGHT", true)
  edge("BOTTOMLEFT", "BOTTOMRIGHT", true)
  edge("TOPLEFT", "BOTTOMLEFT", false)
  edge("TOPRIGHT", "BOTTOMRIGHT", false)
end

local function Panel(name, parent)
  local f = CreateFrame("Frame", name, parent)
  f.bg = f:CreateTexture(nil, "BACKGROUND")
  f.bg:SetAllPoints()
  SetColor(f.bg, 0.05, 0.05, 0.07, 1)
  AddBorder(f, 1, 1, 1, 0.12)
  return f
end

local function Separator(f, y, fromBottom)
  local t = f:CreateTexture(nil, "BORDER")
  SetColor(t, 1, 1, 1, 0.08)
  t:SetHeight(1)
  if fromBottom then
    t:SetPoint("BOTTOMLEFT", 1, y); t:SetPoint("BOTTOMRIGHT", -1, y)
  else
    t:SetPoint("TOPLEFT", 1, -y); t:SetPoint("TOPRIGHT", -1, -y)
  end
  return t
end

local function FlatButton(parent, label, w, h, onClick, accent)
  local b = CreateFrame("Button", nil, parent)
  b:SetSize(w, h)
  b.bg = b:CreateTexture(nil, "BACKGROUND")
  b.bg:SetAllPoints()
  local hl = b:CreateTexture(nil, "HIGHLIGHT")
  hl:SetAllPoints()
  SetColor(hl, 1, 1, 1, 0.08)
  b.text = b:CreateFontString(nil, "OVERLAY", accent and "GameFontNormal" or "GameFontHighlightSmall")
  b.text:SetPoint("CENTER")
  b.text:SetText(label)
  b:SetScript("OnClick", onClick)
  b:SetScript("OnMouseDown", function(self) self.text:SetPoint("CENTER", 1, -1) end)
  b:SetScript("OnMouseUp", function(self) self.text:SetPoint("CENTER", 0, 0) end)
  function b:SetActive(on)
    if on then
      SetColor(self.bg, AR, AG, AB, accent and 0.9 or 0.22)
      if accent then self.text:SetTextColor(0, 0, 0) else self.text:SetTextColor(AR, AG, AB) end
    else
      SetColor(self.bg, 1, 1, 1, 0.07)
      self.text:SetTextColor(1, 1, 1)
    end
  end
  function b:SetLabel(t) self.text:SetText(t) end
  b:SetActive(accent)
  return b
end

local function Tooltip(widget, text)
  widget:HookScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_TOP")
    GameTooltip:SetText(type(text) == "function" and text() or text, 1, 1, 1, 1, true)
    GameTooltip:Show()
  end)
  widget:HookScript("OnLeave", function() GameTooltip:Hide() end)
end
ns.Tooltip = Tooltip

-- Flat horizontal slider. Set OnValueChanged(self, value, userInput) yourself.
function ns.CreateSlider(parent, width, minV, maxV, step)
  local s = CreateFrame("Slider", nil, parent)
  s:SetOrientation("HORIZONTAL")
  s:SetSize(width, 16)
  s:SetMinMaxValues(minV, maxV)
  s:SetValueStep(step)
  if s.SetObeyStepOnDrag then s:SetObeyStepOnDrag(true) end
  s:EnableMouse(true)
  s:EnableMouseWheel(true)
  s:SetHitRectInsets(0, 0, -4, -4)
  local track = s:CreateTexture(nil, "BACKGROUND")
  SetColor(track, 1, 1, 1, 0.15)
  track:SetHeight(4)
  track:SetPoint("LEFT")
  track:SetPoint("RIGHT")
  local fill = s:CreateTexture(nil, "ARTWORK")
  SetColor(fill, AR, AG, AB, 1)
  fill:SetHeight(4)
  fill:SetPoint("LEFT", track, "LEFT")
  local thumb = s:CreateTexture(nil, "OVERLAY")
  SetColor(thumb, 1, 1, 1, 1)
  thumb:SetSize(8, 14)
  s:SetThumbTexture(thumb)
  local function updateFill()
    local lo, hi = s:GetMinMaxValues()
    local f = hi > lo and (s:GetValue() - lo) / (hi - lo) or 0
    fill:SetWidth(max(1, f * s:GetWidth()))
  end
  s:HookScript("OnValueChanged", updateFill)
  s:HookScript("OnSizeChanged", updateFill)
  s:SetScript("OnMouseWheel", function(self, d)
    local v = self:GetValue() + d * step
    self:SetValue(v)
    local handler = self:GetScript("OnValueChanged")
    if handler then handler(self, self:GetValue(), true) end
  end)
  updateFill()
  return s
end

---------------------------------------------------------------------------
-- State
---------------------------------------------------------------------------
local ui = {}
ns.ui = ui

local lyricFont = CreateFont("NaviLyricsLyricFont")
local lineFS, linePos = {}, {}
local layoutTrack, layoutDone = nil, false
local scrollY, targetY, curLine, snap = 0, 0, -1, true

local function ApplyFont()
  local path, _, flags = GameFontHighlight:GetFont()
  lyricFont:SetFont(path, ns.db.fontSize, flags or "")
  lyricFont:SetShadowOffset(1, -1)
  lyricFont:SetShadowColor(0, 0, 0, 1)
end

local function SavePoint(f, key)
  local point, _, relPoint, x, y = f:GetPoint()
  ns.db[key] = { point, relPoint, x, y }
end

local function RestorePoint(f, key, defX, defY)
  local p = ns.db[key]
  f:ClearAllPoints()
  if p then f:SetPoint(p[1], UIParent, p[2], p[3], p[4]) else f:SetPoint("CENTER", UIParent, "CENTER", defX, defY) end
end

local function MakeMovable(f, key)
  f:SetClampedToScreen(true)
  f:SetMovable(true)
  f:EnableMouse(true)
  f:RegisterForDrag("LeftButton")
  f:SetScript("OnDragStart", function(self) if not ns.db.locked then self:StartMoving() end end)
  f:SetScript("OnDragStop", function(self) self:StopMovingOrSizing(); SavePoint(self, key) end)
end

---------------------------------------------------------------------------
-- Lyrics view
---------------------------------------------------------------------------
local function LayoutLyrics()
  local t = ns.CurrentTrack()
  layoutTrack, layoutDone = t, true
  local lines = t and t.lyrics
  for _, fs in ipairs(lineFS) do fs:Hide() end
  wipe(linePos)
  curLine, snap = -1, true

  if not lines or #lines == 0 then
    local text
    if t then text = "No lyrics for this song"
    elseif #ns.tracks > 0 then text = #ns.tracks .. " songs ready\n\nPress Play, or open the Library to pick\nan artist, album or genre"
    else text = "No songs yet\n\nRun NaviLyrics Companion.exe from\nInterface\\AddOns\\NaviLyrics\\companion,\npick your songs, then restart WoW" end
    ui.message:SetText(text)
    ui.message:Show()
    return
  end
  ui.message:Hide()

  local w = ui.view:GetWidth() - 20
  local y = 0
  for i, line in ipairs(lines) do
    local fs = lineFS[i]
    if not fs then
      fs = ui.content:CreateFontString(nil, "OVERLAY")
      fs:SetJustifyH("CENTER")
      fs:SetWordWrap(true)
      lineFS[i] = fs
    end
    fs:SetFontObject(lyricFont)
    fs:SetWidth(w)
    fs:SetText(line[2] ~= "" and line[2] or ". . .")
    fs:ClearAllPoints()
    fs:SetPoint("TOP", ui.content, "TOP", 0, -y)
    local h = fs:GetStringHeight()
    if not h or h <= 0 then h = ns.db.fontSize + 2 end
    linePos[i] = { y, h }
    y = y + h + LINE_GAP
    fs:Show()
  end
  ui.content:SetSize(w, max(1, y))
end

local function ColorLines(t, idx)
  for i = 1, #linePos do
    local fs = lineFS[i]
    if i == idx then
      if t.synced then fs:SetTextColor(AR, AG, AB) else fs:SetTextColor(1, 1, 1) end
      fs:SetAlpha(1)
    elseif i < idx then
      fs:SetTextColor(1, 1, 1)
      fs:SetAlpha(0.3)
    else
      fs:SetTextColor(0.9, 0.9, 0.9)
      fs:SetAlpha(max(0.3, 0.75 - (i - idx - 1) * 0.08))
    end
  end
end

local function TargetFor(idx)
  local viewH = ui.view:GetHeight()
  local p = linePos[idx]
  if p then return p[1] + p[2] / 2 - viewH / 2 end
  return -viewH / 2 + 10
end

---------------------------------------------------------------------------
-- Library browser
---------------------------------------------------------------------------
-- A "view" is { title, items, back = previous view }. Items are either
--   songs:  { ti, name, sub, right, view }      click = play it (within this list)
--   groups: { group = true, name, sub, tracks, key, open() }  click = play all, ">" = open
local rows = {}
local currentView
local filtered = {}
local listOffset = 0

local function plural(n, word) return n .. " " .. word .. (n == 1 and "" or "s") end

local function SongsView(title, tracks, key, showAlbum)
  local v = { title = title, items = {}, tracks = tracks, key = key }
  for _, ti in ipairs(tracks) do
    local t = ns.tracks[ti]
    local sub = t.artist or ""
    if showAlbum and t.album then sub = sub .. "  |cff666666-|r  " .. t.album end
    v.items[#v.items + 1] = { ti = ti, name = t.title or "?", sub = sub, right = ns.FormatTime(t.duration), view = v }
  end
  return v
end

local function GroupItem(name, sub, tracks, key, open)
  return { group = true, name = name, sub = sub, tracks = tracks, key = key, open = open }
end

local function AlbumItem(al, showArtist)
  local key = "album:" .. al.artist .. "|" .. al.name
  local sub = (showArtist and (al.artist .. "  |cff666666-|r  ") or "") .. plural(#al.tracks, "song")
  return GroupItem(al.name, sub, al.tracks, key, function() return SongsView(al.name, al.tracks, key, false) end)
end

local function ArtistView(a)
  local v = { title = a.name, items = {} }
  v.items[1] = GroupItem("All songs", plural(#a.tracks, "song") .. " by " .. a.name, a.tracks, "artist:" .. a.name,
    function() return SongsView(a.name, a.tracks, "artist:" .. a.name, true) end)
  for _, al in ipairs(a.albums) do v.items[#v.items + 1] = AlbumItem(al, false) end
  return v
end

local function GenreView(g)
  local v = { title = g.name, items = {} }
  v.items[1] = GroupItem("All songs", plural(#g.tracks, "song") .. " in " .. g.name, g.tracks, "genre:" .. g.name,
    function() return SongsView(g.name, g.tracks, "genre:" .. g.name, true) end)
  for _, ga in ipairs(g.artists) do
    local key = "genre:" .. g.name .. "|" .. ga.name
    v.items[#v.items + 1] = GroupItem(ga.name, plural(#ga.tracks, "song"), ga.tracks, key,
      function() return SongsView(ga.name .. "  (" .. g.name .. ")", ga.tracks, key, true) end)
  end
  return v
end

local function RootView(tab)
  local idx = ns.index
  if tab == "songs" then
    local v = SongsView("All songs", idx.all, "all", true)
    return v
  end
  local v = { items = {} }
  if tab == "artists" then
    v.title = plural(#idx.artists, "artist")
    for _, a in ipairs(idx.artists) do
      v.items[#v.items + 1] = GroupItem(a.name, plural(#a.tracks, "song") .. ", " .. plural(#a.albums, "album"),
        a.tracks, "artist:" .. a.name, function() return ArtistView(a) end)
    end
  elseif tab == "albums" then
    v.title = plural(#idx.albums, "album")
    for _, al in ipairs(idx.albums) do v.items[#v.items + 1] = AlbumItem(al, true) end
  else
    v.title = plural(#idx.genres, "genre")
    for _, g in ipairs(idx.genres) do
      v.items[#v.items + 1] = GroupItem(g.name, plural(#g.tracks, "song") .. ", " .. plural(#g.artists, "artist"),
        g.tracks, "genre:" .. g.name, function() return GenreView(g) end)
    end
  end
  return v
end

local function RefreshList()
  if not ui.list or not currentView then return end
  local n = ui.visibleRows or 0
  local maxOff = max(0, #filtered - n)
  listOffset = min(max(0, listOffset), maxOff)
  local playingTi = ns.CurrentTrackIndex()
  local playingKey = ns.state.playing and ns.queueKey

  for r = 1, n do
    local row = rows[r]
    local item = filtered[listOffset + r]
    row.item = item
    if item then
      row.title:SetText(item.name)
      row.sub:SetText(item.sub or "")
      local active
      if item.group then
        row.open:Show()
        row.right:SetText("")
        active = (item.key == playingKey)
      else
        row.open:Hide()
        row.right:SetText(item.right or "")
        active = (item.ti == playingTi)
      end
      row.sel:SetShown(active)
      if active then row.title:SetTextColor(AR, AG, AB) else row.title:SetTextColor(1, 1, 1) end
      row:Show()
    else
      row:Hide()
    end
  end

  local track = ui.listTrack
  if #filtered > n and n > 0 then
    local th = track:GetHeight()
    local thumbH = max(20, th * n / #filtered)
    ui.listThumb:SetHeight(thumbH)
    ui.listThumb:SetPoint("TOP", track, "TOP", 0, -(th - thumbH) * (listOffset / maxOff))
    track:Show()
  else
    track:Hide()
  end

  ui.listEmpty:SetShown(#filtered == 0)
  ui.listEmpty:SetText(#ns.tracks == 0 and "No songs yet.\nUse NaviLyrics Companion.exe" or "Nothing matches")
end

local function FilterList()
  wipe(filtered)
  local q = ui.search and ui.search:GetText():lower() or ""
  for _, item in ipairs(currentView and currentView.items or {}) do
    if q == "" or (item.name .. " " .. (item.sub or "")):lower():find(q, 1, true) then
      filtered[#filtered + 1] = item
    end
  end
  RefreshList()
end

local function ShowView(v, keepSearch)
  currentView = v
  listOffset = 0
  ui.back:SetShown(v.back ~= nil)
  ui.viewTitle:ClearAllPoints()
  if v.back then
    ui.viewTitle:SetPoint("LEFT", ui.back, "RIGHT", 8, 0)
    ui.viewTitle:SetWidth(LIST_W - 160)
  else
    ui.viewTitle:SetPoint("LEFT", ui.list, "TOPLEFT", 12, -53)
    ui.viewTitle:SetWidth(LIST_W - 100)
  end
  ui.viewTitle:SetText(v.title or "")
  ui.playAll:SetShown(v.tracks ~= nil and #v.tracks > 0)
  if not keepSearch and ui.search:GetText() ~= "" then ui.search:SetText("") else FilterList() end
end

local function SelectTab(tab)
  ns.db.listTab = tab
  for name, b in pairs(ui.tabs) do b:SetActive(name == tab) end
  ShowView(RootView(tab))
end

local function OnRowClick(row)
  local item = row.item
  if not item then return end
  if item.group then
    ns.PlayList(item.tracks, item.name == "All songs" and currentView.title or item.name, item.key)
  else
    local v = item.view
    if ns.queueKey == v.key then ns.PlayTrack(item.ti) else ns.PlayList(v.tracks, v.title, v.key, item.ti) end
  end
end

local function OnRowOpen(btn)
  local item = btn:GetParent().item
  if not item or not item.open then return end
  local v = item.open()
  v.back = currentView
  ShowView(v)
end

local function LayoutListRows()
  local list = ui.list
  local available = list:GetHeight() - 122
  local n = max(1, floor(available / ROW_H))
  for r = 1, n do
    local row = rows[r]
    if not row then
      row = CreateFrame("Button", nil, list)
      row:SetHeight(ROW_H)
      row.sel = row:CreateTexture(nil, "BACKGROUND")
      row.sel:SetAllPoints()
      SetColor(row.sel, AR, AG, AB, 0.12)
      local hl = row:CreateTexture(nil, "HIGHLIGHT")
      hl:SetAllPoints()
      SetColor(hl, 1, 1, 1, 0.07)
      row.open = FlatButton(row, ">", 26, 26, OnRowOpen)
      row.open:SetPoint("RIGHT", -2, 0)
      Tooltip(row.open, "Open")
      row.right = row:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
      row.right:SetPoint("RIGHT", -6, 0)
      row.title = row:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
      row.title:SetPoint("TOPLEFT", 8, -4)
      row.title:SetPoint("RIGHT", -40, 0)
      row.title:SetJustifyH("LEFT")
      row.title:SetWordWrap(false)
      row.sub = row:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
      row.sub:SetPoint("TOPLEFT", row.title, "BOTTOMLEFT", 0, -3)
      row.sub:SetPoint("RIGHT", -40, 0)
      row.sub:SetJustifyH("LEFT")
      row.sub:SetWordWrap(false)
      row:SetScript("OnClick", OnRowClick)
      rows[r] = row
    end
    row:ClearAllPoints()
    row:SetPoint("TOPLEFT", list, "TOPLEFT", 6, -114 - (r - 1) * ROW_H)
    row:SetPoint("RIGHT", list, "RIGHT", -14, 0)
  end
  for r = n + 1, #rows do rows[r]:Hide() end
  ui.visibleRows = n
  RefreshList()
end

local function CreateList(f)
  local list = Panel(nil, f)
  ui.list = list
  list:SetPoint("TOPLEFT", f, "TOPRIGHT", 4, 0)
  list:SetPoint("BOTTOMLEFT", f, "BOTTOMRIGHT", 4, 0)
  list:SetWidth(LIST_W)
  list:EnableMouse(true)
  list:EnableMouseWheel(true)
  list:SetScript("OnMouseWheel", function(_, delta)
    listOffset = listOffset - delta * 3
    RefreshList()
  end)

  -- tabs
  ui.tabs = {}
  local tabDefs = { { "songs", "Songs" }, { "artists", "Artists" }, { "albums", "Albums" }, { "genres", "Genres" } }
  local tabW = floor((LIST_W - 20 - 3 * 4) / 4)
  for i, def in ipairs(tabDefs) do
    local b = FlatButton(list, def[2], tabW, 24, function() SelectTab(def[1]) end)
    b:SetPoint("TOPLEFT", 10 + (i - 1) * (tabW + 4), -10)
    ui.tabs[def[1]] = b
  end

  -- breadcrumb row
  ui.back = FlatButton(list, "<  Back", 60, 22, function()
    if currentView and currentView.back then ShowView(currentView.back) end
  end)
  ui.back:SetPoint("TOPLEFT", 10, -42)
  ui.viewTitle = list:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  ui.viewTitle:SetJustifyH("LEFT")
  ui.viewTitle:SetWordWrap(false)
  ui.playAll = FlatButton(list, "Play all", 64, 22, function()
    local v = currentView
    if v and v.tracks then ns.PlayList(v.tracks, v.title, v.key) end
  end)
  ui.playAll:SetPoint("TOPRIGHT", -12, -42)

  -- search
  local search = CreateFrame("EditBox", "NaviLyricsSearchBox", list, "InputBoxTemplate")
  ui.search = search
  search:SetAutoFocus(false)
  search:SetHeight(20)
  search:SetPoint("TOPLEFT", 16, -76)
  search:SetPoint("RIGHT", list, "RIGHT", -12, 0)
  search:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
  search:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
  local hint = search:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  hint:SetPoint("LEFT", 2, 0)
  hint:SetText("Search...")
  search:SetScript("OnTextChanged", function(self)
    hint:SetShown(self:GetText() == "")
    listOffset = 0
    FilterList()
  end)

  Separator(list, 106)

  ui.listEmpty = list:CreateFontString(nil, "OVERLAY", "GameFontDisable")
  ui.listEmpty:SetPoint("TOP", 0, -140)

  local track = CreateFrame("Frame", nil, list)
  ui.listTrack = track
  track:SetPoint("TOPRIGHT", -5, -114)
  track:SetPoint("BOTTOMRIGHT", -5, 8)
  track:SetWidth(4)
  local tbg = track:CreateTexture(nil, "BACKGROUND")
  tbg:SetAllPoints()
  SetColor(tbg, 1, 1, 1, 0.06)
  ui.listThumb = track:CreateTexture(nil, "OVERLAY")
  ui.listThumb:SetWidth(4)
  SetColor(ui.listThumb, 1, 1, 1, 0.35)

  list:SetScript("OnSizeChanged", LayoutListRows)
  list:SetShown(ns.db.showList)
  LayoutListRows()
  SelectTab(ui.tabs[ns.db.listTab] and ns.db.listTab or "artists")
end

---------------------------------------------------------------------------
-- Volume slider (shared by both windows)
---------------------------------------------------------------------------
local volumeSliders = {}

local function VolumeSlider(parent, width)
  local s = ns.CreateSlider(parent, width, 0, 1, 0.05)
  s:EnableMouseWheel(false)   -- scrolling over the window must never change the volume by accident
  s:SetScript("OnValueChanged", function(self, v, userInput)
    if userInput then ns.SetVolume(v) end
  end)
  Tooltip(s, function() return "Volume: " .. floor(ns.GetVolume() * 100 + 0.5) .. "%  (" .. ns.db.channel .. " sound channel)" end)
  volumeSliders[#volumeSliders + 1] = s
  return s
end

function ns.OnVolumeChanged(v)
  v = v or ns.GetVolume()
  for _, s in ipairs(volumeSliders) do
    if abs(s:GetValue() - v) > 0.001 then s:SetValue(v) end
  end
  if ui.volText then ui.volText:SetText(floor(v * 100 + 0.5) .. "%") end
end

---------------------------------------------------------------------------
-- Full player window
---------------------------------------------------------------------------
local function CreateMain()
  local db = ns.db
  local f = Panel("NaviLyricsFrame", UIParent)
  ui.frame = f
  f:SetSize(db.width, db.height)
  RestorePoint(f, "point", 200, 0)
  f:SetFrameStrata("MEDIUM")
  f:SetToplevel(true)
  MakeMovable(f, "point")
  f:SetResizable(true)
  if f.SetResizeBounds then f:SetResizeBounds(440, 330, 1100, 1200)
  elseif f.SetMinResize then f:SetMinResize(440, 330); f:SetMaxResize(1100, 1200) end
  f:SetScript("OnShow", function() layoutDone = false; ns.OnVolumeChanged() end)
  f:SetScript("OnHide", function(self) if not self:IsShown() and not ns.db.mini then ns.db.shown = false end end)

  -- header
  local closeBtn = FlatButton(f, "X", 22, 22, function() f:Hide() end)
  closeBtn:SetPoint("TOPRIGHT", -8, -8)
  Tooltip(closeBtn, "Close (music keeps playing). Type /navi to reopen.")
  local miniBtn = FlatButton(f, "_", 22, 22, function() ns.SetMini(true) end)
  miniBtn:SetPoint("RIGHT", closeBtn, "LEFT", -4, 0)
  Tooltip(miniBtn, "Mini player")
  local settingsBtn = FlatButton(f, "Settings", 60, 22, function() ns.OpenSettings() end)
  settingsBtn:SetPoint("RIGHT", miniBtn, "LEFT", -4, 0)
  ui.libBtn = FlatButton(f, "Library", 58, 22, function()
    ns.db.showList = not ns.db.showList
    ui.list:SetShown(ns.db.showList)
    ui.libBtn:SetActive(ns.db.showList)
  end)
  ui.libBtn:SetPoint("RIGHT", settingsBtn, "LEFT", -4, 0)
  ui.libBtn:SetActive(db.showList)

  ui.title = f:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
  ui.title:SetPoint("TOPLEFT", 14, -12)
  ui.title:SetPoint("RIGHT", ui.libBtn, "LEFT", -8, 0)
  ui.title:SetJustifyH("LEFT")
  ui.title:SetWordWrap(false)
  ui.title:SetTextColor(1, 1, 1)
  ui.artist = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  ui.artist:SetPoint("TOPLEFT", ui.title, "BOTTOMLEFT", 0, -5)
  ui.artist:SetPoint("RIGHT", f, "RIGHT", -14, 0)
  ui.artist:SetJustifyH("LEFT")
  ui.artist:SetWordWrap(false)
  ui.artist:SetTextColor(0.7, 0.7, 0.7)
  Separator(f, HEADER_H)

  -- lyrics
  local view = CreateFrame("Frame", nil, f)
  ui.view = view
  view:SetPoint("TOPLEFT", 8, -HEADER_H - 4)
  view:SetPoint("BOTTOMRIGHT", -8, FOOTER_H)
  if view.SetClipsChildren then view:SetClipsChildren(true) end
  ui.content = CreateFrame("Frame", nil, view)
  ui.content:SetSize(1, 1)
  ui.content:SetPoint("TOP", view, "TOP", 0, 0)
  ui.message = view:CreateFontString(nil, "OVERLAY", "GameFontDisable")
  ui.message:SetPoint("CENTER")
  ui.message:SetWidth(320)
  ui.message:SetSpacing(3)

  -- footer
  Separator(f, FOOTER_H, true)
  local bar = CreateFrame("StatusBar", nil, f)
  ui.bar = bar
  bar:SetPoint("BOTTOMLEFT", 16, FOOTER_H - 18)
  bar:SetPoint("BOTTOMRIGHT", -16, FOOTER_H - 18)
  bar:SetHeight(4)
  bar:SetStatusBarTexture("Interface\\Buttons\\WHITE8X8")
  bar:SetStatusBarColor(AR, AG, AB)
  bar:SetMinMaxValues(0, 1)
  local barBg = bar:CreateTexture(nil, "BACKGROUND")
  barBg:SetAllPoints()
  SetColor(barBg, 1, 1, 1, 0.12)
  ui.elapsed = f:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  ui.elapsed:SetPoint("TOPLEFT", bar, "BOTTOMLEFT", 0, -5)
  ui.total = f:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  ui.total:SetPoint("TOPRIGHT", bar, "BOTTOMRIGHT", 0, -5)
  ui.queue = f:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  ui.queue:SetPoint("TOP", bar, "BOTTOM", 0, -5)
  ui.queue:SetWidth(260)
  ui.queue:SetWordWrap(false)

  -- Controls row, left to right: [Shuffle] [<<] [Play] [>>]   Vol [=====slider=====] 80%
  ui.shuffle = FlatButton(f, "Shuffle", 62, 24, ns.ToggleShuffle)
  ui.shuffle:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 14, 17)
  local prev = FlatButton(f, "<<", 44, 30, ns.Prev)
  prev:SetPoint("LEFT", ui.shuffle, "RIGHT", 10, 0)
  Tooltip(prev, "Previous song")
  ui.play = FlatButton(f, "Play", 80, 30, ns.PlayOrStop, true)
  ui.play:SetPoint("LEFT", prev, "RIGHT", 6, 0)
  local nxt = FlatButton(f, ">>", 44, 30, ns.Next)
  nxt:SetPoint("LEFT", ui.play, "RIGHT", 6, 0)
  Tooltip(nxt, "Next song")

  -- the slider stretches to fill the space between the buttons and the percentage
  ui.volText = f:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  ui.volText:SetPoint("RIGHT", f, "BOTTOMRIGHT", -24, 29)
  ui.volText:SetWidth(32)
  ui.volText:SetJustifyH("RIGHT")
  local volLabel = f:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  volLabel:SetPoint("LEFT", nxt, "RIGHT", 14, 0)
  volLabel:SetText("Vol")
  local vol = VolumeSlider(f, 60)
  vol:SetPoint("LEFT", volLabel, "RIGHT", 8, 0)
  vol:SetPoint("RIGHT", ui.volText, "LEFT", -6, 0)

  -- resize grip
  local grip = CreateFrame("Button", nil, f)
  ui.grip = grip
  grip:SetSize(16, 16)
  grip:SetPoint("BOTTOMRIGHT", -2, 2)
  grip:SetNormalTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Up")
  grip:SetHighlightTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Highlight")
  grip:SetPushedTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Down")
  grip:SetScript("OnMouseDown", function() f:StartSizing("BOTTOMRIGHT") end)
  grip:SetScript("OnMouseUp", function()
    f:StopMovingOrSizing()
    ns.db.width, ns.db.height = floor(f:GetWidth()), floor(f:GetHeight())
    SavePoint(f, "point")
  end)
  f:SetScript("OnSizeChanged", function() layoutDone = false end)

  f:SetScript("OnUpdate", function(_, dt)
    local t = ns.CurrentTrack()
    if t ~= layoutTrack or not layoutDone then LayoutLyrics() end
    if t then
      local elapsed = ns.Elapsed()
      local dur = t.duration or 0
      bar:SetValue(dur > 0 and min(1, elapsed / dur) or 0)
      ui.elapsed:SetText(ns.FormatTime(elapsed))
      if #linePos > 0 then
        local idx = ns.LineIndex(t, elapsed)
        if idx ~= curLine then
          curLine = idx
          ColorLines(t, idx)
          targetY = TargetFor(idx)
          if snap then scrollY = targetY; snap = false end
        end
      end
    end
    if #linePos > 0 and abs(targetY - scrollY) > 0.3 then
      scrollY = scrollY + (targetY - scrollY) * min(1, dt * 9)
    end
    ui.content:SetPoint("TOP", view, "TOP", 0, scrollY)
  end)

  CreateList(f)
end

---------------------------------------------------------------------------
-- Mini player
---------------------------------------------------------------------------
local function CreateMini()
  local m = Panel("NaviLyricsMini", UIParent)
  ui.mini = m
  m:SetSize(360, 62)
  RestorePoint(m, "miniPoint", 0, -200)
  m:SetFrameStrata("MEDIUM")
  MakeMovable(m, "miniPoint")

  local expand = FlatButton(m, "+", 22, 22, function() ns.SetMini(false) end)
  expand:SetPoint("TOPRIGHT", -6, -6)
  Tooltip(expand, "Full player with lyrics")
  local close = FlatButton(m, "X", 22, 22, function() m:Hide(); ns.db.shown = false end)
  close:SetPoint("TOP", expand, "BOTTOM", 0, -2)
  Tooltip(close, "Close (music keeps playing). Type /navi to reopen.")

  ui.miniNext = FlatButton(m, ">>", 32, 30, ns.Next)
  ui.miniNext:SetPoint("RIGHT", expand, "LEFT", -8, -12)
  ui.miniPlay = FlatButton(m, "Play", 50, 30, ns.PlayOrStop, true)
  ui.miniPlay:SetPoint("RIGHT", ui.miniNext, "LEFT", -4, 0)
  local prev = FlatButton(m, "<<", 32, 30, ns.Prev)
  prev:SetPoint("RIGHT", ui.miniPlay, "LEFT", -4, 0)

  ui.miniTitle = m:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
  ui.miniTitle:SetPoint("TOPLEFT", 12, -14)
  ui.miniTitle:SetPoint("RIGHT", prev, "LEFT", -10, 0)
  ui.miniTitle:SetJustifyH("LEFT")
  ui.miniTitle:SetWordWrap(false)
  ui.miniArtist = m:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  ui.miniArtist:SetPoint("TOPLEFT", ui.miniTitle, "BOTTOMLEFT", 0, -4)
  ui.miniArtist:SetPoint("RIGHT", prev, "LEFT", -10, 0)
  ui.miniArtist:SetJustifyH("LEFT")
  ui.miniArtist:SetWordWrap(false)

  local bar = CreateFrame("StatusBar", nil, m)
  bar:SetPoint("BOTTOMLEFT", 1, 1)
  bar:SetPoint("BOTTOMRIGHT", -1, 1)
  bar:SetHeight(2)
  bar:SetStatusBarTexture("Interface\\Buttons\\WHITE8X8")
  bar:SetStatusBarColor(AR, AG, AB)
  bar:SetMinMaxValues(0, 1)
  bar:SetValue(0)
  m:SetScript("OnUpdate", function()
    local t = ns.CurrentTrack()
    local d = t and t.duration or 0
    bar:SetValue((t and d > 0) and min(1, ns.Elapsed() / d) or 0)
  end)
end

---------------------------------------------------------------------------
-- Public helpers
---------------------------------------------------------------------------
function ns.CreateUI()
  ApplyFont()
  CreateMain()
  CreateMini()
  ns.ApplyAppearance()
  local wasShown = ns.db.shown
  ns.SetMini(ns.db.mini)
  if not wasShown then ui.frame:Hide(); ui.mini:Hide(); ns.db.shown = false end
  ns.OnVolumeChanged()
end

function ns.ApplyAppearance()
  if not ui.frame then return end
  local db = ns.db
  ui.frame.bg:SetAlpha(db.opacity)
  ui.list.bg:SetAlpha(db.opacity)
  ui.mini.bg:SetAlpha(db.opacity)
  ui.grip:SetShown(not db.locked)
  ApplyFont()
  layoutDone = false
end

function ns.SetMini(on, silent)
  ns.db.mini = on and true or false
  ns.db.shown = true
  if on then ui.frame:Hide(); ui.mini:Show() else ui.mini:Hide(); ui.frame:Show() end
end

function ns.ToggleWindow()
  local w = ns.db.mini and ui.mini or ui.frame
  if w:IsShown() then w:Hide(); ns.db.shown = false else w:Show(); ns.db.shown = true end
end

function ns.ShowWindow()
  ns.SetMini(false)
end

function ns.OnStateChanged()
  if not ui.frame then return end
  local t = ns.CurrentTrack()
  local state = ns.state
  if t then
    ui.title:SetText(t.title or "?")
    local sub = t.artist or ""
    if t.album and t.album ~= "" then sub = sub .. "  |cff555555-|r  " .. t.album end
    if t.lyrics and #t.lyrics > 0 and not t.synced then sub = sub .. "   |cff777777(unsynced lyrics)|r" end
    ui.artist:SetText(sub)
    ui.total:SetText(ns.FormatTime(t.duration))
    ui.queue:SetText(ns.queueName .. "  |cff666666" .. state.pos .. "/" .. #ns.order .. "|r")
    ui.play:SetLabel("Stop")
    ui.miniTitle:SetText(t.title or "?")
    ui.miniArtist:SetText(t.artist or "")
    ui.miniPlay:SetLabel("Stop")
  else
    ui.title:SetText("NaviLyrics")
    ui.artist:SetText(#ns.tracks > 0 and (#ns.tracks .. " songs") or "No songs yet")
    ui.total:SetText("")
    ui.elapsed:SetText("")
    ui.queue:SetText("")
    ui.bar:SetValue(0)
    ui.play:SetLabel("Play")
    ui.miniTitle:SetText("NaviLyrics")
    ui.miniArtist:SetText(#ns.tracks > 0 and "Press Play" or "No songs yet")
    ui.miniPlay:SetLabel("Play")
  end
  ui.shuffle:SetActive(ns.db.shuffle)
  curLine = -1
  RefreshList()
end
