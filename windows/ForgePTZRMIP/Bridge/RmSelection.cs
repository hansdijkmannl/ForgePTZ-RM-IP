using System.Diagnostics;
using System.Net.NetworkInformation;
using Avalonia.Threading;
using CommunityToolkit.Mvvm.ComponentModel;
using SharpPcap;
using SharpPcap.LibPcap;

namespace ForgePTZ.RMIP.Bridge;

/// <summary>How this PC sees the RM-IP500's traffic.</summary>
public enum Tap { Mirror, Bridge }

/// <summary>A wired adapter (or the Npcap loopback adapter when testing).</summary>
public sealed record Adapter(string Device, string Title, bool Active);

/// <summary>One panel seen on the wire and what it has selected.</summary>
public sealed record Panel(string Ip, string? Selected);

/// <summary>
/// Which camera an RM-IP500 has selected, read from its VISCA-over-IP traffic
/// (UDP 52381) with Npcap. The panel sends a dense stream of commands to the
/// camera it has selected and only short polls to the others; the busiest
/// panel → camera destination in a short window is the selection.
/// Port of the macOS app's RMSelection.
/// </summary>
public sealed partial class RmSelection : ObservableObject
{
    private readonly Settings _settings;

    [ObservableProperty] private Tap _tap;
    /// <summary>The adapter tcpdump/Npcap listens on: the mirror port, or the bridge.</summary>
    [ObservableProperty] private string _panelSide;
    [ObservableProperty] private bool _enabled;
    [ObservableProperty] private bool _listening;
    [ObservableProperty] private string? _error;
    [ObservableProperty] private DateTime? _lastPacket;
    /// <summary>Npcap isn't installed (wpcap.dll can't be loaded).</summary>
    [ObservableProperty] private bool _npcapMissing;
    [ObservableProperty] private IReadOnlyList<Adapter> _adapters = [];
    [ObservableProperty] private IReadOnlyList<Panel> _panels = [];
    /// <summary>Cameras seen receiving commands, with their packets in the last window.</summary>
    [ObservableProperty] private IReadOnlyDictionary<string, int> _traffic = new Dictionary<string, int>();
    /// <summary>A Windows network bridge exists (MAC Bridge Miniport).</summary>
    [ObservableProperty] private string? _bridgeAdapter;

    private SelectionDetector? _detector;
    private ILiveDevice? _device;
    private DispatcherTimer? _timer;
    private bool _stopping;
    private CancellationTokenSource? _retry;
    private readonly Dictionary<string, string> _selected = new();

    public const string LoopbackDevice = @"\Device\NPF_Loopback";

    public RmSelection(Settings settings)
    {
        _settings = settings;
        _tap = settings.Tap;
        _panelSide = settings.PanelSide;
        _enabled = settings.Listen;
        RefreshAdapters();
    }

    /// <summary>
    /// Source port of this app's own VISCA (the tally lamps): those packets are
    /// not the panel's and are left out of the selection.
    /// </summary>
    public int OwnSourcePort { get; set; }

    /// <summary>Starts listening when it was on last time; called once OwnSourcePort is set.</summary>
    public void Resume()
    {
        if (Enabled) Start();
    }

    partial void OnTapChanged(Tap value) { _settings.Tap = value; _settings.Save(); }
    partial void OnPanelSideChanged(string value)
    {
        _settings.PanelSide = value;
        _settings.Save();
        if (Enabled) Restart();
    }

    /// <summary>The camera IP a panel has selected; the first panel when there are more.</summary>
    public string? SelectedIp => Panels.FirstOrDefault(p => p.Selected != null)?.Selected;

    public Adapter? AdapterFor(string device) => Adapters.FirstOrDefault(a => a.Device == device);

    // MARK: - Adapters

