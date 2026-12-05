// NaviLyrics Companion - picks songs from a folder on your PC and puts them (plus lyrics)
// into the NaviLyrics WoW addon. Build with build.bat (uses the C# compiler built into Windows).
// Written for C# 5 (the compiler that ships with .NET Framework 4.x).

using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Net;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using System.Windows.Forms;

namespace NaviLyricsCompanion
{
    // ------------------------------------------------------------------ data

    class Song
    {
        public string Path = "", Title = "", Artist = "", AlbumArtist = "", Album = "", Genre = "";
        public int Track;
        public double Duration;
        public long Size, MTime;
        public bool HasLrc;

        public string Ext { get { return System.IO.Path.GetExtension(Path).ToLowerInvariant(); } }
        public bool Playable { get { return Ext == ".mp3" || Ext == ".ogg"; } }
        public string GroupArtist
        {
            get
            {
                if (AlbumArtist.Length > 0) return AlbumArtist;
                return Artist.Length > 0 ? Artist : "Unknown artist";
            }
        }
        public string AlbumName { get { return Album.Length > 0 ? Album : "Unknown album"; } }
        public string FirstGenre
        {
            get
            {
                string g = Genre.Split(';')[0].Trim();
                return g.Length > 0 ? g : "Unknown genre";
            }
        }
    }

    class Lyrics
    {
        public bool Synced;
        public List<KeyValuePair<double, string>> Lines = new List<KeyValuePair<double, string>>();
    }

    // ------------------------------------------------------------------ tag reading (Windows property system)

    static class Meta
    {
        [StructLayout(LayoutKind.Sequential, Pack = 4)]
        public struct PROPERTYKEY
        {
            public Guid fmtid; public uint pid;
            public PROPERTYKEY(string g, uint p) { fmtid = new Guid(g); pid = p; }
        }

        [StructLayout(LayoutKind.Sequential)]
        public struct PROPVARIANT { public ushort vt; public ushort r1, r2, r3; public IntPtr p; public IntPtr p2; }

