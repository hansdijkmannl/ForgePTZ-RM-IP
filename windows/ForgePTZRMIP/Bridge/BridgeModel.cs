using System.Collections.ObjectModel;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Media;
using Avalonia.Threading;
using CommunityToolkit.Mvvm.ComponentModel;
using ForgePTZ.RMIP.Net;
using ForgePTZ.RMIP.Setup;

namespace ForgePTZ.RMIP.Bridge;

/// <summary>
/// Ties the Bridge together: the camera the RM-IP500 has selected, held steady
/// for a moment, is looked up in the camera → input table and routed to the
/// chosen destination: an ATEM aux, a vMix output or preview, or a Ross
/// Carbonite aux. Port of the macOS app's AppModel.
/// </summary>
public sealed partial class BridgeModel : ObservableObject
{
    public Settings Settings { get; }
    public RmSelection Rm { get; }
    public AtemSwitcher Atem { get; } = new();
    public VMixClient VMix { get; } = new();
    public RossTalkClient Ross { get; } = new();
    /// <summary>The cameras' own tally lamps, over VISCA.</summary>
    public ViscaTally Tally { get; } = new();
    private readonly DeviceFinder _finder;

    public ObservableCollection<CameraRow> Cameras { get; } = new();

    [ObservableProperty] private Destination _destination;
    [ObservableProperty] private int _aux;
    [ObservableProperty] private VMixTarget _vMixTarget;
    [ObservableProperty] private int _rossAux;
    [ObservableProperty] private bool _follow;
    /// <summary>Light the cameras' tally lamps from the switcher: red program, green preview.</summary>
    [ObservableProperty] private bool _tallyLamps;
    /// <summary>The panel's selection, held steady.</summary>
    [ObservableProperty] private string? _heldIp;
    [ObservableProperty] private string? _routeNote;
    [ObservableProperty] private string? _lastRouted;
    /// <summary>Bumped when anything shown in the status changes.</summary>
    [ObservableProperty] private int _revision;

    public const double HoldTime = 0.8;
    private (string Ip, DateTime Since)? _candidate;
    private string? _lastSentKey;
    private (string Ip, int Input, DateTime At)? _lastRoutedRaw;

    public BridgeModel(Settings settings, DeviceFinder finder)
    {
        Settings = settings;
        _finder = finder;
        Rm = new RmSelection(settings);
        _destination = settings.Destination;
        _aux = settings.AtemAux > 0 ? settings.AtemAux : 1;
        _vMixTarget = settings.VMixTarget;
        _rossAux = settings.RossAux > 0 ? settings.RossAux : 1;
        _follow = settings.Follow;
        _tallyLamps = settings.TallyLamps;
        Rm.OwnSourcePort = Tally.LocalPort;
        Rm.Resume();
        foreach (var m in settings.Mappings.OrderBy(m => m.Ip, NaturalComparer.Instance))
            Cameras.Add(new CameraRow(this, m));
        Atem.TablesChanged += TablesChanged;
        VMix.TablesChanged += TablesChanged;
        Atem.PropertyChanged += (_, _) => Bump();
        VMix.PropertyChanged += (_, _) => Bump();
        Ross.PropertyChanged += (_, _) => Bump();
        Rm.PropertyChanged += (_, _) => Bump();
        ConnectDestination();
        var tick = new DispatcherTimer(TimeSpan.FromMilliseconds(100), DispatcherPriority.Background, (_, _) => Update());
        tick.Start();
        // A Sony camera turns a lamp off after 15 s without "on".
        var refresh = new DispatcherTimer(TimeSpan.FromSeconds(10), DispatcherPriority.Background, (_, _) => Tally.Refresh());
        refresh.Start();
    }

    private void Bump() => Revision++;

    private void TablesChanged()
    {
        foreach (var c in Cameras) c.RefreshChoices();
        Bump();
    }

    partial void OnDestinationChanged(Destination value)
    {
        Settings.Destination = value;
        Settings.Save();
        ConnectDestination();
        TablesChanged();
    }
    partial void OnAuxChanged(int value) { Settings.AtemAux = value; Settings.Save(); ApplyIfNeeded(); }
    partial void OnVMixTargetChanged(VMixTarget value) { Settings.VMixTarget = value; Settings.Save(); ApplyIfNeeded(); }
    partial void OnRossAuxChanged(int value) { Settings.RossAux = value; Settings.Save(); ApplyIfNeeded(); }
    partial void OnFollowChanged(bool value) { Settings.Follow = value; Settings.Save(); ApplyIfNeeded(); }
    partial void OnTallyLampsChanged(bool value) { Settings.TallyLamps = value; Settings.Save(); UpdateTally(); Bump(); }

