using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Threading;
using System.Windows.Controls;
using System.Windows.Media;
using GameReaderCommon;
using NAudio.CoreAudioApi;
using NAudio.Wave;
using NAudio.Wave.SampleProviders;
using Newtonsoft.Json;
using Newtonsoft.Json.Linq;
using SimHub.Plugins;

namespace DawnwalkerHaptics
{
    /// <summary>One kind of game event and how it feels.</summary>
    public class EffectSettings
    {
        public string Kind = "";        // dealt / taken / spell / event
        public string Label = "";
        public bool Enabled = true;
        public double Frequency = 40;   // Hz
        public double DurationMs = 150;
        public double Strength = 100;   // %
        public string Style = "punch";  // punch / surge / rumble
    }

    public class ChannelSettings
    {
        public string Name = "";
        public double Gain = 100;       // 0..100 %
        public Dictionary<string, bool> Routes = new Dictionary<string, bool>();
        public bool Plays(string kind) => Routes != null && Routes.TryGetValue(kind, out var on) && on;
        public void Set(string kind, bool on) { if (Routes == null) Routes = new Dictionary<string, bool>(); Routes[kind] = on; }
        [JsonIgnore] public bool Active => Name.IndexOf("not active", StringComparison.OrdinalIgnoreCase) < 0;
    }

    public class DeviceSettings
    {
        public string DeviceId = "";
        public string Name = "";
        public bool Enabled = true;
        public List<ChannelSettings> Channels = new List<ChannelSettings>();
    }

    public class Settings
    {
        public string EventFile = @"D:\SteamLibrary\steamapps\common\The Blood of Dawnwalker\Dawnwalker\Binaries\Win64\ue4ss\Mods\DawnwalkerHaptics\haptics.txt";
        public bool Enabled = true;
        public double Volume = 0.8;
        public bool RoutingInitialised = false;
        public List<EffectSettings> Effects = new List<EffectSettings>();
        public List<DeviceSettings> Devices = new List<DeviceSettings>();
    }

    [PluginDescription("Bass shaker effects for The Blood of Dawnwalker: hits you deal, hits you take, spells and story events (needs the UE4SS mod DawnwalkerHaptics)")]
    [PluginAuthor("DawnwalkerHaptics")]
    [PluginName("Dawnwalker Haptics")]
    public class DawnwalkerHapticsPlugin : IPlugin, IDataPlugin, IWPFSettingsV2
    {
        public static readonly string[] Kinds = { "dealt", "taken", "spell", "event" };

        public PluginManager PluginManager { get; set; }
        public ImageSource PictureIcon => null;
        public string LeftMenuTitle => "Dawnwalker Haptics";

        public Settings Settings { get; private set; } = new Settings();
        public string Status { get; private set; } = "Starting";
        public int EventCountForUi => _count;
        public string LastEventForUi => _lastUtc == DateTime.MinValue ? "none" : $"{_lastKind} at {_lastUtc.ToLocalTime():HH:mm:ss}";

        static string SimHubDir => AppDomain.CurrentDomain.BaseDirectory;
        static string SettingsPath => Path.Combine(SimHubDir, "PluginsData", "DawnwalkerHaptics.json");
        static string ShakeItPath => Path.Combine(SimHubDir, "PluginsData", "Common", "ShakeITBassShakersSettingsV2.json");

        readonly object _audioLock = new object();
        readonly List<Output> _outputs = new List<Output>();
        readonly Dictionary<string, int> _counts = Kinds.ToDictionary(k => k, k => 0);
        Thread _watcher;
        volatile bool _running;
        long _lastSeq = -1;
        string _session = null;
        int _count;
        string _lastKind = "";
        double _lastIntensity, _lastDurationMs = 150;
        DateTime _lastUtc = DateTime.MinValue;
        DateTime _lastFileWriteUtc = DateTime.MinValue;

        class Output
        {
            public DeviceSettings Cfg;
            public WasapiOut Out;
            public MixingSampleProvider Mixer;
            public int Channels;
        }

