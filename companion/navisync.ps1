<#
  navisync - copies songs + lyrics from your Navidrome server into the NaviLyrics WoW addon.

  WoW addons can't talk to the network, so this script downloads the audio into
  NaviLyrics\Music and writes NaviLyrics\Library.lua, which the addon reads.

  Examples (or just double-click navisync.bat to use the defaults in navisync.ini):
    navisync.bat -ListPlaylists
    navisync.bat -Playlist "Gaming"
    navisync.bat -Playlist "Gaming","Chill" -Starred
    navisync.bat -Random 50
    navisync.bat -Starred -Lrclib        (also look up missing lyrics on lrclib.net)
#>
param(
  [string[]]$Playlist,
  [switch]$Starred,
  [int]$Random = 0,
  [switch]$ListPlaylists,
  [int]$BitRate = 192,
  [switch]$KeepOld,
  [switch]$Lrclib
)

$ErrorActionPreference = 'Stop'
$Inv = [Globalization.CultureInfo]::InvariantCulture
$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

# ---------------------------------------------------------------- config

function Read-Config([string]$path) {
  $cfg = @{}
  if (Test-Path $path) {
    foreach ($line in [IO.File]::ReadAllLines($path)) {
      $l = $line.Trim()
      if ($l -eq '' -or $l.StartsWith('#') -or $l.StartsWith(';') -or $l.StartsWith('[')) { continue }
      $i = $l.IndexOf('=')
      if ($i -lt 1) { continue }
      $cfg[$l.Substring(0, $i).Trim().ToLower()] = $l.Substring($i + 1).Trim()
    }
  }
  return $cfg
}

# Reads the flat values of NaviLyricsDB from WTF\Account\<account>\SavedVariables\NaviLyrics.lua
# (the most recently saved one, if you have several accounts).
function Read-GameSettings([string]$wowDir) {
  $accountDir = Join-Path $wowDir 'WTF\Account'
  if (-not (Test-Path $accountDir)) { return $null }
  $file = Get-ChildItem -Path $accountDir -Filter 'NaviLyrics.lua' -Recurse -ErrorAction SilentlyContinue |
    Where-Object { $_.Directory.Name -eq 'SavedVariables' } | Sort-Object LastWriteTime -Descending | Select-Object -First 1
  if (-not $file) { return $null }
  $text = [IO.File]::ReadAllText($file.FullName, [Text.Encoding]::UTF8)
  $s = @{ '_time' = $file.LastWriteTime.ToString('yyyy-MM-dd HH:mm') }
  $pattern = '(?m)^\s*\["(\w+)"\]\s*=\s*("(?:[^"\\]|\\.)*"|-?[\d.]+|true|false)\s*,'
  foreach ($m in [regex]::Matches($text, $pattern)) {
    $k = $m.Groups[1].Value
    $v = $m.Groups[2].Value
    if ($v.StartsWith('"')) {
      $v = [regex]::Replace($v.Substring(1, $v.Length - 2), '\\(.)', {
          param($x) if ($x.Groups[1].Value -eq 'n') { "`n" } else { $x.Groups[1].Value } })
    } elseif ($v -eq 'true') { $v = $true }
    elseif ($v -eq 'false') { $v = $false }
    else { $v = [double]::Parse($v, $Inv) }
    if (-not $s.ContainsKey($k)) { $s[$k] = $v }
  }
  return $s
}

# ---------------------------------------------------------------- Subsonic API

function Get-AuthQuery([hashtable]$extra) {
  $salt = -join ((1..12) | ForEach-Object { '{0:x}' -f (Get-Random -Maximum 16) })
  $md5 = [Security.Cryptography.MD5]::Create()
  $bytes = $md5.ComputeHash([Text.Encoding]::UTF8.GetBytes($script:Password + $salt))
  $token = -join ($bytes | ForEach-Object { $_.ToString('x2') })
  $q = [ordered]@{ u = $script:User; t = $token; s = $salt; v = '1.16.1'; c = 'NaviLyrics'; f = 'json' }
  if ($extra) { foreach ($k in $extra.Keys) { if ($null -ne $extra[$k]) { $q[$k] = $extra[$k] } } }
  return (($q.Keys | ForEach-Object { [Uri]::EscapeDataString($_) + '=' + [Uri]::EscapeDataString([string]$q[$_]) }) -join '&')
}