    // MARK: - Destination

    public string DestinationHost => Destination switch
    {
        Destination.Atem => Settings.AtemHost,
        Destination.VMix => Settings.VMixHost,
        _ => Settings.RossHost,
    };

    public void SetHost(string host)
    {
        host = host.Trim();
        switch (Destination)
        {
            case Destination.Atem: Settings.AtemHost = host; break;
            case Destination.VMix: Settings.VMixHost = host; break;
            case Destination.Ross: Settings.RossHost = host; break;
        }
        Settings.Save();
        ConnectDestination();
    }

    /// <summary>Only the chosen destination is connected; the others stay quiet.</summary>
    private void ConnectDestination()
    {
        _lastSentKey = null;
        _lastRoutedRaw = null;
        LastRouted = null;
        RouteNote = null;
        switch (Destination)
        {
            case Destination.Atem:
                VMix.Disconnect();
                Ross.Disconnect();
                // "host:port" for a switcher (or the mock) on another port.
                var parts = Settings.AtemHost.Split(':');
                if (parts.Length == 2 && int.TryParse(parts[1], out var port))
                {
                    Atem.Port = port;
                    Atem.Connect(parts[0]);
                }
                else
                {
                    Atem.Port = 9910;
                    Atem.Connect(Settings.AtemHost);
                }
                break;
            case Destination.VMix:
                Atem.Disconnect();
                Ross.Disconnect();
                VMix.Connect(Settings.VMixHost);
                break;
            case Destination.Ross:
                Atem.Disconnect();
                VMix.Disconnect();
                Ross.Connect(Settings.RossHost);
                break;
        }
        Bump();
    }

    public bool DestinationConnected => Destination switch
    {
        Destination.Atem => Atem.Connected,
        Destination.VMix => VMix.Connected,
        _ => Ross.Connected,
    };

    /// <summary>Where the selection goes, for the status line.</summary>
    public string DestinationTarget => Destination switch
    {
        Destination.Atem => $"AUX {Aux}",
        Destination.VMix => $"vMix {VMixTarget.Title()}",
        _ => $"Carbonite AUX {RossAux}",
    };

    /// <summary>Input names the destination reports (the Carbonite reports none).</summary>
    public IReadOnlyDictionary<int, string> InputNames => Destination switch
    {
        Destination.Atem => Atem.InputNames,
        Destination.VMix => VMix.InputNames,
        _ => new Dictionary<int, string>(),
    };

    public string? DestinationError => string.IsNullOrEmpty(DestinationHost) ? null : Destination switch
    {
        Destination.VMix => VMix.LastError,
        Destination.Ross => Ross.LastError,
        _ => null,
    };

    // MARK: - Cameras

    public CameraRow? Row(string? ip) => ip == null ? null : Cameras.FirstOrDefault(c => c.Ip == ip);

    /// <summary>The name from the table, else the name the camera reported in Setup.</summary>
    public string DisplayName(string ip)
    {
        var name = Row(ip)?.Name ?? "";
        if (string.IsNullOrEmpty(name)) name = _finder.Devices.FirstOrDefault(d => d.Ip == ip)?.Name ?? "";
        return string.IsNullOrEmpty(name) ? ip : $"{name} ({ip})";
    }

    public string InputLabel(int input) =>
        InputNames.TryGetValue(input, out var name) && !string.IsNullOrEmpty(name) ? $"{input} · {name}" : $"Input {input}";

    public void AddCamera(string ip)
    {
        ip = ip.Trim();
        if (!IsIPv4(ip) || Row(ip) != null) return;
        var mapping = new Mapping { Ip = ip };
        Settings.Mappings.Add(mapping);
        var row = new CameraRow(this, mapping);
        var index = Cameras.TakeWhile(c => NaturalComparer.Instance.Compare(c.Ip, ip) < 0).Count();
        Cameras.Insert(index, row);
        SaveMappings();
    }

    public void RemoveCamera(CameraRow row)
    {
        Cameras.Remove(row);
        Settings.Mappings.Remove(row.Mapping);
        Tally.Forget(Cameras.Select(c => c.Ip).ToHashSet());
        SaveMappings();
    }