    /// <summary>Wired adapters with link state, plus the Npcap loopback adapter when testing.</summary>
    public void RefreshAdapters()
    {
        var found = new List<Adapter>();
        string? bridge = null;
        foreach (var nic in NetworkInterface.GetAllNetworkInterfaces())
        {
            var description = nic.Description ?? "";
            if (description.Contains("MAC Bridge", StringComparison.OrdinalIgnoreCase))
                bridge = nic.Name;
            var wired = nic.NetworkInterfaceType is NetworkInterfaceType.Ethernet or NetworkInterfaceType.GigabitEthernet
                or NetworkInterfaceType.FastEthernetT or NetworkInterfaceType.FastEthernetFx;
            // Wi-Fi can't take the panel's cable; virtual adapters (Hyper-V, VPN) are left out too.
            if (!wired && !description.Contains("MAC Bridge", StringComparison.OrdinalIgnoreCase)) continue;
            if (description.Contains("Hyper-V", StringComparison.OrdinalIgnoreCase)
                || description.Contains("Virtual", StringComparison.OrdinalIgnoreCase) && !description.Contains("Parallels", StringComparison.OrdinalIgnoreCase)
                || description.Contains("VPN", StringComparison.OrdinalIgnoreCase)) continue;
            // Windows also lists the filter drivers stacked on an adapter (QoS Packet
            // Scheduler, WFP LightWeight Filter, …) and the kernel debugger: not ports.
            if (IsPseudo(nic.Name) || IsPseudo(description)) continue;
            found.Add(new Adapter($@"\Device\NPF_{nic.Id}", $"{nic.Name} ({description})", nic.OperationalStatus == OperationalStatus.Up));
        }
        if (_settings.ShowLoopback)
            found.Add(new Adapter(LoopbackDevice, "Loopback · testing (Npcap)", true));
        found.Sort((a, b) => string.Compare(a.Title, b.Title, StringComparison.CurrentCultureIgnoreCase));
        if (!found.SequenceEqual(Adapters)) Adapters = found;
        if (BridgeAdapter != bridge) BridgeAdapter = bridge;
    }

    private static bool IsPseudo(string text) =>
        new[] { "Filter", "Packet Scheduler", "Kernel Debug", "Pseudo", "WAN Miniport", "-0000" }
            .Any(word => text.Contains(word, StringComparison.OrdinalIgnoreCase));

    /// <summary>Opens Windows' Network Connections, where a network bridge is made.</summary>
    public static void OpenNetworkConnections()
    {
        try { Process.Start(new ProcessStartInfo("ncpa.cpl") { UseShellExecute = true }); } catch { }
    }

    // MARK: - Listening

    public void SetEnabled(bool on)
    {
        Enabled = on;
        _settings.Listen = on;
        _settings.Save();
        if (on) Start(); else Stop();
    }

    private void Restart()
    {
        Stop();
        Start();
    }

    public void Start()
    {
        if (_device != null) return;
        var name = PanelSide;
        if (string.IsNullOrEmpty(name))
        {
            Error = "Choose the adapter the RM-IP500's traffic arrives on.";
            return;
        }
        CaptureDeviceList devices;
        try
        {
            devices = CaptureDeviceList.New();
            NpcapMissing = false;
        }
        catch (Exception e) when (e is DllNotFoundException or TypeInitializationException or BadImageFormatException
                                       or PcapException)
        {
            NpcapMissing = true;
            Error = "Npcap isn't installed, so this PC can't listen to the network. Install Npcap from npcap.com, then start listening again.";
            return;
        }
        var device = devices.FirstOrDefault(d => string.Equals(d.Name, name, StringComparison.OrdinalIgnoreCase));
        // An adapter that isn't plugged in: wait for it quietly instead of
        // starting a capture every few seconds.
        if (device == null)
        {
            Error = $"{AdapterFor(name)?.Title ?? "The chosen adapter"} isn't connected: listening starts once it is.";
            RetryLater();
            return;
        }
        Error = null;
        _stopping = false;
        var detector = new SelectionDetector();
        _detector = detector;
        var ownPort = OwnSourcePort;
        try
        {
            device.OnPacketArrival += (_, e) =>
            {
                var raw = e.GetPacket();
                if (TryParse(raw.LinkLayerType, raw.Data, out var src, out var dst, out var srcPort)
                    && (ownPort == 0 || srcPort != ownPort))
                    detector.Feed((raw.Timeval.Date - DateTime.UnixEpoch).TotalSeconds, src, dst);
            };
            device.OnCaptureStopped += (_, _) => Ui.Post(() => CaptureEnded(device));
            device.Open(new DeviceConfiguration { Mode = DeviceModes.Promiscuous, ReadTimeout = 100, Snaplen = 128 });
            device.Filter = "udp and dst port 52381";
            device.StartCapture();
        }
        catch (Exception e)
        {
            try { device.Close(); } catch { }
            Error = $"Couldn't start listening: {e.Message}";
            RetryLater();
            return;
        }
        _device = device;
        // Only "listening" once the capture has kept running for a moment.
        DispatcherTimer.RunOnce(() => { if (_device == device) Listening = true; }, TimeSpan.FromMilliseconds(600));
        _timer = new DispatcherTimer(TimeSpan.FromMilliseconds(80), DispatcherPriority.Background, (_, _) => Evaluate());
        _timer.Start();
    }