        public void Init(PluginManager pluginManager)
        {
            LoadSettings();
            if (Settings.Devices.Count == 0)
            {
                bool ok = ImportFromShakeIt(out var msg);
                Log(msg);
                Settings.RoutingInitialised = false;
            }
            if (!Settings.RoutingInitialised && Settings.Devices.Count > 0)
            {
                ApplyDefaultSplit();
                Settings.RoutingInitialised = true;
            }
            SaveSettings();

            pluginManager.AddProperty("Pulse", GetType(), 0.0, "0-100, decays after each event");
            pluginManager.AddProperty("LastKind", GetType(), "", "dealt / taken / spell / event");
            pluginManager.AddProperty("EventCount", GetType(), 0, "Events received from the game");
            foreach (var k in Kinds) pluginManager.AddProperty("Count_" + k, GetType(), 0, k + " events received");
            pluginManager.AddProperty("GameLinkActive", GetType(), false, "Event file updated in the last 10 minutes");
            StartAudio();
            _running = true;
            _watcher = new Thread(WatchLoop) { IsBackground = true, Name = "DawnwalkerHaptics watcher" };
            _watcher.Start();
        }

        public void DataUpdate(PluginManager pluginManager, ref GameData data)
        {
            double ms = (DateTime.UtcNow - _lastUtc).TotalMilliseconds;
            double pulse = ms < _lastDurationMs ? 100.0 * _lastIntensity * (1 - ms / _lastDurationMs) : 0;
            pluginManager.SetPropertyValue("Pulse", GetType(), pulse);
            pluginManager.SetPropertyValue("LastKind", GetType(), _lastKind);
            pluginManager.SetPropertyValue("EventCount", GetType(), _count);
            foreach (var k in Kinds) pluginManager.SetPropertyValue("Count_" + k, GetType(), _counts[k]);
            pluginManager.SetPropertyValue("GameLinkActive", GetType(), (DateTime.UtcNow - _lastFileWriteUtc).TotalMinutes < 10);
        }

        public void End(PluginManager pluginManager)
        {
            _running = false;
            SaveSettings();
            StopAudio();
        }

        public Control GetWPFSettingsControl(PluginManager pluginManager) => new SettingsControl(this);

        // ---------- settings ----------
        static List<EffectSettings> DefaultEffects() => new List<EffectSettings>
        {
            new EffectSettings { Kind = "dealt", Label = "Your hits",        Frequency = 45, DurationMs = 140, Strength = 85,  Style = "punch"  },
            new EffectSettings { Kind = "taken", Label = "Hits on you",      Frequency = 30, DurationMs = 230, Strength = 100, Style = "punch"  },
            new EffectSettings { Kind = "spell", Label = "Spells and magic", Frequency = 38, DurationMs = 480, Strength = 75,  Style = "surge"  },
            new EffectSettings { Kind = "event", Label = "Story events",     Frequency = 26, DurationMs = 1100, Strength = 90, Style = "rumble" },
        };

        public EffectSettings Effect(string kind) => Settings.Effects.FirstOrDefault(e => e.Kind == kind);

        void LoadSettings()
        {
            try { if (File.Exists(SettingsPath)) Settings = JsonConvert.DeserializeObject<Settings>(File.ReadAllText(SettingsPath)) ?? new Settings(); }
            catch { Settings = new Settings(); }
            if (Settings.Devices == null) Settings.Devices = new List<DeviceSettings>();
            if (Settings.Effects == null) Settings.Effects = new List<EffectSettings>();
            foreach (var d in DefaultEffects())
                if (Effect(d.Kind) == null) Settings.Effects.Add(d);
        }

        public void SaveSettings()
        {
            try
            {
                Directory.CreateDirectory(Path.GetDirectoryName(SettingsPath));
                File.WriteAllText(SettingsPath, JsonConvert.SerializeObject(Settings, Formatting.Indented));
            }
            catch { }
        }

        /// <summary>
        /// Default split over the active channels, in order across outputs. With 10 channels (5 + 5):
        /// output 1 channels 1-3 = your hits, output 2 channels 1-3 = hits on you,
        /// the last 2 of each output = spells, and story events on all 10.
        /// </summary>
        public void ApplyDefaultSplit()
        {
            var perDevice = Settings.Devices.Select(d => d.Channels.Where(c => c.Active).ToList()).ToList();
            int total = perDevice.Sum(l => l.Count);
            foreach (var ch in Settings.Devices.SelectMany(d => d.Channels))
                foreach (var k in Kinds) ch.Set(k, false);
            if (total == 0) return;
            if (total < 4)
            {
                foreach (var ch in perDevice.SelectMany(l => l)) foreach (var k in Kinds) ch.Set(k, true);
                return;
            }
            for (int d = 0; d < perDevice.Count; d++)
            {
                var list = perDevice[d];
                int spellCount = list.Count >= 4 ? 2 : list.Count >= 2 ? 1 : 0;
                string main = perDevice.Count == 1 ? null : (d % 2 == 0 ? "dealt" : "taken");
                for (int i = 0; i < list.Count; i++)
                {
                    var ch = list[i];
                    ch.Set("event", true);
                    if (i >= list.Count - spellCount) ch.Set("spell", true);
                    else if (main != null) ch.Set(main, true);
                    else ch.Set(i % 2 == 0 ? "dealt" : "taken", true);   // single output: alternate
                }
            }
        }