    internal void SaveMappings()
    {
        Settings.Save();
        ApplyIfNeeded();
        Bump();
    }

    // MARK: - Following

    private void Update()
    {
        // Cameras seen on the wire join the table, without an input yet.
        foreach (var ip in Rm.Traffic.Keys)
            if (Row(ip) == null && IsIPv4(ip)) AddCamera(ip);
        foreach (var c in Cameras) c.UpdateTraffic();
        UpdateHold();
        ApplyIfNeeded();
        UpdateTally();
        if (_lastRoutedRaw is { } r)
            LastRouted = $"Last routed: {DisplayName(r.Ip)} → {InputLabel(r.Input)}, {Age(r.At)}";
    }

    private void UpdateHold()
    {
        var now = Rm.SelectedIp;
        if (now == null) { _candidate = null; return; }
        if (now == HeldIp) { _candidate = null; return; }
        if (HeldIp == null) { HeldIp = now; return; }
        if (_candidate?.Ip != now) { _candidate = (now, DateTime.Now); return; }
        if (_candidate is { } c && (DateTime.Now - c.Since).TotalSeconds >= HoldTime)
        {
            HeldIp = now;
            _candidate = null;
        }
    }

    partial void OnHeldIpChanged(string? value)
    {
        foreach (var c in Cameras) c.RefreshSelected();
        Bump();
    }

    /// <summary>
    /// Sends once per change of selection, input, target or connection; a source
    /// switched by hand on the switcher is left alone until one of those changes.
    /// </summary>
    private void ApplyIfNeeded()
    {
        if (!Follow || !Rm.Listening || HeldIp is not { } ip) return;
        if (Row(ip)?.Input is not { } input)
        {
            RouteNote = $"{DisplayName(ip)} has no input in the table.";
            return;
        }
        if (!DestinationConnected) return;
        var key = Destination switch
        {
            Destination.Atem => $"atem|{ip}|{input}|{Aux}|{Atem.Generation}",
            Destination.VMix => $"vmix|{ip}|{input}|{VMixTarget}|{VMix.Generation}",
            _ => $"ross|{ip}|{input}|{RossAux}|{Ross.Generation}",
        };
        if (key == _lastSentKey) return;
        _lastSentKey = key;
        switch (Destination)
        {
            case Destination.Atem:
                if (!Atem.AuxSources.TryGetValue(Aux - 1, out var now) || now != input) Atem.SetAux(Aux - 1, input);
                break;
            case Destination.VMix:
                if (!(VMixTarget == VMixTarget.Preview && VMix.Preview == input)) VMix.Route(input, VMixTarget);
                break;
            case Destination.Ross:
                Ross.Route(input, RossAux);
                break;
        }
        _lastRoutedRaw = (ip, input, DateTime.Now);
        RouteNote = null;
        Bump();
    }

    // MARK: - Tally lamps

    /// <summary>The ATEM and vMix report program and preview; RossTalk can't.</summary>
    public bool TallySupported => Destination != Destination.Ross;

    /// <summary>What the switcher has a camera on, from its input in the table: shown in the app either way.</summary>
    public Lamp TallyState(string? ip)
    {
        if (ip == null || !TallySupported || !DestinationConnected || Row(ip)?.Input is not { } input) return Lamp.Off;
        var (program, preview) = Destination == Destination.Atem
            ? (Atem.Program, Atem.Preview)
            : (VMix.TallyProgram, VMix.TallyPreview);
        if (program.Contains(input)) return Lamp.Program;
        return preview.Contains(input) ? Lamp.Preview : Lamp.Off;
    }

    /// <summary>What the camera's own lamps show: the tally, when camera tally is on.</summary>
    public Lamp CameraLamp(string ip) => TallyLamps ? TallyState(ip) : Lamp.Off;

    private bool _lampsLit;

    /// <summary>Sends what changed; with tally off, puts out what this app lit.</summary>
    private void UpdateTally()
    {
        if (!TallyLamps || !TallySupported)
        {
            if (_lampsLit) { Tally.ReleaseAll(); _lampsLit = false; }
            return;
        }
        _lampsLit = true;
        // Every camera in the table, so one taken off its input goes dark too.
        foreach (var c in Cameras) Tally.Set(CameraLamp(c.Ip), c.Ip);
    }

    // MARK: - Helpers