        [ComImport, Guid("886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
        public interface IPropertyStore
        {
            [PreserveSig] int GetCount(out uint c);
            [PreserveSig] int GetAt(uint i, out PROPERTYKEY k);
            [PreserveSig] int GetValue(ref PROPERTYKEY k, out PROPVARIANT v);
            [PreserveSig] int SetValue(ref PROPERTYKEY k, ref PROPVARIANT v);
            [PreserveSig] int Commit();
        }

        [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
        static extern int SHGetPropertyStoreFromParsingName(string path, IntPtr pbc, int flags, ref Guid riid, out IPropertyStore store);
        [DllImport("propsys.dll", CharSet = CharSet.Unicode)]
        static extern int PropVariantToStringAlloc(ref PROPVARIANT pv, out IntPtr str);
        [DllImport("propsys.dll")]
        static extern int PropVariantToUInt64(ref PROPVARIANT pv, out ulong v);
        [DllImport("ole32.dll")]
        static extern int PropVariantClear(ref PROPVARIANT pv);

        const string MUSIC = "56A3372E-CE9C-11D2-9F0E-006097C686F6";
        static readonly PROPERTYKEY KTitle = new PROPERTYKEY("F29F85E0-4FF9-1068-AB91-08002B27B3D9", 2);
        static readonly PROPERTYKEY KArtist = new PROPERTYKEY(MUSIC, 2);
        static readonly PROPERTYKEY KAlbum = new PROPERTYKEY(MUSIC, 4);
        static readonly PROPERTYKEY KTrack = new PROPERTYKEY(MUSIC, 7);
        static readonly PROPERTYKEY KGenre = new PROPERTYKEY(MUSIC, 11);
        static readonly PROPERTYKEY KLyrics = new PROPERTYKEY(MUSIC, 12);
        static readonly PROPERTYKEY KAlbumArtist = new PROPERTYKEY(MUSIC, 13);
        static readonly PROPERTYKEY KDuration = new PROPERTYKEY("64440490-4C8B-11D1-8B70-080036B11A03", 3);

        static IPropertyStore Open(string path)
        {
            Guid iid = typeof(IPropertyStore).GUID;
            IPropertyStore st;
            if (SHGetPropertyStoreFromParsingName(path, IntPtr.Zero, 0, ref iid, out st) != 0) return null;
            return st;
        }

        static string Str(IPropertyStore st, PROPERTYKEY key)
        {
            PROPVARIANT pv;
            if (st.GetValue(ref key, out pv) != 0) return "";
            try
            {
                if (pv.vt == 0) return "";
                IntPtr p;
                if (PropVariantToStringAlloc(ref pv, out p) == 0 && p != IntPtr.Zero)
                {
                    string r = Marshal.PtrToStringUni(p);
                    Marshal.FreeCoTaskMem(p);
                    return (r ?? "").Trim();
                }
                return "";
            }
            finally { PropVariantClear(ref pv); }
        }

        static ulong Num(IPropertyStore st, PROPERTYKEY key)
        {
            PROPVARIANT pv;
            if (st.GetValue(ref key, out pv) != 0) return 0;
            try
            {
                ulong v;
                if (pv.vt != 0 && PropVariantToUInt64(ref pv, out v) == 0) return v;
                return 0;
            }
            finally { PropVariantClear(ref pv); }
        }

        public static void Read(Song s)
        {
            IPropertyStore st = Open(s.Path);
            if (st != null)
            {
                try
                {
                    s.Title = Str(st, KTitle);
                    s.Artist = Str(st, KArtist);
                    s.AlbumArtist = Str(st, KAlbumArtist);
                    s.Album = Str(st, KAlbum);
                    s.Genre = Str(st, KGenre);
                    s.Track = (int)Math.Min(9999, Num(st, KTrack));
                    s.Duration = Num(st, KDuration) / 10000000.0;
                }
                catch { }
                finally { Marshal.ReleaseComObject(st); }
            }
            if (s.Title.Length == 0) s.Title = System.IO.Path.GetFileNameWithoutExtension(s.Path);
        }

        public static string ReadLyrics(string path)
        {
            IPropertyStore st = Open(path);
            if (st == null) return "";
            try { return Str(st, KLyrics); }
            catch { return ""; }
            finally { Marshal.ReleaseComObject(st); }
        }
    }

    // ------------------------------------------------------------------ library scan + cache

    static class Library
    {
        public static readonly string[] AudioExt = { ".mp3", ".ogg", ".flac", ".m4a", ".wav", ".wma", ".opus", ".aac", ".ape", ".wv", ".aiff", ".aif" };
        public static int Found, ToRead, Read;
        public static string Phase = "";

        static string CachePath { get { return System.IO.Path.Combine(App.DataDir, "tagcache.tsv"); } }

        static string Clean(string s) { return (s ?? "").Replace('\t', ' ').Replace('\r', ' ').Replace('\n', ' '); }

        static void Walk(string dir, List<string> audio, HashSet<string> lrc)
        {
            string[] files, dirs;
            try { files = Directory.GetFiles(dir); } catch { return; }
            foreach (string f in files)
            {
                string ext = System.IO.Path.GetExtension(f).ToLowerInvariant();
                if (ext == ".lrc") lrc.Add(System.IO.Path.ChangeExtension(f, null));
                else if (Array.IndexOf(AudioExt, ext) >= 0) { audio.Add(f); Found++; }
            }
            try { dirs = Directory.GetDirectories(dir); } catch { return; }
            foreach (string d in dirs) Walk(d, audio, lrc);
        }

        public static List<Song> Scan(string root)
        {
            Found = 0; ToRead = 0; Read = 0;
            Phase = "Looking for music files...";
            var audio = new List<string>();
            var lrc = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            if (Directory.Exists(root)) Walk(root, audio, lrc);

            var cache = LoadCache();
            var songs = new List<Song>(audio.Count);
            var todo = new List<Song>();
            foreach (string f in audio)
            {
                long size = 0, mtime = 0;
                try { var fi = new FileInfo(f); size = fi.Length; mtime = fi.LastWriteTimeUtc.Ticks; } catch { continue; }
                Song s;
                if (cache.TryGetValue(f, out s) && s.Size == size && s.MTime == mtime) { }
                else
                {
                    s = new Song { Path = f, Size = size, MTime = mtime };
                    todo.Add(s);
                }
                s.HasLrc = lrc.Contains(System.IO.Path.ChangeExtension(f, null));
                songs.Add(s);
            }

            ToRead = todo.Count;
            Phase = "Reading song tags...";
            Parallel.ForEach(todo, new ParallelOptions { MaxDegreeOfParallelism = Math.Max(2, Environment.ProcessorCount) }, s =>
            {
                Meta.Read(s);
                Interlocked.Increment(ref Read);
            });
            if (todo.Count > 0) SaveCache(songs);
            foreach (var s in songs) Fallbacks(s, root);
            Phase = "";
            return songs;
        }

        static readonly Regex NameRx = new Regex(@"^(?:\d{1,3}[\s.\-_)]+)?(.+?)\s+-\s+(.+)$");

        // Untagged files: "01. Artist - Title.mp3" -> artist/title, parent folder -> album.
        static void Fallbacks(Song s, string root)
        {
            string fileTitle = System.IO.Path.GetFileNameWithoutExtension(s.Path);
            if (s.Artist.Length == 0)
            {
                Match m = NameRx.Match(s.Title.Length > 0 ? s.Title : fileTitle);
                if (m.Success) { s.Artist = m.Groups[1].Value.Trim(); s.Title = m.Groups[2].Value.Trim(); }
            }
            if (s.Album.Length == 0)
            {
                string dir = System.IO.Path.GetDirectoryName(s.Path) ?? "";
                if (!string.Equals(dir.TrimEnd('\\'), root.TrimEnd('\\'), StringComparison.OrdinalIgnoreCase))
                    s.Album = System.IO.Path.GetFileName(dir);
            }
        }

        static Dictionary<string, Song> LoadCache()
        {
            var d = new Dictionary<string, Song>(StringComparer.OrdinalIgnoreCase);
            try
            {
                if (!File.Exists(CachePath)) return d;
                foreach (string line in File.ReadAllLines(CachePath, Encoding.UTF8))
                {
                    string[] p = line.Split('\t');
                    if (p.Length < 10) continue;
                    var s = new Song
                    {
                        Path = p[0], Size = long.Parse(p[1]), MTime = long.Parse(p[2]),
                        Title = p[3], Artist = p[4], AlbumArtist = p[5], Album = p[6], Genre = p[7],
                        Track = int.Parse(p[8]), Duration = double.Parse(p[9], CultureInfo.InvariantCulture)
                    };
                    d[s.Path] = s;
                }
            }
            catch { }
            return d;
        }

        static void SaveCache(List<Song> songs)
        {
            try
            {
                var sb = new StringBuilder();
                foreach (var s in songs)
                {
                    sb.Append(Clean(s.Path)).Append('\t').Append(s.Size).Append('\t').Append(s.MTime).Append('\t')
                      .Append(Clean(s.Title)).Append('\t').Append(Clean(s.Artist)).Append('\t').Append(Clean(s.AlbumArtist)).Append('\t')
                      .Append(Clean(s.Album)).Append('\t').Append(Clean(s.Genre)).Append('\t').Append(s.Track).Append('\t')
                      .Append(s.Duration.ToString("0.###", CultureInfo.InvariantCulture)).Append('\n');
                }
                File.WriteAllText(CachePath, sb.ToString(), new UTF8Encoding(false));
            }
            catch { }
        }
    }

    // ------------------------------------------------------------------ lyrics

    static class LyricsFinder
    {
        static readonly Regex LineRx = new Regex(@"^((?:\[\d+:\d+(?:[.:]\d+)?\])+)(.*)$");
        static readonly Regex StampRx = new Regex(@"\[(\d+):(\d+(?:[.:]\d+)?)\]");
        static readonly Regex WordRx = new Regex(@"<\d+:\d+(?:[.:]\d+)?>");
        static readonly Regex OffsetRx = new Regex(@"^\s*\[offset:\s*([+-]?\d+)\s*\]", RegexOptions.IgnoreCase | RegexOptions.Multiline);
        static readonly Regex IsLrcRx = new Regex(@"^\s*\[\d+:\d+(?:[.:]\d+)?\]", RegexOptions.Multiline);

        public static string ReadText(string path)
        {
            byte[] b = File.ReadAllBytes(path);
            if (b.Length >= 3 && b[0] == 0xEF && b[1] == 0xBB && b[2] == 0xBF) return Encoding.UTF8.GetString(b, 3, b.Length - 3);
            if (b.Length >= 2 && b[0] == 0xFF && b[1] == 0xFE) return Encoding.Unicode.GetString(b, 2, b.Length - 2);
            if (b.Length >= 2 && b[0] == 0xFE && b[1] == 0xFF) return Encoding.BigEndianUnicode.GetString(b, 2, b.Length - 2);
            try { return new UTF8Encoding(false, true).GetString(b); }
            catch (DecoderFallbackException) { return Encoding.Default.GetString(b); }
        }

        public static Lyrics Parse(string text)
        {
            if (string.IsNullOrWhiteSpace(text)) return null;
            var res = new Lyrics();
            if (IsLrcRx.IsMatch(text))
            {
                double offset = 0;
                Match om = OffsetRx.Match(text);
                if (om.Success) offset = int.Parse(om.Groups[1].Value) / 1000.0;
                foreach (string raw in text.Split('\n'))
                {
                    Match m = LineRx.Match(raw.Trim());
                    if (!m.Success) continue;
                    string words = WordRx.Replace(m.Groups[2].Value, "").Trim();
                    foreach (Match s in StampRx.Matches(m.Groups[1].Value))
                    {
                        double sec = int.Parse(s.Groups[1].Value) * 60 +
                                     double.Parse(s.Groups[2].Value.Replace(':', '.'), CultureInfo.InvariantCulture);
                        res.Lines.Add(new KeyValuePair<double, string>(Math.Max(0, sec - offset), words));
                    }
                }
                if (res.Lines.Count > 0)
                {
                    res.Synced = true;
                    res.Lines = res.Lines.OrderBy(l => l.Key).ToList();
                    return res;
                }
            }
            foreach (string raw in text.Split('\n'))
            {
                string l = raw.Trim();
                if (l.Length > 0) res.Lines.Add(new KeyValuePair<double, string>(0, l));
            }
            return res.Lines.Count > 0 ? res : null;
        }

        public static Lyrics Find(Song s, bool useLrclib)
        {
            Lyrics l = null;
            try
            {
                string lrc = System.IO.Path.ChangeExtension(s.Path, ".lrc");
                if (File.Exists(lrc)) l = Parse(ReadText(lrc));
            }
            catch { }
            if (l == null) { try { l = Parse(Meta.ReadLyrics(s.Path)); } catch { } }
            if (l == null && useLrclib) { try { l = Lrclib(s); } catch { } }
            return l;
        }

        static string JsonString(string json, string key)
        {
            Match m = Regex.Match(json, "\"" + key + "\"\\s*:\\s*\"((?:[^\"\\\\]|\\\\.)*)\"");
            if (!m.Success) return null;
            return Regex.Unescape(m.Groups[1].Value);
        }

        static Lyrics Lrclib(Song s)
        {
            string artist = s.Artist.Split(';')[0].Trim();
            string url = "https://lrclib.net/api/get?artist_name=" + Uri.EscapeDataString(artist) +
                         "&track_name=" + Uri.EscapeDataString(s.Title) +
                         "&album_name=" + Uri.EscapeDataString(s.Album) +
                         "&duration=" + (int)Math.Round(s.Duration);
            var req = (HttpWebRequest)WebRequest.Create(url);
            req.UserAgent = "NaviLyrics-Companion/2.0";
            req.Timeout = 8000;
            try
            {
                using (var resp = (HttpWebResponse)req.GetResponse())
                using (var rd = new StreamReader(resp.GetResponseStream(), Encoding.UTF8))
                {
                    string json = rd.ReadToEnd();
                    return Parse(JsonString(json, "syncedLyrics")) ?? Parse(JsonString(json, "plainLyrics"));
                }
            }
            catch (WebException) { return null; }
        }
    }

    // ------------------------------------------------------------------ sync to WoW

    static class Syncer
    {
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        static extern bool CreateHardLink(string newFile, string existingFile, IntPtr sec);

        static string ffCache;
        static bool ffChecked;
        public static string FindFfmpegCached()
        {
            if (!ffChecked) { ffCache = FindFfmpeg(); ffChecked = true; }
            return ffCache;
        }

        public static string FindFfmpeg()
        {
            var candidates = new List<string>
            {
                System.IO.Path.Combine(App.ExeDir, "ffmpeg.exe"),
                System.IO.Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), @"Microsoft\WinGet\Links\ffmpeg.exe"),
            };
            foreach (string dir in (Environment.GetEnvironmentVariable("PATH") ?? "").Split(';'))
            {
                try { if (dir.Trim().Length > 0) candidates.Add(System.IO.Path.Combine(dir.Trim(), "ffmpeg.exe")); } catch { }
            }
            foreach (string c in candidates) if (File.Exists(c)) return c;
            return null;
        }

        static string Hash(string s)
        {
            using (var md5 = MD5.Create())
            {
                byte[] h = md5.ComputeHash(Encoding.UTF8.GetBytes(s.ToLowerInvariant()));
                var sb = new StringBuilder();
                for (int i = 0; i < 8; i++) sb.Append(h[i].ToString("x2"));
                return sb.ToString();
            }
        }

        static void Convert(string ffmpeg, string src, string dest)
        {
            string tmp = dest + ".part.mp3";
            var psi = new ProcessStartInfo(ffmpeg,
                "-y -hide_banner -loglevel error -i \"" + src + "\" -map 0:a:0 -vn -map_metadata -1 -c:a libmp3lame -q:a 2 \"" + tmp + "\"")
            { UseShellExecute = false, CreateNoWindow = true, RedirectStandardError = true };
            using (var p = Process.Start(psi))
            {
                string err = p.StandardError.ReadToEnd();
                p.WaitForExit();
                if (p.ExitCode != 0 || !File.Exists(tmp))
                {
                    try { File.Delete(tmp); } catch { }
                    throw new Exception("ffmpeg failed: " + err.Trim());
                }
            }
            if (File.Exists(dest)) File.Delete(dest);
            File.Move(tmp, dest);
        }

        public class Result { public int Songs, NewFiles, Synced, Plain, None, Skipped, Removed; public List<string> Errors = new List<string>(); }

        public static Result Run(List<Song> songs, string addonDir, bool lrclib, Action<int, int, string> progress, Func<bool> cancelled)
        {
            var r = new Result();
            string musicDir = System.IO.Path.Combine(addonDir, "Music");
            Directory.CreateDirectory(musicDir);
            string ffmpeg = FindFfmpeg();
            var keep = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            var lua = new StringBuilder();
            lua.Append("-- Generated by NaviLyrics Companion. Do not edit: it is overwritten on every sync.\n");
            lua.Append("NaviLyricsLibrary = { generated = ").Append(LuaStr(DateTime.Now.ToString("yyyy-MM-dd HH:mm"))).Append(", tracks = {} }\n");
            lua.Append("local T = NaviLyricsLibrary.tracks\n");
            // Songs are written in chunks of 100, each in its own function: Lua 5.1 allows at most
            // ~262k different constants (strings/numbers) per function, which a big library would exceed.
            int inChunk = 0;

            for (int i = 0; i < songs.Count; i++)
            {
                if (cancelled()) break;
                Song s = songs[i];
                progress(i, songs.Count, s.GroupArtist + " - " + s.Title);
                string file = Hash(s.Path) + (s.Playable ? s.Ext : ".mp3");
                string dest = System.IO.Path.Combine(musicDir, file);
                try
                {
                    if (!s.Playable && ffmpeg == null) { r.Skipped++; continue; }
                    // WoW can't tell when a song ends, so the addon needs its length.
                    if (s.Duration < 1) { r.Errors.Add(s.Path + ": unknown length (damaged or untagged file)"); continue; }
                    bool upToDate = File.Exists(dest) && (!s.Playable || new FileInfo(dest).Length == s.Size);
                    if (!upToDate)
                    {
                        if (s.Playable)
                        {
                            if (File.Exists(dest)) File.Delete(dest);
                            // A hard link costs no extra disk space (works when the music is on the same drive as WoW).
                            if (!CreateHardLink(dest, s.Path, IntPtr.Zero)) File.Copy(s.Path, dest, true);
                        }
                        else Convert(ffmpeg, s.Path, dest);
                        r.NewFiles++;
                    }
                }
                catch (Exception ex)
                {
                    r.Errors.Add(s.Path + ": " + ex.Message);
                    continue;
                }
                keep.Add(file);

                Lyrics ly = LyricsFinder.Find(s, lrclib);
                if (ly == null) r.None++; else if (ly.Synced) r.Synced++; else r.Plain++;

                if (inChunk == 0) lua.Append("do local f = function()\n");
                lua.Append("  T[#T + 1] = { title = ").Append(LuaStr(s.Title))
                   .Append(", artist = ").Append(LuaStr(s.Artist.Length > 0 ? s.Artist.Replace(";", ",") : "Unknown artist"))
                   .Append(", aa = ").Append(LuaStr(s.GroupArtist))
                   .Append(", album = ").Append(LuaStr(s.AlbumName))
                   .Append(", genre = ").Append(LuaStr(s.FirstGenre))
                   .Append(", track = ").Append(s.Track)
                   .Append(", duration = ").Append(Num(s.Duration))
                   .Append(", file = ").Append(LuaStr(@"Interface\AddOns\NaviLyrics\Music\" + file));
                if (ly != null)
                {
                    lua.Append(", synced = ").Append(ly.Synced ? "true" : "false").Append(", lyrics = {\n");
                    foreach (var l in ly.Lines)
                        lua.Append("      { ").Append(Num(l.Key)).Append(", ").Append(LuaStr(l.Value)).Append(" },\n");
                    lua.Append("  } }\n");
                }
                else lua.Append(" }\n");
                r.Songs++;
                if (++inChunk == 100) { lua.Append("end f() end\n"); inChunk = 0; }
            }
            if (inChunk > 0) lua.Append("end f() end\n");

            if (!cancelled())
            {
                foreach (string f in Directory.GetFiles(musicDir))
                {
                    if (!keep.Contains(System.IO.Path.GetFileName(f)))
                    {
                        try { File.Delete(f); r.Removed++; } catch { }
                    }
                }
                File.WriteAllText(System.IO.Path.Combine(addonDir, "Library.lua"), lua.ToString(), new UTF8Encoding(false));
            }
            progress(songs.Count, songs.Count, "");
            return r;
        }

        static string Num(double d) { return d.ToString("0.###", CultureInfo.InvariantCulture); }

        static string LuaStr(string s)
        {
            s = (s ?? "").Replace("\\", "\\\\").Replace("\"", "\\\"").Replace("\r", "").Replace("\n", " ").Replace("|", "||");
            return "\"" + s + "\"";
        }
    }

    // ------------------------------------------------------------------ settings

    static class App
    {
        public static string ExeDir = System.IO.Path.GetDirectoryName(Application.ExecutablePath);
        public static string DataDir = System.IO.Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "NaviLyrics");
        public static Dictionary<string, string> Settings = new Dictionary<string, string>();

        static string SettingsPath { get { return System.IO.Path.Combine(DataDir, "settings.txt"); } }
        public static string SelectionPath { get { return System.IO.Path.Combine(DataDir, "selection.txt"); } }

        public static string Get(string k, string def)
        {
            string v;
            return Settings.TryGetValue(k, out v) && v.Length > 0 ? v : def;
        }

        public static void Load()
        {
            Directory.CreateDirectory(DataDir);
            try
            {
                if (File.Exists(SettingsPath))
                    foreach (string line in File.ReadAllLines(SettingsPath, Encoding.UTF8))
                    {
                        int i = line.IndexOf('=');
                        if (i > 0) Settings[line.Substring(0, i)] = line.Substring(i + 1);
                    }
            }
            catch { }
        }

        public static void Save()
        {
            try { File.WriteAllLines(SettingsPath, Settings.Select(kv => kv.Key + "=" + kv.Value).ToArray(), new UTF8Encoding(false)); }
            catch { }
        }

        public static string DefaultAddonDir()
        {
            string parent = System.IO.Path.GetDirectoryName(ExeDir);
            if (parent != null && File.Exists(System.IO.Path.Combine(parent, "NaviLyrics.toc"))) return parent;
            string wow = @"C:\Program Files (x86)\World of Warcraft\_forever_\Interface\AddOns\NaviLyrics";
            return Directory.Exists(wow) ? wow : "";
        }

        [STAThread]
        static void Main()
        {
            try { SetProcessDPIAware(); } catch { }
            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);
            ServicePointManager.SecurityProtocol = SecurityProtocolType.Tls12;
            Load();
            Application.Run(new MainForm());
        }

        [DllImport("user32.dll")]
        static extern bool SetProcessDPIAware();
    }

