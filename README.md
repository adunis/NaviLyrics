# NaviLyrics

A WoW Forever addon that plays music from your PC (picked with NaviLyrics Companion) and shows the lyrics, highlighting the line being sung.

## Install

1. Copy this folder to `World of Warcraft\_forever_\Interface\AddOns\NaviLyrics`.
2. Download `ffmpeg.exe` (https://ffmpeg.org/download.html, a Windows build) and put it in `companion\`. It isn't in this repository because it's larger than GitHub allows.
3. Set your server under Options > AddOns > NaviLyrics, click "Save & Reload", then run `companion\navisync.bat` (or `NaviLyrics Companion.exe`).

`Library.lua` is empty here: the companion writes your own library into it on every sync.

The companion's source is in `companion\src` (`build.bat` builds it).
