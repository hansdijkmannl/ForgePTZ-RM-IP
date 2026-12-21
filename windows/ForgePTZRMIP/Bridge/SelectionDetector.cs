namespace ForgePTZ.RMIP.Bridge;

/// <summary>
/// Counts panel → camera VISCA-over-IP packets and picks each panel's busiest
/// camera. Fed from the capture thread, read from the UI thread.
/// Same method as the macOS app's SelectionDetector.
/// </summary>
public sealed class SelectionDetector
{
    public sealed class State
    {
        public List<string> Panels { get; } = new();
        public Dictionary<string, string> Selected { get; } = new();
        public Dictionary<string, int> Traffic { get; } = new();
        public double? LastPacket { get; set; }
    }

    /// <summary>
    /// Commands in this window count towards a selection. An RM-IP500 at rest
    /// sends the selected camera only about two commands a second (and the
    /// others next to nothing), so the window has to hold a few of those.
    /// </summary>
    public double Window { get; set; } = 1.5;
    public int MinPackets { get; set; } = 2;
    public int Margin { get; set; } = 2;
    /// <summary>A packet within this time of one the other way is an answer to it.</summary>
    private const double ReplyTime = 0.005;

    private readonly object _lock = new();
    private readonly Dictionary<string, double> _lastSeen = new();
    private readonly Dictionary<string, int> _initiates = new();
    private readonly Dictionary<string, int> _replies = new();
    private readonly Dictionary<string, int> _sourceCount = new();
    private readonly Dictionary<string, HashSet<string>> _destinations = new();
    private readonly Dictionary<string, Dictionary<string, List<double>>> _hits = new();
    private readonly Dictionary<string, string> _selected = new();
    private double? _last;

    /// <summary>One packet: time in seconds (any epoch), source and destination IPv4.</summary>
    public void Feed(double time, string src, string dst)
    {
        lock (_lock)
        {
            // Initiator or replier: does it closely follow a packet the other way?
            if (_lastSeen.TryGetValue($"{dst}>{src}", out var back) && time - back <= ReplyTime)
                _replies[src] = _replies.GetValueOrDefault(src) + 1;
            else
                _initiates[src] = _initiates.GetValueOrDefault(src) + 1;
            _lastSeen[$"{src}>{dst}"] = time;
            _sourceCount[src] = _sourceCount.GetValueOrDefault(src) + 1;
            if (!_destinations.TryGetValue(src, out var set)) _destinations[src] = set = new HashSet<string>();
            set.Add(dst);
            if (!_hits.TryGetValue(src, out var perDst)) _hits[src] = perDst = new Dictionary<string, List<double>>();
            if (!perDst.TryGetValue(dst, out var times)) perDst[dst] = times = new List<double>();
            times.Add(time);
            _last = time;
        }
    }

    public State Evaluate(double now)
    {
        lock (_lock)
        {
            // Panels start exchanges, cameras answer them. Cameras also send a late
            // "completion" after a move, so they start about half of their traffic
            // themselves; a panel starts nearly all of it. Most panel-like first:
            // anything a panel talks to is a camera and can't be a panel itself.
            double Ratio(string ip) => _initiates.GetValueOrDefault(ip) / (double)(_replies.GetValueOrDefault(ip) + 1);
            var candidates = _initiates.Keys.Union(_replies.Keys)
                .Where(ip => _initiates.GetValueOrDefault(ip) > 2 * _replies.GetValueOrDefault(ip))
                .OrderByDescending(Ratio)
                .ToList();
            var panels = new HashSet<string>();
            var cameras = new HashSet<string>();
            foreach (var ip in candidates)
            {
                if (cameras.Contains(ip)) continue;
                panels.Add(ip);
                if (_destinations.TryGetValue(ip, out var d)) cameras.UnionWith(d);
            }
            if (panels.Count == 0 && _sourceCount.Count > 0)
            {
                var busiest = _sourceCount.MaxBy(kv => kv.Value).Key;
                panels.Add(busiest);
                if (_destinations.TryGetValue(busiest, out var d)) cameras.UnionWith(d);
            }

            var state = new State();
            var cutoff = now - Window;
            // Drop old packets everywhere (cameras' answers too), so nothing grows.
            foreach (var source in _hits.Keys.ToList())
            {
                var perDst = _hits[source];
                foreach (var dst in perDst.Keys.ToList())
                {
                    perDst[dst].RemoveAll(t => t < cutoff);
                    if (perDst[dst].Count == 0) perDst.Remove(dst);
                }
            }
            foreach (var panel in panels.OrderBy(p => p, StringComparer.Ordinal))
            {
                var perCamera = _hits.GetValueOrDefault(panel) ?? new Dictionary<string, List<double>>();
                _selected.TryGetValue(panel, out var current);
                string? best = null;
                int bestCount = 0, currentCount = 0;
                foreach (var (camera, recent) in perCamera)
                {
                    if (camera == current) currentCount = recent.Count;
                    if (recent.Count > bestCount) { bestCount = recent.Count; best = camera; }
                    state.Traffic[camera] = state.Traffic.GetValueOrDefault(camera) + recent.Count;
                }
                if (best != null && best != current && bestCount >= MinPackets && bestCount >= currentCount + Margin)
                    _selected[panel] = best;
                state.Panels.Add(panel);
                if (_selected.TryGetValue(panel, out var pick)) state.Selected[panel] = pick;
            }
            foreach (var camera in cameras)
                if (!state.Traffic.ContainsKey(camera)) state.Traffic[camera] = 0;
            state.LastPacket = _last;
            return state;
        }
    }
}