    // ------------------------------------------------------------------ UI

    class NodeInfo
    {
        public List<Song> Songs;
        public int Depth;        // 0, 1 = groups, 2 = song
        public bool Loaded;
        public Song Song;
    }

    class MainForm : Form
    {
        List<Song> allSongs = new List<Song>();
        HashSet<string> selected = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        bool busy, suppressCheck, cancelSync;
        float scale = 1f;

        TextBox musicBox, addonBox, searchBox;
        ComboBox viewBox;
        TreeView tree;
        ListBox selList;
        Label summary, ffmpegLabel, statusLabel, hintLabel;
        CheckBox lrclibBox;
        Button syncBtn, rescanBtn, cancelBtn;
        ProgressBar progress;
        System.Windows.Forms.Timer scanTimer, searchTimer;

        static readonly Color Accent = Color.FromArgb(232, 170, 20);

        int S(int px) { return (int)Math.Round(px * scale); }

        public MainForm()
        {
            using (var g = CreateGraphics()) scale = g.DpiX / 96f;
            Text = "NaviLyrics Companion";
            Font = new Font("Segoe UI", 9f);
            Size = new Size(S(1180), S(760));
            MinimumSize = new Size(S(900), S(560));
            StartPosition = FormStartPosition.CenterScreen;
            try { Icon = Icon.ExtractAssociatedIcon(Application.ExecutablePath); } catch { }

            BuildLayout();

            musicBox.Text = App.Get("music", Environment.GetFolderPath(Environment.SpecialFolder.MyMusic));
            addonBox.Text = App.Get("addon", App.DefaultAddonDir());
            lrclibBox.Checked = App.Get("lrclib", "0") == "1";
            viewBox.SelectedIndex = Math.Min(2, Math.Max(0, int.Parse(App.Get("view", "0"))));
            try
            {
                if (File.Exists(App.SelectionPath))
                    foreach (string p in File.ReadAllLines(App.SelectionPath, Encoding.UTF8)) if (p.Length > 0) selected.Add(p);
            }
            catch { }
            UpdateFfmpeg();
            Shown += (s, e) => StartScan();
            FormClosing += (s, e) => SaveAll();
        }