function Get-ApiUrl([string]$endpoint, [hashtable]$extra) {
  return "$($script:BaseUrl)/rest/$($endpoint)?" + (Get-AuthQuery $extra)
}

function New-WebClient {
  $wc = New-Object Net.WebClient
  $wc.Encoding = [Text.Encoding]::UTF8
  $wc.Headers['User-Agent'] = 'NaviLyrics-sync/1.0'
  return $wc
}

function Invoke-Api([string]$endpoint, [hashtable]$extra = @{}) {
  $json = (New-WebClient).DownloadString((Get-ApiUrl $endpoint $extra))
  $r = ($json | ConvertFrom-Json).'subsonic-response'
  if ($r.status -ne 'ok') { throw "Navidrome error $($r.error.code): $($r.error.message)" }
  return $r
}

function Save-Song($song, [string]$dest) {
  $suffix = ([string]$song.suffix).ToLower()
  if ($suffix -eq 'mp3' -or $suffix -eq 'ogg') {
    $url = Get-ApiUrl 'download' @{ id = $song.id }      # original file, WoW can play it as is
  } else {
    $url = Get-ApiUrl 'stream' @{ id = $song.id; format = 'mp3'; maxBitRate = $BitRate }  # transcode (FLAC, m4a, ...)
  }
  $tmp = "$dest.part"
  $wc = New-WebClient
  $wc.DownloadFile($url, $tmp)
  $ct = [string]$wc.ResponseHeaders['Content-Type']
  if ($ct -match 'json|xml|text') {
    $txt = [IO.File]::ReadAllText($tmp)
    Remove-Item $tmp -Force
    throw "server returned an error instead of audio: $txt"
  }
  Move-Item -Force $tmp $dest
}

function Get-SongExtension($song) {
  $suffix = ([string]$song.suffix).ToLower()
  if ($suffix -eq 'mp3' -or $suffix -eq 'ogg') { return $suffix }
  return 'mp3'
}

# ---------------------------------------------------------------- lyrics

function New-Lyrics([bool]$synced, $lines) {
  return [pscustomobject]@{ Synced = $synced; Lines = @($lines) }
}

function Test-IsLrc([string]$text) {
  return [regex]::IsMatch($text, '(?m)^\s*\[\d+:\d+(?:[.:]\d+)?\]')
}

function ConvertFrom-Lrc([string]$text) {
  $offset = 0.0
  $om = [regex]::Match($text, '(?im)^\s*\[offset:\s*([+-]?\d+)\s*\]')
  if ($om.Success) { $offset = [int]$om.Groups[1].Value / 1000.0 }
  $out = New-Object System.Collections.Generic.List[object]
  foreach ($raw in ($text -split "`r?`n")) {
    $m = [regex]::Match($raw.Trim(), '^((?:\[\d+:\d+(?:[.:]\d+)?\])+)(.*)$')
    if (-not $m.Success) { continue }
    # drop enhanced-LRC word timings like <00:12.34>
    $words = [regex]::Replace($m.Groups[2].Value, '<\d+:\d+(?:[.:]\d+)?>', '').Trim()
    foreach ($s in [regex]::Matches($m.Groups[1].Value, '\[(\d+):(\d+(?:[.:]\d+)?)\]')) {
      $sec = [int]$s.Groups[1].Value * 60 + [double]::Parse($s.Groups[2].Value.Replace(':', '.'), $Inv)
      $out.Add([pscustomobject]@{ t = [Math]::Max(0.0, $sec - $offset); text = $words })
    }
  }
  return @($out | Sort-Object -Property t)
}

function ConvertFrom-PlainText([string]$text) {
  return @(($text -split "`r?`n") | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne '' } |
    ForEach-Object { [pscustomobject]@{ t = 0.0; text = $_ } })
}

function ConvertFrom-AnyLyrics([string]$text) {
  if (Test-IsLrc $text) {
    $lines = ConvertFrom-Lrc $text
    if ($lines.Count -gt 0) { return New-Lyrics $true $lines }
  }
  $lines = ConvertFrom-PlainText $text
  if ($lines.Count -gt 0) { return New-Lyrics $false $lines }
  return $null
}