        /// <summary>Copy enabled outputs and channel names from ShakeIt Bass Shakers' active profile.</summary>
        public bool ImportFromShakeIt(out string message)
        {
            try
            {
                var root = JObject.Parse(File.ReadAllText(ShakeItPath));
                var activeId = (string)root["activeProfileId"];
                var profile = (root["Profiles"] as JArray)?.FirstOrDefault(p => (string)p["ProfileId"] == activeId);
                var outputs = (profile?["OutputManager"]?["ChannelsSettingsV3"] ?? root["OutputManager"]?["ChannelsSettingsV3"]) as JArray;
                if (outputs == null) { message = "No ShakeIt outputs found"; return false; }

                var live = new Dictionary<string, MMDevice>(StringComparer.OrdinalIgnoreCase);
                try { foreach (var d in ListDevices()) live[d.ID] = d; }
                catch (Exception ex) { Log("Listing audio devices failed: " + ex.Message); }
                var result = new List<DeviceSettings>();
                foreach (var o in outputs.Where(o => (bool?)o["IsEnabled"] == true))
                {
                    var id = (string)o["OutputId"];
                    var ds = new DeviceSettings { DeviceId = id, Name = (string)o["Name"], Enabled = true };
                    int channels = 8;
                    try { if (live.TryGetValue(id, out var dev)) channels = dev.AudioClient.MixFormat.Channels; }
                    catch (Exception ex) { Log($"Reading channel count of {ds.Name} failed: {ex.Message}"); }

                    int mode = (int?)o["AudioMode"] ?? 3;
                    string[] modeKeys = mode == 3 ? new[] { "Custom" } : mode == 2 ? new[] { "Quad" } : mode == 1 ? new[] { "Stereo" } : new[] { "Mono", "Stereo" };
                    var maps = o["GlobalChannelsSettings"] as JObject;
                    string store = modeKeys.Select(k => (string)maps?[k]?["MapsStore"]).FirstOrDefault(s => s != null)
                                   ?? maps?.Properties().Select(p => (string)p.Value["MapsStore"]).FirstOrDefault();
                    var parsed = (store ?? "").Split('|').Where(s => s.Length > 0).Select(s => s.Split(';')).ToList();

                    for (int c = 0; c < channels; c++)
                    {
                        var e = parsed.FirstOrDefault(p => p.Length > 3 && p[0] == c.ToString());
                        bool on = e != null && e[1] == "1";
                        string name = e != null && e[3].Length > 0 ? e[3] : DefaultChannelName(c);
                        if (!on && name.IndexOf("not active", StringComparison.OrdinalIgnoreCase) < 0) name += " (not active)";
                        double gain = e != null && double.TryParse(e[2], out var g) ? g : 100;
                        ds.Channels.Add(new ChannelSettings { Name = name, Gain = gain });
                    }
                    result.Add(ds);
                }
                if (result.Count == 0) { message = "ShakeIt has no enabled outputs"; return false; }
                Settings.Devices = result;
                message = $"Imported {result.Count} output(s) from ShakeIt profile '{(string)profile?["Name"]}'";
                return true;
            }
            catch (Exception ex) { message = "Import failed: " + ex.Message; return false; }
        }

        public static void Log(string msg)
        {
            try { SimHub.Logging.Current.Info("[DawnwalkerHaptics] " + msg); } catch { }
        }

        public bool HasRouting(string kind) => Settings.Devices.Any(d => d.Enabled && d.Channels.Any(c => c.Plays(kind)));

        public static string DefaultChannelName(int c)
        {
            string[] n = { "Front Left", "Front Right", "Center", "LFE", "Rear Left", "Rear Right", "Side Left", "Side Right" };
            return c < n.Length ? n[c] : "Channel " + (c + 1);
        }

        public static void EnsureChannels(DeviceSettings ds, int channels)
        {
            while (ds.Channels.Count < channels) ds.Channels.Add(new ChannelSettings { Name = DefaultChannelName(ds.Channels.Count) });
        }

