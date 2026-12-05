-- NaviLyrics core: library index, play queue, playback, volume, lyric timing, slash commands.
--
-- WoW addons can't read files outside the game folder, so "NaviLyrics Companion.exe"
-- (in the companion folder) copies the songs you pick into Music\ and writes Library.lua.

local ADDON_NAME, ns = ...

ns.defaults = {
  channel = "SFX",           -- sound channel our songs play on: Master, Music, SFX, Ambience, Dialog
  offset = 0,                -- seconds; positive = lyrics appear earlier
  shuffle = false,
  muteGameMusic = true,
  shown = true,
  mini = false,
  showList = false,
  listTab = "artists",
  locked = false,
  fontSize = 15,
  opacity = 0.9,
  width = 460,
  height = 500,
  minimapShown = true,
  minimapAngle = 210,
}

ns.tracks = {}
ns.queue = {}                -- track indices the player walks through
ns.queueName = "All songs"
ns.queueKey = "all"
ns.order = {}                -- play order over ns.queue (shuffled or not)
ns.state = { pos = 0, playing = false, startTime = 0 }

local state = ns.state
local savedMusicCVar
local floor, max, min, ceil = math.floor, math.max, math.min, math.ceil

function ns.msg(...)
  print("|cff33ff99NaviLyrics|r:", ...)
end

function ns.FormatTime(s)
  s = max(0, floor(s or 0))
  return string.format("%d:%02d", floor(s / 60), s % 60)
end

function ns.CurrentTrackIndex()
  if state.playing then return ns.order[state.pos] end
end

function ns.CurrentTrack()
  local ti = ns.CurrentTrackIndex()
  return ti and ns.tracks[ti]
end

function ns.Elapsed()
  return state.playing and (GetTime() - state.startTime) or 0
end

local function notify()
  if ns.OnStateChanged then ns.OnStateChanged() end
end

---------------------------------------------------------------------------
-- Library index (artists > albums, albums, genres)
---------------------------------------------------------------------------
local function lowerKey(s) return (s or ""):lower() end

local function sortByName(list)
  table.sort(list, function(a, b) return lowerKey(a.name) < lowerKey(b.name) end)
end

local function sortTracks(list, byAlbum)
  local tr = ns.tracks
  table.sort(list, function(a, b)
    local ta, tb = tr[a], tr[b]
    if byAlbum and ta.album ~= tb.album then return lowerKey(ta.album) < lowerKey(tb.album) end
    if (ta.track or 0) ~= (tb.track or 0) then return (ta.track or 0) < (tb.track or 0) end
    return lowerKey(ta.title) < lowerKey(tb.title)
  end)
end