    public void Stop()
    {
        _stopping = true;
        _retry?.Cancel();
        _retry = null;
        _timer?.Stop();
        _timer = null;
        var device = _device;
        _device = null;
        if (device != null)
        {
            try { device.StopCapture(); } catch { }
            try { device.Close(); } catch { }
        }
        _detector = null;
        Listening = false;
        Panels = [];
        Traffic = new Dictionary<string, int>();
        _selected.Clear();
    }

    private void CaptureEnded(ILiveDevice device)
    {
        if (_stopping || _device != device) return;
        _device = null;
        _timer?.Stop();
        _timer = null;
        Listening = false;
        Error = "Listening stopped. Is the adapter still connected?";
        try { device.Close(); } catch { }
        // An adapter that was unplugged or re-plugged: try again in a moment.
        RetryLater();
    }

    /// <summary>One retry at a time, while listening is on and not running.</summary>
    private void RetryLater()
    {
        if (!Enabled || _retry != null) return;
        var cts = new CancellationTokenSource();
        _retry = cts;
        DispatcherTimer.RunOnce(() =>
        {
            if (cts.IsCancellationRequested) return;
            _retry = null;
            if (Enabled && _device == null)
            {
                RefreshAdapters();
                Start();
            }
        }, TimeSpan.FromSeconds(3));
    }

    private void Evaluate()
    {
        var detector = _detector;
        if (detector == null) return;
        var state = detector.Evaluate((DateTime.UtcNow - DateTime.UnixEpoch).TotalSeconds);
        LastPacket = state.LastPacket.HasValue ? DateTime.UnixEpoch.AddSeconds(state.LastPacket.Value).ToLocalTime() : null;
        if (!state.Traffic.OrderBy(k => k.Key).SequenceEqual(Traffic.OrderBy(k => k.Key)))
            Traffic = state.Traffic;
        var panels = state.Panels.Select(ip => new Panel(ip, state.Selected.GetValueOrDefault(ip))).ToList();
        if (!panels.SequenceEqual(Panels)) Panels = panels;
    }

    /// <summary>
    /// Source and destination IPv4 of a captured frame: Ethernet (with or
    /// without one VLAN tag), the Npcap loopback adapter (DLT_NULL) or raw IP.
    /// </summary>
    public static bool TryParse(PacketDotNet.LinkLayers link, byte[] data, out string src, out string dst, out int srcPort)
    {
        src = dst = "";
        srcPort = 0;
        var offset = link switch
        {
            PacketDotNet.LinkLayers.Ethernet => 14,
            PacketDotNet.LinkLayers.Null or PacketDotNet.LinkLayers.Loop => 4,
            PacketDotNet.LinkLayers.Raw or PacketDotNet.LinkLayers.RawLegacy => 0,
            _ => -1,
        };
        if (offset < 0) return false;
        if (link == PacketDotNet.LinkLayers.Ethernet && data.Length > 16 && data[12] == 0x81 && data[13] == 0x00)
            offset += 4;
        if (data.Length < offset + 20 || data[offset] >> 4 != 4) return false;
        src = $"{data[offset + 12]}.{data[offset + 13]}.{data[offset + 14]}.{data[offset + 15]}";
        dst = $"{data[offset + 16]}.{data[offset + 17]}.{data[offset + 18]}.{data[offset + 19]}";
        var udp = offset + (data[offset] & 0x0F) * 4;
        if (data.Length >= udp + 2) srcPort = (data[udp] << 8) | data[udp + 1];
        return true;
    }
}