        // ---------- audio ----------
        public static MMDevice[] ListDevices()
        {
            using (var en = new MMDeviceEnumerator())
                return en.EnumerateAudioEndPoints(DataFlow.Render, DeviceState.Active).ToArray();
        }

        public void StartAudio()
        {
            lock (_audioLock)
            {
                StopAudio();
                var msgs = new List<string>();
                var live = ListDevices();
                foreach (var ds in Settings.Devices.Where(d => d.Enabled))
                {
                    var dev = live.FirstOrDefault(d => string.Equals(d.ID, ds.DeviceId, StringComparison.OrdinalIgnoreCase))
                              ?? live.FirstOrDefault(d => d.FriendlyName == ds.Name);
                    if (dev == null) { msgs.Add(ds.Name + ": not connected"); continue; }
                    try
                    {
                        var mix = dev.AudioClient.MixFormat;
                        EnsureChannels(ds, mix.Channels);
                        var mixer = new MixingSampleProvider(WaveFormat.CreateIeeeFloatWaveFormat(mix.SampleRate, mix.Channels)) { ReadFully = true };
                        var o = new WasapiOut(dev, AudioClientShareMode.Shared, true, 20);
                        o.Init(new FloatToDeviceFormat(mixer, mix));
                        o.Play();
                        _outputs.Add(new Output { Cfg = ds, Out = o, Mixer = mixer, Channels = mix.Channels });
                        msgs.Add($"{dev.FriendlyName}: {mix.Channels} ch OK");
                    }
                    catch (Exception ex) { msgs.Add(ds.Name + ": " + ex.Message); }
                }
                Status = msgs.Count == 0 ? "No outputs enabled" : string.Join("   •   ", msgs);
            }
        }

        void StopAudio()
        {
            lock (_audioLock)
            {
                foreach (var o in _outputs) { try { o.Out.Stop(); o.Out.Dispose(); } catch { } }
                _outputs.Clear();
            }
        }

        public void Trigger(string kind, double intensity) => Trigger(kind, intensity, null, -1);

        /// <summary>Play an effect. If onlyDevice/onlyChannel are given, play just there (channel test).</summary>
        public void Trigger(string kind, double intensity, DeviceSettings onlyDevice, int onlyChannel)
        {
            var fx = Effect(kind);
            if (fx == null) return;
            intensity = Math.Max(0, Math.Min(1, intensity));
            if (onlyDevice == null)
            {
                _count++;
                if (_counts.ContainsKey(kind)) _counts[kind]++;
                _lastKind = kind;
                _lastIntensity = intensity;
                _lastDurationMs = fx.DurationMs;
                _lastUtc = DateTime.UtcNow;
                if (!Settings.Enabled || !fx.Enabled) return;
            }
            double amp = intensity * Settings.Volume * fx.Strength / 100.0;
            Output[] outs;
            lock (_audioLock) outs = _outputs.ToArray();
            foreach (var o in outs)
            {
                if (onlyDevice != null && o.Cfg != onlyDevice) continue;
                var gains = new float[o.Channels];
                bool any = false;
                for (int c = 0; c < o.Channels && c < o.Cfg.Channels.Count; c++)
                {
                    var ch = o.Cfg.Channels[c];
                    bool on = onlyChannel >= 0 ? c == onlyChannel : ch.Plays(kind);
                    if (on) { gains[c] = (float)(ch.Gain / 100.0); any = true; }
                }
                if (any) o.Mixer.AddMixerInput(new Effect(o.Mixer.WaveFormat, fx.Style, fx.Frequency, fx.DurationMs, amp, gains));
            }
        }