function Get-Lyrics($song) {
  # 1) OpenSubsonic structured lyrics (Navidrome 0.53+): embedded tags or .lrc files next to the song
  try {
    $r = Invoke-Api 'getLyricsBySongId' @{ id = $song.id }
    $list = @($r.lyricsList.structuredLyrics | Where-Object { $_ })
    if ($list.Count -gt 0) {
      $pick = $list | Where-Object { $_.synced } | Select-Object -First 1
      if (-not $pick) { $pick = $list[0] }
      $off = 0.0
      if ($pick.offset) { $off = [double]$pick.offset / 1000.0 }
      if ($pick.synced) {
        $lines = @($pick.line | Where-Object { $_ } | ForEach-Object {
            [pscustomobject]@{ t = [Math]::Max(0.0, [double]$_.start / 1000.0 - $off); text = ([string]$_.value).Trim() } } |
          Sort-Object -Property t)
        if ($lines.Count -gt 0) { return New-Lyrics $true $lines }
      } else {
        $text = (@($pick.line | ForEach-Object { [string]$_.value }) -join "`n")
        $res = ConvertFrom-AnyLyrics $text
        if ($res) { return $res }
      }
    }
  } catch { }

  # 2) Classic Subsonic getLyrics (by artist + title)
  try {
    $r = Invoke-Api 'getLyrics' @{ artist = $song.artist; title = $song.title }
    $v = [string]$r.lyrics.value
    if ($v.Trim() -ne '') {
      $res = ConvertFrom-AnyLyrics $v
      if ($res) { return $res }
    }
  } catch { }

  # 3) Optional: lrclib.net (only with -Lrclib; sends artist/title/album to that site)
  if ($Lrclib) {
    try {
      $q = 'artist_name=' + [Uri]::EscapeDataString([string]$song.artist) +
           '&track_name=' + [Uri]::EscapeDataString([string]$song.title) +
           '&album_name=' + [Uri]::EscapeDataString([string]$song.album) +
           '&duration=' + [int]$song.duration
      $j = (New-WebClient).DownloadString("https://lrclib.net/api/get?$q") | ConvertFrom-Json
      if ($j.syncedLyrics) { return ConvertFrom-AnyLyrics ([string]$j.syncedLyrics) }
      if ($j.plainLyrics) { return ConvertFrom-AnyLyrics ([string]$j.plainLyrics) }
    } catch { }
  }
  return $null
}

# ---------------------------------------------------------------- Lua output