    public static bool IsIPv4(string text)
    {
        var parts = text.Split('.');
        return parts.Length == 4 && parts.All(p => byte.TryParse(p, out _) && p.Length > 0);
    }

    public static string Age(DateTime date)
    {
        var seconds = (int)(DateTime.Now - date).TotalSeconds;
        return seconds < 2 ? "just now" : seconds < 120 ? $"{seconds} s ago" : $"{seconds / 60} min ago";
    }

    public void StopAll()
    {
        Tally.ReleaseAll();
        Rm.Stop();
        Atem.Disconnect();
        VMix.Disconnect();
        Ross.Disconnect();
    }
}

/// <summary>One row of the camera → input table.</summary>
public sealed partial class CameraRow : ObservableObject
{
    private readonly BridgeModel _model;
    public Mapping Mapping { get; }
    public string Ip => Mapping.Ip;

    [ObservableProperty] private bool _isSelected;
    [ObservableProperty] private double _trafficWidth;
    [ObservableProperty] private bool _hasTraffic;
    /// <summary>The camera's tally as drawn in the table: red program, green preview, dark otherwise.</summary>
    [ObservableProperty] private IBrush? _tallyFill;
    [ObservableProperty] private string _tallyTip = "";
    [ObservableProperty] private IReadOnlyList<Choice> _inputChoices = [];
    [ObservableProperty] private string _inputValue = "0";

    public CameraRow(BridgeModel model, Mapping mapping)
    {
        _model = model;
        Mapping = mapping;
        RefreshChoices();
        RefreshSelected();
    }

    public string Name
    {
        get => Mapping.Name;
        set
        {
            if (Mapping.Name == value) return;
            Mapping.Name = value;
            OnPropertyChanged();
            _model.SaveMappings();
        }
    }

    public int? Input => Mapping.Input;

    partial void OnInputValueChanged(string value)
    {
        if (value == null) return;
        int? input = int.TryParse(value, out var n) && n > 0 ? n : null;
        if (Mapping.Input == input) return;
        Mapping.Input = input;
        _model.SaveMappings();
    }

    /// <summary>The destination's inputs when known, else 1…24; always the current one.</summary>
    public void RefreshChoices()
    {
        var known = _model.InputNames.Keys.OrderBy(k => k).ToList();
        var list = known.Count == 0 ? Enumerable.Range(1, 24).ToList() : known;
        if (Mapping.Input is { } current && !list.Contains(current)) list = list.Append(current).OrderBy(k => k).ToList();
        var choices = new List<Choice> { new("0", "Not routed") };
        choices.AddRange(list.Select(i => new Choice(i.ToString(), _model.InputLabel(i))));
        if (!choices.SequenceEqual(InputChoices)) InputChoices = choices;
        InputValue = (Mapping.Input ?? 0).ToString();
    }

    public void RefreshSelected() => IsSelected = _model.HeldIp == Ip;

    private static IBrush R(string key) => (IBrush?)Application.Current?.FindResource(key) ?? Brushes.Gray;

    public void UpdateTraffic()
    {
        var state = _model.TallyState(Ip);
        TallyFill = state switch
        {
            Lamp.Program => R("Offline"),
            Lamp.Preview => R("Online"),
            _ => R("Tile"),
        };
        TallyTip = state switch
        {
            Lamp.Program => "On program",
            Lamp.Preview => "On preview",
            _ => "Not on program or preview",
        };
        var has = _model.Rm.Traffic.TryGetValue(Ip, out var count);
        HasTraffic = has;
        TrafficWidth = Math.Min(count, 30) * 2;
    }
}

/// <summary>A value and its label, for the styled pickers.</summary>
public sealed record Choice(string Value, string Label)
{
    public override string ToString() => Label;
}

/// <summary>Sorts "10.0.0.9" before "10.0.0.10".</summary>
public sealed class NaturalComparer : IComparer<string>
{
    public static readonly NaturalComparer Instance = new();
    public int Compare(string? a, string? b)
    {
        var pa = (a ?? "").Split('.');
        var pb = (b ?? "").Split('.');
        for (var i = 0; i < Math.Min(pa.Length, pb.Length); i++)
        {
            var c = int.TryParse(pa[i], out var x) && int.TryParse(pb[i], out var y)
                ? x.CompareTo(y) : string.CompareOrdinal(pa[i], pb[i]);
            if (c != 0) return c;
        }
        return pa.Length.CompareTo(pb.Length);
    }
}