        // ---------- game link ----------
        // The game mod writes the last few events, one per line: "seq|kind|intensity".
        void WatchLoop()
        {
            DateTime lastWrite = DateTime.MinValue;
            bool first = true;
            while (_running)
            {
                try
                {
                    var path = Settings.EventFile;
                    if (File.Exists(path))
                    {
                        var w = File.GetLastWriteTimeUtc(path);
                        if (w != lastWrite)
                        {
                            lastWrite = w;
                            _lastFileWriteUtc = w;
                            string text;
                            using (var fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete))
                            using (var sr = new StreamReader(fs)) text = sr.ReadToEnd();
                            var lines = text.Split(new[] { '\r', '\n' }, StringSplitOptions.RemoveEmptyEntries);
                            // "session|<id>" changes every time the game starts: forget the old numbers
                            var sessionLine = lines.FirstOrDefault(l => l.StartsWith("session|", StringComparison.Ordinal));
                            string session = sessionLine?.Substring(8).Trim() ?? "";
                            if (session != _session)
                            {
                                if (!first) _lastSeq = long.MinValue;   // new game run: every line in it is new
                                _session = session;
                            }
                            long maxSeq = _lastSeq;
                            foreach (var line in lines)
                            {
                                var parts = line.Trim().Split('|');
                                if (parts.Length < 3 || !long.TryParse(parts[0], out var seq)) continue;
                                if (!first && seq > _lastSeq)
                                {
                                    double.TryParse(parts[2], NumberStyles.Float, CultureInfo.InvariantCulture, out var inten);
                                    Trigger(parts[1].Trim().ToLowerInvariant(), inten);
                                }
                                if (seq > maxSeq) maxSeq = seq;
                            }
                            _lastSeq = maxSeq;
                            first = false;
                        }
                    }
                }
                catch { /* file mid-write; retry next tick */ }
                Thread.Sleep(4);
            }
        }
    }

    /// <summary>
    /// Low-frequency effect with per-channel gains.
    /// punch  = fast attack, quick decay, slight pitch drop (hits).
    /// surge  = swells in, pitch rises, 9 Hz tremolo (spells).
    /// rumble = slow swell, long tail, two detuned tones beating (story events).
    /// </summary>
    class Effect : ISampleProvider
    {
        readonly int _total, _channels;
        readonly double _f0, _amp, _rate;
        readonly string _style;
        readonly float[] _gains;
        int _pos;
        double _phase, _phase2;

        public Effect(WaveFormat fmt, string style, double freq, double durationMs, double amp, float[] gains)
        {
            WaveFormat = fmt;
            _rate = fmt.SampleRate;
            _channels = fmt.Channels;
            _style = style ?? "punch";
            _f0 = freq;
            _amp = amp;
            _gains = gains;
            _total = Math.Max(1, (int)(_rate * durationMs / 1000.0));
        }

        public WaveFormat WaveFormat { get; }

        public int Read(float[] buffer, int offset, int count)
        {
            int frames = Math.Min(count / _channels, _total - _pos);
            if (frames <= 0) return 0;
            for (int i = 0; i < frames; i++, _pos++)
            {
                double t = _pos / (double)_total;
                double sec = _pos / _rate;
                double s;
                switch (_style)
                {
                    case "surge":
                    {
                        double env = Math.Sin(Math.PI * Math.Min(1, t / 0.35) / 2) * (t < 0.7 ? 1 : (1 - t) / 0.3);
                        double trem = 0.7 + 0.3 * Math.Sin(2 * Math.PI * 9 * sec);
                        _phase += 2 * Math.PI * _f0 * (0.8 + 0.45 * t) / _rate;
                        s = Math.Sin(_phase) * env * trem;
                        break;
                    }
                    case "rumble":
                    {
                        double env = Math.Min(1, t / 0.25) * Math.Exp(-2.2 * Math.Max(0, t - 0.25));
                        _phase += 2 * Math.PI * _f0 / _rate;
                        _phase2 += 2 * Math.PI * (_f0 * 1.12) / _rate;
                        s = (0.6 * Math.Sin(_phase) + 0.4 * Math.Sin(_phase2)) * env;
                        break;
                    }
                    default:
                    {
                        double env = Math.Min(1.0, _pos / (_rate * 0.004)) * Math.Exp(-4.0 * t);
                        _phase += 2 * Math.PI * _f0 * (1.25 - 0.25 * t) / _rate;
                        s = Math.Sin(_phase) * env;
                        break;
                    }
                }
                float v = (float)(s * _amp);
                int b = offset + i * _channels;
                for (int c = 0; c < _channels; c++) buffer[b + c] = v * _gains[c];
            }
            return frames * _channels;
        }
    }

    /// <summary>Feeds float samples to WASAPI using the device's own mix format (needed for >2 channels).</summary>
    class FloatToDeviceFormat : IWaveProvider
    {
        readonly ISampleProvider _src;
        float[] _buf = new float[0];
        public FloatToDeviceFormat(ISampleProvider src, WaveFormat deviceFormat) { _src = src; WaveFormat = deviceFormat; }
        public WaveFormat WaveFormat { get; }

        public int Read(byte[] buffer, int offset, int count)
        {
            int samples = count / 4;
            if (_buf.Length < samples) _buf = new float[samples];
            int read = _src.Read(_buf, 0, samples);
            Buffer.BlockCopy(_buf, 0, buffer, offset, read * 4);
            return read * 4;
        }
    }
}