function ConvertTo-LuaString([string]$s) {
  if ($null -eq $s) { $s = '' }
  # '|' starts WoW color/escape codes, so it must be doubled to show literally
  $s = $s.Replace('\', '\\').Replace('"', '\"').Replace("`r", '').Replace("`n", ' ').Replace('|', '||')
  return '"' + $s + '"'
}

function ConvertTo-LuaNumber([double]$n) {
  return $n.ToString('0.###', $Inv)   # always a dot decimal separator, whatever the Windows locale
}

function Write-Library([string]$path, $entries) {
  $sb = New-Object Text.StringBuilder
  [void]$sb.AppendLine('-- Generated by navisync. Do not edit: it is overwritten on every sync.')
  [void]$sb.AppendLine('NaviLyricsLibrary = {')
  [void]$sb.AppendLine('  generated = ' + (ConvertTo-LuaString (Get-Date -Format 'yyyy-MM-dd HH:mm')) + ',')
  [void]$sb.AppendLine('  tracks = {')
  foreach ($e in $entries) {
    $s = $e.Song
    [void]$sb.AppendLine('    {')
    [void]$sb.AppendLine('      id = ' + (ConvertTo-LuaString $s.id) + ',')
    [void]$sb.AppendLine('      title = ' + (ConvertTo-LuaString $s.title) + ',')
    [void]$sb.AppendLine('      artist = ' + (ConvertTo-LuaString $s.artist) + ',')
    [void]$sb.AppendLine('      album = ' + (ConvertTo-LuaString $s.album) + ',')
    [void]$sb.AppendLine('      duration = ' + (ConvertTo-LuaNumber ([double]$s.duration)) + ',')
    [void]$sb.AppendLine('      file = ' + (ConvertTo-LuaString ('Interface\AddOns\NaviLyrics\Music\' + $e.FileName)) + ',')
    if ($e.Lyrics) {
      [void]$sb.AppendLine('      synced = ' + ($(if ($e.Lyrics.Synced) { 'true' } else { 'false' })) + ',')
      [void]$sb.AppendLine('      lyrics = {')
      foreach ($l in $e.Lyrics.Lines) {
        [void]$sb.AppendLine('        { ' + (ConvertTo-LuaNumber $l.t) + ', ' + (ConvertTo-LuaString $l.text) + ' },')
      }
      [void]$sb.AppendLine('      },')
    }
    [void]$sb.AppendLine('    },')
  }
  [void]$sb.AppendLine('  },')
  [void]$sb.AppendLine('}')
  [IO.File]::WriteAllText($path, $sb.ToString(), (New-Object Text.UTF8Encoding $false))
}

# ---------------------------------------------------------------- main

if ($MyInvocation.InvocationName -eq '.') { return }   # dot-sourced (for testing): functions only

$cfg = Read-Config (Join-Path $ScriptDir 'navisync.ini')

$AddonDir = $(if ($cfg['addon_dir']) { $cfg['addon_dir'] } else { Split-Path -Parent $ScriptDir })
$MusicDir = Join-Path $AddonDir 'Music'
$LibraryPath = Join-Path $AddonDir 'Library.lua'
if (-not (Test-Path (Join-Path $AddonDir 'NaviLyrics.toc'))) { throw "NaviLyrics.toc not found in $AddonDir - set addon_dir in navisync.ini" }

# Settings typed in the game (Options > AddOns > NaviLyrics) win over navisync.ini.
$WowDir = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $AddonDir))   # ...\_forever_
$game = Read-GameSettings $WowDir
if ($game) {
  Write-Host "Using the settings from the game (saved $($game['_time']))"
} else {
  Write-Host "No in-game settings found yet (set them in Options > AddOns > NaviLyrics, then Save & Reload). Using navisync.ini."
  $game = @{}
}
function Get-Setting([string]$gameKey, [string]$iniKey) {
  $v = $game[$gameKey]
  if ($v -is [string] -and $v.Trim() -ne '') { return $v.Trim() }
  if ($cfg[$iniKey]) { return $cfg[$iniKey] }
  return $null
}

$script:BaseUrl = $(if (Get-Setting 'serverUrl' 'url') { Get-Setting 'serverUrl' 'url' } else { 'http://localhost:4533' }).TrimEnd('/')
$script:User = Get-Setting 'user' 'user'
$script:Password = Get-Setting 'password' 'password'
if (-not $script:Password) { $script:Password = $env:NAVIDROME_PASSWORD }
if (-not $script:User) { $script:User = Read-Host "Navidrome username" }
if (-not $script:Password) {
  $sec = Read-Host "Navidrome password for $($script:User)" -AsSecureString
  $script:Password = [Runtime.InteropServices.Marshal]::PtrToStringAuto([Runtime.InteropServices.Marshal]::SecureStringToBSTR($sec))
}
if ($game['lrclib'] -eq $true) { $Lrclib = $true }

Write-Host "Connecting to $($script:BaseUrl) as $($script:User)..."
$null = Invoke-Api 'ping'

if ($ListPlaylists) {
  $pls = @((Invoke-Api 'getPlaylists').playlists.playlist | Where-Object { $_ })
  foreach ($p in $pls) { Write-Host ("  {0}  ({1} songs)" -f $p.name, $p.songCount) }
  if ($pls.Count -eq 0) { Write-Host '  (no playlists)' }
  return
}

# What to sync, when nothing was given on the command line: game settings, else the ini
if (-not $Playlist -and -not $Starred -and $Random -eq 0) {
  if ($game.ContainsKey('syncStarred')) {
    if ($game['playlists']) { $Playlist = @(([string]$game['playlists']).Split(',') | ForEach-Object { $_.Trim() } | Where-Object { $_ }) }
    if ($game['syncStarred'] -eq $true) { $Starred = $true }
    if ($game['syncRandom']) { $Random = [int]$game['syncRandom'] }
  } else {
    if ($cfg['playlists']) { $Playlist = @($cfg['playlists'].Split(',') | ForEach-Object { $_.Trim() } | Where-Object { $_ }) }
    if ($cfg['starred'] -match '^(1|true|yes)$') { $Starred = $true }
    if ($cfg['random']) { $Random = [int]$cfg['random'] }
  }
}
if (-not $Playlist -and -not $Starred -and $Random -eq 0) {
  Write-Host "Nothing to sync. In game, pick playlists / starred / random songs in Options > AddOns > NaviLyrics."
  Write-Host "Your playlists:"
  foreach ($p in @((Invoke-Api 'getPlaylists').playlists.playlist | Where-Object { $_ })) { Write-Host "  $($p.name)" }
  return
}

$songs = New-Object System.Collections.Generic.List[object]
$seen = @{}
function Add-Songs($list) {
  foreach ($s in @($list)) {
    if ($s -and -not $s.isDir -and -not $seen.ContainsKey($s.id)) { $seen[$s.id] = $true; $songs.Add($s) }
  }
}

if ($Playlist) {
  $all = @((Invoke-Api 'getPlaylists').playlists.playlist | Where-Object { $_ })
  foreach ($name in $Playlist) {
    $p = $all | Where-Object { $_.name -eq $name -or $_.id -eq $name } | Select-Object -First 1
    if (-not $p) { Write-Warning "Playlist '$name' not found (use -ListPlaylists)"; continue }
    Add-Songs (Invoke-Api 'getPlaylist' @{ id = $p.id }).playlist.entry
    Write-Host "Playlist '$($p.name)': $($p.songCount) songs"
  }
}
if ($Starred) {
  Add-Songs (Invoke-Api 'getStarred2').starred2.song
  Write-Host "Starred songs added"
}
if ($Random -gt 0) {
  Add-Songs (Invoke-Api 'getRandomSongs' @{ size = $Random }).randomSongs.song
  Write-Host "$Random random songs added"
}
if ($songs.Count -eq 0) { throw 'No songs found.' }

New-Item -ItemType Directory -Force -Path $MusicDir | Out-Null
$entries = New-Object System.Collections.Generic.List[object]
$newFiles = 0; $nSynced = 0; $nPlain = 0; $nNone = 0; $i = 0

foreach ($s in $songs) {
  $i++
  $safeId = [regex]::Replace([string]$s.id, '[^A-Za-z0-9_-]', '_')
  $fileName = "$safeId." + (Get-SongExtension $s)
  $dest = Join-Path $MusicDir $fileName
  $label = "[$i/$($songs.Count)] $($s.artist) - $($s.title)"
  try {
    if (-not (Test-Path $dest)) {
      Write-Host "$label  downloading..."
      Save-Song $s $dest
      $newFiles++
    } else {
      Write-Host "$label  (already downloaded)"
    }
  } catch {
    Write-Warning "$label  skipped: $($_.Exception.Message)"
    continue
  }
  $lyr = Get-Lyrics $s
  if (-not $lyr) { $nNone++ } elseif ($lyr.Synced) { $nSynced++ } else { $nPlain++ }
  $entries.Add([pscustomobject]@{ Song = $s; FileName = $fileName; Lyrics = $lyr })
}

if (-not $KeepOld) {
  $keep = @{}
  foreach ($e in $entries) { $keep[$e.FileName] = $true }
  Get-ChildItem $MusicDir -File | Where-Object { -not $keep.ContainsKey($_.Name) } | ForEach-Object {
    Write-Host "Removing $($_.Name) (no longer in the synced selection)"
    Remove-Item $_.FullName -Force
  }
}

Write-Library $LibraryPath $entries

Write-Host ''
Write-Host "Done: $($entries.Count) songs  |  synced lyrics: $nSynced  |  unsynced: $nPlain  |  no lyrics: $nNone"
if ($newFiles -gt 0) {
  Write-Host "$newFiles new song file(s) -> fully RESTART WoW (a /reload is not enough for new sound files)." -ForegroundColor Yellow
} else {
  Write-Host "No new song files -> a /reload in game is enough." -ForegroundColor Green
}