function ns.BuildIndex()
  local artists, albums, genres = {}, {}, {}
  local byArtist, byAlbum, byGenre = {}, {}, {}
  local all = {}

  for i, t in ipairs(ns.tracks) do
    all[#all + 1] = i
    local aName = t.aa or t.artist or "Unknown artist"
    local a = byArtist[aName]
    if not a then a = { name = aName, tracks = {}, albums = {}, byAlbum = {} }; byArtist[aName] = a; artists[#artists + 1] = a end
    a.tracks[#a.tracks + 1] = i

    local albName = t.album or "Unknown album"
    local aa = a.byAlbum[albName]
    if not aa then aa = { name = albName, artist = aName, tracks = {} }; a.byAlbum[albName] = aa; a.albums[#a.albums + 1] = aa end
    aa.tracks[#aa.tracks + 1] = i

    local albKey = albName .. "\001" .. aName
    if not byAlbum[albKey] then byAlbum[albKey] = aa; albums[#albums + 1] = aa end

    local gName = t.genre or "Unknown genre"
    local g = byGenre[gName]
    if not g then g = { name = gName, tracks = {}, artists = {}, byArtist = {} }; byGenre[gName] = g; genres[#genres + 1] = g end
    g.tracks[#g.tracks + 1] = i
    local ga = g.byArtist[aName]
    if not ga then ga = { name = aName, tracks = {} }; g.byArtist[aName] = ga; g.artists[#g.artists + 1] = ga end
    ga.tracks[#ga.tracks + 1] = i
  end

  sortByName(artists); sortByName(albums); sortByName(genres)
  for _, a in ipairs(artists) do sortByName(a.albums); sortTracks(a.tracks, true) end
  for _, al in ipairs(albums) do sortTracks(al.tracks) end
  for _, g in ipairs(genres) do sortByName(g.artists); sortTracks(g.tracks, true); for _, ga in ipairs(g.artists) do sortTracks(ga.tracks, true) end end

  -- "All songs": by artist, then album, then track number
  local tr = ns.tracks
  table.sort(all, function(a, b)
    local ta, tb = tr[a], tr[b]
    local xa, xb = lowerKey(ta.aa or ta.artist), lowerKey(tb.aa or tb.artist)
    if xa ~= xb then return xa < xb end
    if ta.album ~= tb.album then return lowerKey(ta.album) < lowerKey(tb.album) end
    if (ta.track or 0) ~= (tb.track or 0) then return (ta.track or 0) < (tb.track or 0) end
    return lowerKey(ta.title) < lowerKey(tb.title)
  end)

  ns.index = { artists = artists, albums = albums, genres = genres, all = all }
end

---------------------------------------------------------------------------
-- Queue & play order
---------------------------------------------------------------------------
function ns.BuildOrder()
  local order, queue = ns.order, ns.queue
  local keep = order[state.pos]
  wipe(order)
  for i, ti in ipairs(queue) do order[i] = ti end
  if ns.db.shuffle then
    for i = #order, 2, -1 do
      local j = math.random(i)
      order[i], order[j] = order[j], order[i]
    end
  end
  state.pos = 0
  if keep then
    for i, ti in ipairs(order) do
      if ti == keep then state.pos = i break end
    end
  end
end

local function setQueue(list, name, key)
  local q = {}
  for i, ti in ipairs(list) do q[i] = ti end
  ns.queue, ns.queueName, ns.queueKey = q, name, key
  state.pos = 0
  ns.BuildOrder()
end

---------------------------------------------------------------------------
-- Sound
---------------------------------------------------------------------------
function ns.SetGameMusicMuted(mute)
  local db = ns.db
  if mute then
    -- Muting game music would also mute our song if it plays on the Music channel.
    if db.muteGameMusic and db.channel ~= "Music" and savedMusicCVar == nil then
      savedMusicCVar = GetCVar("Sound_EnableMusic")
      SetCVar("Sound_EnableMusic", "0")
    end
  elseif savedMusicCVar ~= nil then
    SetCVar("Sound_EnableMusic", savedMusicCVar)
    savedMusicCVar = nil
  end
end

local function volumeCVar() return "Sound_" .. ns.db.channel .. "Volume" end

function ns.GetVolume()
  return tonumber(GetCVar(volumeCVar())) or 1
end

function ns.SetVolume(v)
  v = min(1, max(0, v))
  SetCVar(volumeCVar(), string.format("%.2f", v))
  if ns.OnVolumeChanged then ns.OnVolumeChanged(v) end
end

local function stopSound()
  if StopSound then
    if state.handle then StopSound(state.handle) end
  elseif state.playing then
    local v = GetCVar("Sound_EnableAllSound")
    SetCVar("Sound_EnableAllSound", "0")
    SetCVar("Sound_EnableAllSound", v)
  end
  state.handle = nil
end

function ns.Play(p)
  local order = ns.order
  if #ns.tracks == 0 then
    ns.msg("No songs yet. Run \"NaviLyrics Companion.exe\" (Interface\\AddOns\\NaviLyrics\\companion), pick songs, then restart WoW.")
    return
  end
  if #ns.queue == 0 then setQueue(ns.index.all, "All songs", "all") end
  if #order ~= #ns.queue then ns.BuildOrder() end
  if p < 1 then p = #order elseif p > #order then p = 1 end

  stopSound()
  state.pos = p
  local t = ns.tracks[order[p]]
  local channel = ns.db.channel
  if channel ~= "Master" and GetCVar("Sound_Enable" .. channel) == "0" then
    SetCVar("Sound_Enable" .. channel, "1")   -- our channel must be on to hear anything
  end
  local willPlay, handle = PlaySoundFile(t.file, channel)
  if willPlay == false then
    state.playing = false
    ns.SetGameMusicMuted(false)
    ns.msg(("Couldn't play \"%s\". If you just added it, restart WoW (a /reload isn't enough for new files). Also check that sound is enabled."):format(t.title or "?"))
    notify()
    return
  end
  state.handle = handle
  state.playing = true
  state.startTime = GetTime()
  ns.SetGameMusicMuted(true)
  notify()
end

-- Play a list of tracks (an artist, album, genre...). startTrack = track index to begin with.
function ns.PlayList(list, name, key, startTrack)
  if not list or #list == 0 then return end
  setQueue(list, name, key)
  if startTrack then
    for i, ti in ipairs(ns.order) do
      if ti == startTrack then ns.Play(i) return end
    end
  end
  ns.Play(1)
end

-- Play one track, keeping the current queue if it contains it.
function ns.PlayTrack(trackIndex)
  for i, ti in ipairs(ns.order) do
    if ti == trackIndex then ns.Play(i) return end
  end
  ns.PlayList(ns.index.all, "All songs", "all", trackIndex)
end

function ns.Stop()
  stopSound()
  state.playing = false
  ns.SetGameMusicMuted(false)
  notify()
end

function ns.PlayOrStop()
  if state.playing then ns.Stop() else ns.Play(max(state.pos, 1)) end
end

function ns.Next() ns.Play(state.pos + 1) end

function ns.Prev()
  -- Like most players: restart the song if we're more than 3s in.
  if state.playing and ns.Elapsed() > 3 then ns.Play(state.pos) else ns.Play(state.pos - 1) end
end

function ns.ToggleShuffle()
  ns.db.shuffle = not ns.db.shuffle
  ns.BuildOrder()
  notify()
end

---------------------------------------------------------------------------
-- Lyrics timing
---------------------------------------------------------------------------
function ns.LineIndex(t, elapsed)
  local lines = t and t.lyrics
  if not lines or #lines == 0 then return 0 end
  if t.synced then
    local e = elapsed + ns.db.offset
    local lo, hi, ans = 1, #lines, 0
    while lo <= hi do
      local mid = floor((lo + hi) / 2)
      if lines[mid][1] <= e then ans = mid; lo = mid + 1 else hi = mid - 1 end
    end
    return ans
  end
  local d = t.duration or 0
  if d <= 0 then return 1 end
  return min(#lines, max(1, ceil(elapsed / d * #lines)))
end

---------------------------------------------------------------------------
-- Song-end detection (runs even when every window is hidden)
---------------------------------------------------------------------------
local driver = CreateFrame("Frame")
local acc = 0
driver:SetScript("OnUpdate", function(_, dt)
  acc = acc + dt
  if acc < 0.1 then return end
  acc = 0
  if not state.playing then return end
  local t = ns.CurrentTrack()
  local dur = t and t.duration or 0
  local elapsed = ns.Elapsed()
  if dur > 0 and elapsed >= dur + 0.3 then
    ns.Next()
    return
  end
  -- The game itself can cut a sound off (e.g. NPC voices on the Dialog channel). Say so once.
  if not state.warnedCut and state.handle and C_Sound and C_Sound.IsPlaying
      and elapsed > 2 and elapsed < dur - 3 and not C_Sound.IsPlaying(state.handle) then
    state.warnedCut = true
    ns.msg("The game stopped the song early (it plays on the " .. ns.db.channel ..
      " sound channel). If this keeps happening, choose another channel in /navi settings.")
  end
end)

---------------------------------------------------------------------------
-- Events
---------------------------------------------------------------------------
local events = CreateFrame("Frame")
events:RegisterEvent("ADDON_LOADED")
events:RegisterEvent("PLAYER_LOGOUT")
events:SetScript("OnEvent", function(self, event, arg1)
  if event == "ADDON_LOADED" and arg1 == ADDON_NAME then
    NaviLyricsDB = NaviLyricsDB or {}
    local db = NaviLyricsDB
    ns.db = db
    if (db.version or 1) < 2 then
      -- v2: Navidrome settings are gone.
      db.channel = nil
      db.serverUrl, db.user, db.password, db.playlists, db.syncStarred, db.syncRandom, db.lrclib = nil, nil, nil, nil, nil, nil, nil
      db.version = 2
    end
    if db.version < 3 then
      -- v3: default channel is SFX. Dialog gets cut off by NPC voices and the game fades Ambience by area.
      if db.channel == "Ambience" or db.channel == "Dialog" then db.channel = nil end
      db.version = 3
    end
    for k, v in pairs(ns.defaults) do
      if db[k] == nil then db[k] = v end
    end
    if db.restoreMusic then SetCVar("Sound_EnableMusic", db.restoreMusic); db.restoreMusic = nil end

    ns.tracks = (NaviLyricsLibrary and NaviLyricsLibrary.tracks) or {}
    ns.BuildIndex()
    setQueue(ns.index.all, "All songs", "all")
    if ns.CreateUI then ns.CreateUI() end
    if ns.CreateSettings then ns.CreateSettings() end
    if ns.CreateMinimapButton then ns.CreateMinimapButton() end
    notify()
    self:UnregisterEvent("ADDON_LOADED")
  elseif event == "PLAYER_LOGOUT" and ns.db then
    if savedMusicCVar ~= nil then
      SetCVar("Sound_EnableMusic", savedMusicCVar)
      ns.db.restoreMusic = savedMusicCVar
    end
  end
end)

---------------------------------------------------------------------------
-- Slash commands
---------------------------------------------------------------------------
local function printHelp()
  ns.msg("commands:")
  print("  /navi  - show/hide the player")
  print("  /navi mini  - switch between the full and the mini player")
  print("  /navi settings  - open the settings")
  print("  /navi play | stop | next | prev | shuffle")
  print("  /navi volume <0-100>")
  print("  /navi offset <seconds>  - shift lyrics (+ = earlier). Now: " .. ns.db.offset)
end

SLASH_NAVILYRICS1 = "/navi"
SLASH_NAVILYRICS2 = "/navilyrics"
SlashCmdList.NAVILYRICS = function(input)
  local cmd, rest = (input or ""):match("^%s*(%S*)%s*(.-)%s*$")
  cmd = cmd:lower()
  if cmd == "" then
    if ns.ToggleWindow then ns.ToggleWindow() end
  elseif cmd == "mini" then
    if ns.SetMini then ns.SetMini(not ns.db.mini) end
  elseif cmd == "settings" or cmd == "config" or cmd == "options" then
    if ns.OpenSettings then ns.OpenSettings() end
  elseif cmd == "play" then ns.Play(max(state.pos, 1))
  elseif cmd == "stop" then ns.Stop()
  elseif cmd == "next" then ns.Next()
  elseif cmd == "prev" then ns.Prev()
  elseif cmd == "shuffle" then ns.ToggleShuffle(); ns.msg("Shuffle " .. (ns.db.shuffle and "on" or "off"))
  elseif cmd == "volume" or cmd == "vol" then
    local v = tonumber(rest)
    if v then ns.SetVolume(v / 100) end
    ns.msg("Volume: " .. floor(ns.GetVolume() * 100 + 0.5) .. "% (" .. ns.db.channel .. " channel)")
  elseif cmd == "offset" then
    local v = tonumber(rest)
    if v then ns.db.offset = v; notify() end
    ns.msg("Lyrics offset: " .. ns.db.offset .. "s (positive = earlier)")
  else
    printHelp()
  end
end