        // ---------------- layout

        void BuildLayout()
        {
            var root = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 1, RowCount = 3, Padding = new Padding(S(10)) };
            root.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            root.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
            root.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            Controls.Add(root);

            // folders
            var top = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 4, RowCount = 2, AutoSize = true };
            top.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));
            top.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
            top.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));
            top.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));
            musicBox = new TextBox { Dock = DockStyle.Fill, ReadOnly = true };
            addonBox = new TextBox { Dock = DockStyle.Fill, ReadOnly = true };
            top.Controls.Add(MakeLabel("Music folder"), 0, 0);
            top.Controls.Add(musicBox, 1, 0);
            top.Controls.Add(MakeButton("Change...", (s, e) => PickFolder(musicBox, true)), 2, 0);
            rescanBtn = MakeButton("Rescan", (s, e) => StartScan());
            top.Controls.Add(rescanBtn, 3, 0);
            top.Controls.Add(MakeLabel("WoW addon folder"), 0, 1);
            top.Controls.Add(addonBox, 1, 1);
            top.Controls.Add(MakeButton("Change...", (s, e) => PickFolder(addonBox, false)), 2, 1);
            root.Controls.Add(top, 0, 0);

            // middle: library | selection
            var split = new SplitContainer { Dock = DockStyle.Fill, Orientation = Orientation.Vertical };
            root.Controls.Add(split, 0, 1);
            split.SplitterDistance = S(700);

            var left = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 1, RowCount = 3, Padding = new Padding(0, S(8), S(4), 0) };
            left.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            left.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
            left.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            var filterRow = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 4, AutoSize = true };
            filterRow.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));
            filterRow.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, S(200)));
            filterRow.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));
            filterRow.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
            viewBox = new ComboBox { DropDownStyle = ComboBoxStyle.DropDownList, Dock = DockStyle.Fill };
            viewBox.Items.AddRange(new object[] { "Artist  >  Album  >  Song", "Genre  >  Artist  >  Song", "Album  >  Song" });
            viewBox.SelectedIndexChanged += (s, e) => { App.Settings["view"] = viewBox.SelectedIndex.ToString(); BuildTree(); };
            searchBox = new TextBox { Dock = DockStyle.Fill };
            searchTimer = new System.Windows.Forms.Timer { Interval = 350 };
            searchTimer.Tick += (s, e) => { searchTimer.Stop(); BuildTree(); };
            searchBox.TextChanged += (s, e) => { searchTimer.Stop(); searchTimer.Start(); };
            filterRow.Controls.Add(MakeLabel("Show"), 0, 0);
            filterRow.Controls.Add(viewBox, 1, 0);
            filterRow.Controls.Add(MakeLabel("   Search"), 2, 0);
            filterRow.Controls.Add(searchBox, 3, 0);
            left.Controls.Add(filterRow, 0, 0);

            tree = new TreeView { Dock = DockStyle.Fill, CheckBoxes = true, HideSelection = false, ShowLines = false, FullRowSelect = true, ItemHeight = S(22) };
            tree.BeforeExpand += (s, e) => Populate(e.Node);
            tree.AfterCheck += OnAfterCheck;
            left.Controls.Add(tree, 0, 1);
            hintLabel = new Label { AutoSize = true, ForeColor = Color.DimGray, Padding = new Padding(0, S(4), 0, 0),
                Text = "Tick artists, albums or songs to put them in WoW.   [lyrics] = has an .lrc file.   [.flac] etc. = needs ffmpeg to convert." };
            left.Controls.Add(hintLabel, 0, 2);
            split.Panel1.Controls.Add(left);

            var right = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 1, RowCount = 7, Padding = new Padding(S(8), S(8), 0, 0) };
            right.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            right.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            right.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
            right.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            right.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            right.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            right.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            var selTitle = new Label { Text = "Going to WoW", AutoSize = true, Font = new Font("Segoe UI Semibold", 12f) };
            summary = new Label { AutoSize = true, ForeColor = Color.DimGray, Padding = new Padding(0, S(2), 0, S(6)) };
            selList = new ListBox { Dock = DockStyle.Fill, SelectionMode = SelectionMode.MultiExtended, IntegralHeight = false };
            selList.KeyDown += (s, e) => { if (e.KeyCode == Keys.Delete) RemoveSelectedFromList(); };
            var selButtons = new FlowLayoutPanel { AutoSize = true, Dock = DockStyle.Fill, Padding = new Padding(0, S(4), 0, S(4)) };
            selButtons.Controls.Add(MakeButton("Remove", (s, e) => RemoveSelectedFromList()));
            selButtons.Controls.Add(MakeButton("Clear all", (s, e) =>
            {
                if (selected.Count == 0) return;
                if (MessageBox.Show(this, "Remove all " + selected.Count + " songs from the selection?", "NaviLyrics", MessageBoxButtons.YesNo) != DialogResult.Yes) return;
                selected.Clear(); RefreshChecks(tree.Nodes); SelectionChanged();
            }));
            lrclibBox = new CheckBox { AutoSize = true, Text = "Look up missing lyrics on lrclib.net (sends artist + title to that site)" };
            lrclibBox.CheckedChanged += (s, e) => App.Settings["lrclib"] = lrclibBox.Checked ? "1" : "0";
            ffmpegLabel = new Label { AutoSize = true, MaximumSize = new Size(S(440), 0), Padding = new Padding(0, S(4), 0, S(4)) };
            syncBtn = new Button { Text = "Send to WoW", Dock = DockStyle.Fill, Height = S(44), BackColor = Accent, FlatStyle = FlatStyle.Flat,
                Font = new Font("Segoe UI Semibold", 11f), Margin = new Padding(0, S(6), 0, 0) };
            syncBtn.FlatAppearance.BorderSize = 0;
            syncBtn.Click += (s, e) => StartSync();
            right.Controls.Add(selTitle, 0, 0);
            right.Controls.Add(summary, 0, 1);
            right.Controls.Add(selList, 0, 2);
            right.Controls.Add(selButtons, 0, 3);
            right.Controls.Add(lrclibBox, 0, 4);
            right.Controls.Add(ffmpegLabel, 0, 5);
            right.Controls.Add(syncBtn, 0, 6);
            split.Panel2.Controls.Add(right);

            // status bar
            var bottom = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 3, AutoSize = true, Padding = new Padding(0, S(8), 0, 0) };
            bottom.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
            bottom.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, S(260)));
            bottom.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));
            statusLabel = new Label { AutoSize = true, Anchor = AnchorStyles.Left, Text = "Ready" };
            progress = new ProgressBar { Dock = DockStyle.Fill, Height = S(18) };
            cancelBtn = MakeButton("Cancel", (s, e) => { cancelSync = true; });
            cancelBtn.Visible = false;
            bottom.Controls.Add(statusLabel, 0, 0);
            bottom.Controls.Add(progress, 1, 0);
            bottom.Controls.Add(cancelBtn, 2, 0);
            root.Controls.Add(bottom, 0, 2);
        }

        Label MakeLabel(string t) { return new Label { Text = t, AutoSize = true, Anchor = AnchorStyles.Left, Padding = new Padding(0, 0, S(6), 0) }; }

        Button MakeButton(string t, EventHandler onClick)
        {
            var b = new Button { Text = t, AutoSize = true, MinimumSize = new Size(S(84), S(28)) };
            b.Click += onClick;
            return b;
        }

        void PickFolder(TextBox box, bool music)
        {
            using (var d = new FolderBrowserDialog())
            {
                d.SelectedPath = box.Text;
                d.Description = music ? "Pick the folder that contains your music" : "Pick the NaviLyrics folder inside WoW's Interface\\AddOns";
                if (d.ShowDialog(this) != DialogResult.OK) return;
                if (!music && !File.Exists(Path.Combine(d.SelectedPath, "NaviLyrics.toc")))
                {
                    MessageBox.Show(this, "That folder doesn't contain NaviLyrics.toc.\nPick ...\\Interface\\AddOns\\NaviLyrics", "NaviLyrics");
                    return;
                }
                box.Text = d.SelectedPath;
                App.Settings[music ? "music" : "addon"] = d.SelectedPath;
                App.Save();
                if (music) StartScan();
            }
        }

        void UpdateFfmpeg()
        {
            string ff = Syncer.FindFfmpeg();
            if (ff != null)
            {
                ffmpegLabel.ForeColor = Color.SeaGreen;
                ffmpegLabel.Text = "ffmpeg found: FLAC / M4A / other songs will be converted to MP3.";
            }
            else
            {
                ffmpegLabel.ForeColor = Color.Firebrick;
                ffmpegLabel.Text = "ffmpeg not found: only MP3 and OGG songs can go to WoW (FLAC, M4A... are skipped). " +
                                   "To convert them, install ffmpeg (for example: winget install Gyan.FFmpeg) or put ffmpeg.exe next to this app, then restart it.";
            }
        }

        // ---------------- scanning

        void StartScan()
        {
            if (busy) return;
            busy = true;
            SetBusy(true);
            string root = musicBox.Text;
            tree.Nodes.Clear();
            scanTimer = new System.Windows.Forms.Timer { Interval = 200 };
            scanTimer.Tick += (s, e) =>
            {
                if (Library.ToRead > 0)
                {
                    progress.Maximum = Library.ToRead;
                    progress.Value = Math.Min(Library.ToRead, Library.Read);
                    statusLabel.Text = "Reading song tags: " + Library.Read + " / " + Library.ToRead + "  (only the first scan is slow)";
                }
                else statusLabel.Text = Library.Phase + " " + Library.Found + " found";
            };
            scanTimer.Start();
            var th = new Thread(() =>
            {
                List<Song> songs;
                try { songs = Library.Scan(root); }
                catch (Exception ex) { songs = new List<Song>(); BeginInvoke((Action)(() => MessageBox.Show(this, ex.Message, "Scan failed"))); }
                BeginInvoke((Action)(() =>
                {
                    scanTimer.Stop();
                    allSongs = songs;
                    var known = new HashSet<string>(songs.Select(x => x.Path), StringComparer.OrdinalIgnoreCase);
                    selected.RemoveWhere(p => !known.Contains(p));
                    busy = false;
                    SetBusy(false);
                    progress.Value = 0;
                    statusLabel.Text = songs.Count + " songs in " + root;
                    BuildTree();
                    SelectionChanged();
                }));
            });
            th.IsBackground = true;
            th.Start();
        }

        void SetBusy(bool b)
        {
            syncBtn.Enabled = !b;
            rescanBtn.Enabled = !b;
            tree.Enabled = !b;
            selList.Enabled = !b;
        }

        // ---------------- tree

        Func<Song, string>[] Levels()
        {
            switch (viewBox.SelectedIndex)
            {
                case 1: return new Func<Song, string>[] { s => s.FirstGenre, s => s.GroupArtist };
                case 2: return new Func<Song, string>[] { s => s.AlbumName + "  -  " + s.GroupArtist };
                default: return new Func<Song, string>[] { s => s.GroupArtist, s => s.AlbumName };
            }
        }

        void BuildTree()
        {
            if (busy) return;
            string q = searchBox.Text.Trim().ToLowerInvariant();
            List<Song> songs = q.Length == 0 ? allSongs : allSongs.Where(s =>
                (s.Title + " " + s.Artist + " " + s.AlbumArtist + " " + s.Album + " " + s.Genre).ToLowerInvariant().Contains(q)).ToList();

            tree.BeginUpdate();
            tree.Nodes.Clear();
            var levels = Levels();
            var nodes = songs.GroupBy(levels[0], StringComparer.OrdinalIgnoreCase)
                             .OrderBy(g => g.Key, StringComparer.OrdinalIgnoreCase)
                             .Select(g => MakeGroupNode(g.Key, g.ToList(), 0)).ToArray();
            tree.Nodes.AddRange(nodes);
            if (q.Length > 0 && songs.Count <= 400) tree.ExpandAll();
            tree.EndUpdate();
            hintLabel.Text = q.Length > 0
                ? songs.Count + " songs match \"" + searchBox.Text.Trim() + "\""
                : "Tick artists, albums or songs to put them in WoW.   [lyrics] = has an .lrc file.   [.flac] etc. = needs ffmpeg.";
        }

        bool AllSelected(List<Song> songs)
        {
            foreach (var s in songs) if (!selected.Contains(s.Path)) return false;
            return songs.Count > 0;
        }

        int CountSelected(List<Song> songs)
        {
            int n = 0;
            foreach (var s in songs) if (selected.Contains(s.Path)) n++;
            return n;
        }

        string GroupText(string name, List<Song> songs)
        {
            int sel = CountSelected(songs);
            string t = name + "   (" + songs.Count + (songs.Count == 1 ? " song" : " songs");
            if (sel > 0 && sel < songs.Count) t += ", " + sel + " ticked";
            return t + ")";
        }

        TreeNode MakeGroupNode(string name, List<Song> songs, int depth)
        {
            var n = new TreeNode(GroupText(name, songs)) { Tag = new NodeInfo { Songs = songs, Depth = depth }, Name = name };
            n.Checked = AllSelected(songs);
            n.Nodes.Add(new TreeNode("..."));   // placeholder until expanded
            return n;
        }

        TreeNode MakeSongNode(Song s, string groupArtist)
        {
            string t = (s.Track > 0 ? s.Track.ToString("00") + ".  " : "") + s.Title;
            if (s.Artist.Length > 0 && !string.Equals(s.Artist, groupArtist, StringComparison.OrdinalIgnoreCase)) t += "   -  " + s.Artist;
            if (s.Duration > 0) t += "   " + ((int)s.Duration / 60) + ":" + ((int)s.Duration % 60).ToString("00");
            if (s.HasLrc) t += "   [lyrics]";
            if (!s.Playable) t += "   [" + s.Ext + "]";
            var n = new TreeNode(t) { Tag = new NodeInfo { Songs = new List<Song> { s }, Depth = 9, Loaded = true, Song = s } };
            n.Checked = selected.Contains(s.Path);
            if (!s.Playable && Syncer.FindFfmpegCached() == null) n.ForeColor = Color.Gray;
            return n;
        }

        void Populate(TreeNode node)
        {
            var info = node.Tag as NodeInfo;
            if (info == null || info.Loaded) return;
            info.Loaded = true;
            var levels = Levels();
            suppressCheck = true;
            tree.BeginUpdate();
            node.Nodes.Clear();
            if (info.Depth + 1 < levels.Length)
            {
                var f = levels[info.Depth + 1];
                node.Nodes.AddRange(info.Songs.GroupBy(f, StringComparer.OrdinalIgnoreCase)
                    .OrderBy(g => g.Key, StringComparer.OrdinalIgnoreCase)
                    .Select(g => MakeGroupNode(g.Key, g.ToList(), info.Depth + 1)).ToArray());
            }
            else
            {
                string groupArtist = info.Songs.Count > 0 ? info.Songs[0].GroupArtist : "";
                node.Nodes.AddRange(info.Songs.OrderBy(s => s.Album, StringComparer.OrdinalIgnoreCase).ThenBy(s => s.Track).ThenBy(s => s.Title)
                    .Select(s => MakeSongNode(s, groupArtist)).ToArray());
            }
            tree.EndUpdate();
            suppressCheck = false;
        }

        void OnAfterCheck(object sender, TreeViewEventArgs e)
        {
            if (suppressCheck || e.Action == TreeViewAction.Unknown) return;
            var info = e.Node.Tag as NodeInfo;
            if (info == null) return;
            foreach (var s in info.Songs)
            {
                if (e.Node.Checked) selected.Add(s.Path); else selected.Remove(s.Path);
            }
            suppressCheck = true;
            SetChildren(e.Node, e.Node.Checked);
            for (TreeNode p = e.Node.Parent; p != null; p = p.Parent) UpdateNode(p);
            UpdateNode(e.Node);
            suppressCheck = false;
            SelectionChanged();
        }

        void UpdateNode(TreeNode n)
        {
            var info = n.Tag as NodeInfo;
            if (info == null) return;
            n.Checked = AllSelected(info.Songs);
            if (info.Song == null) n.Text = GroupText(n.Name, info.Songs);
        }

        void SetChildren(TreeNode n, bool state)
        {
            foreach (TreeNode c in n.Nodes)
            {
                if (c.Tag == null) continue;
                c.Checked = state;
                UpdateNode(c);
                SetChildren(c, state);
            }
        }

        void RefreshChecks(TreeNodeCollection nodes)
        {
            suppressCheck = true;
            foreach (TreeNode n in nodes)
            {
                UpdateNode(n);
                RefreshChecks(n.Nodes);
            }
            suppressCheck = false;
        }

        // ---------------- selection list

        List<Song> SelectedSongs()
        {
            return allSongs.Where(s => selected.Contains(s.Path))
                .OrderBy(s => s.GroupArtist, StringComparer.OrdinalIgnoreCase).ThenBy(s => s.Album, StringComparer.OrdinalIgnoreCase)
                .ThenBy(s => s.Track).ThenBy(s => s.Title).ToList();
        }

        class SongItem
        {
            public Song Song;
            public override string ToString() { return Song.GroupArtist + "  -  " + Song.Title + (Song.Playable ? "" : "   [" + Song.Ext + "]"); }
        }

        void SelectionChanged()
        {
            var list = SelectedSongs();
            selList.BeginUpdate();
            selList.Items.Clear();
            selList.Items.AddRange(list.Select(s => (object)new SongItem { Song = s }).ToArray());
            selList.EndUpdate();

            bool ff = Syncer.FindFfmpegCached() != null;
            int convert = list.Count(s => !s.Playable);
            int lrc = list.Count(s => s.HasLrc);
            double bytes = 0;
            foreach (var s in list)
                bytes += s.Playable ? s.Size : (ff ? s.Duration * 190000 / 8 : 0);
            string t = list.Count + " songs   |   " + lrc + " with .lrc lyrics";
            if (convert > 0) t += "\n" + convert + (ff ? " will be converted to MP3" : " FLAC/M4A/other songs will be SKIPPED (no ffmpeg)");
            t += "\nAbout " + (bytes / 1024 / 1024 / 1024).ToString("0.0") + " GB in the WoW folder" +
                 " (MP3/OGG on the same drive as WoW take no extra space)";
            summary.Text = t;
            syncBtn.Text = list.Count > 0 ? "Send " + list.Count + " songs to WoW" : "Send to WoW";
        }

        void RemoveSelectedFromList()
        {
            if (selList.SelectedItems.Count == 0) return;
            foreach (SongItem it in selList.SelectedItems.Cast<SongItem>().ToList()) selected.Remove(it.Song.Path);
            RefreshChecks(tree.Nodes);
            SelectionChanged();
        }

        // ---------------- sync

        void StartSync()
        {
            if (busy) return;
            string addon = addonBox.Text;
            if (!File.Exists(Path.Combine(addon, "NaviLyrics.toc")))
            {
                MessageBox.Show(this, "Pick the WoW addon folder first (...\\Interface\\AddOns\\NaviLyrics).", "NaviLyrics");
                return;
            }
            var songs = SelectedSongs();
            if (songs.Count == 0 &&
                MessageBox.Show(this, "Nothing is ticked. This will remove all songs from WoW. Continue?", "NaviLyrics", MessageBoxButtons.YesNo) != DialogResult.Yes)
                return;

            SaveAll();
            busy = true; cancelSync = false;
            SetBusy(true);
            cancelBtn.Visible = true;
            bool lrclib = lrclibBox.Checked;
            var th = new Thread(() =>
            {
                Syncer.Result r = null;
                string error = null;
                try
                {
                    r = Syncer.Run(songs, addon, lrclib, (i, n, label) => BeginInvoke((Action)(() =>
                    {
                        progress.Maximum = Math.Max(1, n);
                        progress.Value = Math.Min(n, i);
                        statusLabel.Text = n > 0 && i < n ? "Sending " + (i + 1) + " / " + n + ":  " + label : "Finishing...";
                    })), () => cancelSync);
                }
                catch (Exception ex) { error = ex.Message; }
                BeginInvoke((Action)(() => SyncDone(r, error)));
            });
            th.IsBackground = true;
            th.Start();
        }

        void SyncDone(Syncer.Result r, string error)
        {
            busy = false;
            SetBusy(false);
            cancelBtn.Visible = false;
            progress.Value = 0;
            if (error != null)
            {
                statusLabel.Text = "Sync failed";
                MessageBox.Show(this, "Sync failed:\n" + error +
                    "\n\nIf it says access is denied, close WoW and try again, or run this app as administrator.", "NaviLyrics");
                return;
            }
            if (cancelSync)
            {
                statusLabel.Text = "Cancelled - WoW's song list was not changed.";
                return;
            }
            statusLabel.Text = "Done: " + r.Songs + " songs in WoW";
            var msg = new StringBuilder();
            msg.AppendLine(r.Songs + " songs are now in WoW.");
            msg.AppendLine("Lyrics: " + r.Synced + " synced, " + r.Plain + " unsynced, " + r.None + " none.");
            if (r.Skipped > 0) msg.AppendLine(r.Skipped + " songs skipped (need ffmpeg to convert).");
            if (r.Removed > 0) msg.AppendLine(r.Removed + " old songs removed from the WoW folder.");
            if (r.Errors.Count > 0)
            {
                msg.AppendLine(r.Errors.Count + " songs failed, for example:");
                foreach (string e in r.Errors.Take(3)) msg.AppendLine("  " + e);
            }
            msg.AppendLine();
            msg.AppendLine(r.NewFiles > 0
                ? "Restart WoW completely to load the new songs (/reload is not enough for new files)."
                : "No new song files: typing /reload in WoW is enough.");
            MessageBox.Show(this, msg.ToString(), "NaviLyrics");
        }

        void SaveAll()
        {
            App.Settings["music"] = musicBox.Text;
            App.Settings["addon"] = addonBox.Text;
            App.Save();
            try { File.WriteAllLines(App.SelectionPath, selected.ToArray(), new UTF8Encoding(false)); } catch { }
        }
    }
}
