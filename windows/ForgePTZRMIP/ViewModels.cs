using System.Diagnostics;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Media;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using ForgePTZ.RMIP.Bridge;
using Lamp = ForgePTZ.RMIP.Net.Lamp;
using ForgePTZ.RMIP.Net;
using ForgePTZ.RMIP.Setup;

namespace ForgePTZ.RMIP;

internal static class Brushes2
{
    public static IBrush R(string key) => (IBrush?)Application.Current?.FindResource(key) ?? Brushes.Gray;
}

/// <summary>The window: the two pages and the header.</summary>
public sealed partial class MainViewModel : ObservableObject
{
    public Settings Settings { get; }
    public DeviceFinder Finder { get; } = new();
    public BridgeModel Bridge { get; }
    public SetupViewModel Setup { get; }
    public BridgeViewModel BridgeView { get; }

    public static IReadOnlyList<Choice> Tabs { get; } = [new("setup", "Setup"), new("bridge", "Bridge")];

    [ObservableProperty] private string _tab;

    public MainViewModel()
    {
        Settings = Settings.Load();
        Bridge = new BridgeModel(Settings, Finder);
        Setup = new SetupViewModel(Finder);
        BridgeView = new BridgeViewModel(Bridge);
        _tab = Settings.Tab == "bridge" ? "bridge" : "setup";
        Bridge.PropertyChanged += (_, e) =>
        {
            if (e.PropertyName is nameof(BridgeModel.Revision)) { OnPropertyChanged(nameof(RmTag)); OnPropertyChanged(nameof(RmTally)); }
        };
    }

    partial void OnTabChanged(string value)
    {
        Settings.Tab = value;
        Settings.Save();
        OnPropertyChanged(nameof(IsSetup));
        OnPropertyChanged(nameof(IsBridge));
    }

    public bool IsSetup => Tab != "bridge";
    public bool IsBridge => Tab == "bridge";

    /// <summary>"FR7-02 (192.0.2.12)" while listening and a camera is selected.</summary>
    public string? RmTag => Bridge.Rm.Listening && Bridge.HeldIp is { } ip ? Bridge.DisplayName(ip) : null;
    public TallyTag? RmTally => Bridge.Rm.Listening ? TallyTag.For(Bridge.TallyState(Bridge.HeldIp)) : null;

    public const string BuyMeACoffee = "https://buymeacoffee.com/hansdijkmannl";
    public const string Readme = "https://github.com/hansdijkmannl/ForgePTZ-RM-IP#readme";

    [RelayCommand] private static void OpenSupport() => Open(BuyMeACoffee);
    [RelayCommand] private static void OpenHelp() => Open(Readme);

    public static void Open(string url)
    {
        try { Process.Start(new ProcessStartInfo(url) { UseShellExecute = true }); } catch { }
    }
}

/// <summary>Everything the Bridge page shows, worked out from the BridgeModel.</summary>
public sealed partial class BridgeViewModel : ObservableObject
{
    public BridgeModel M { get; }
    public RmSelection Rm => M.Rm;

    [ObservableProperty] private string _hostField;
    [ObservableProperty] private string _newIp = "";
    [ObservableProperty] private bool _showSteps;

    public static IReadOnlyList<Choice> TapChoices { get; } =
        [new("Bridge", "PC as bridge · 2 adapters"), new("Mirror", "Switch port mirror")];
    public static IReadOnlyList<Choice> DestinationChoices { get; } =
        [new("Atem", "ATEM"), new("VMix", "vMix"), new("Ross", "Ross Carbonite")];
    public static IReadOnlyList<Choice> VMixTargets { get; } =
        Enum.GetValues<VMixTarget>().Select(t => new Choice(t.ToString(), t.Title())).ToList();
    public static IReadOnlyList<Choice> RossAuxChoices { get; } =
        Enumerable.Range(1, 16).Select(i => new Choice(i.ToString(), $"AUX {i}")).ToList();

    public BridgeViewModel(BridgeModel model)
    {
        M = model;
        _hostField = model.DestinationHost;
        // Everything here is worked out from the model: refresh all of it on any change.
        M.PropertyChanged += (_, _) => OnPropertyChanged(string.Empty);
        // Link lights follow cables being plugged in.
        var timer = new Avalonia.Threading.DispatcherTimer(TimeSpan.FromSeconds(2), Avalonia.Threading.DispatcherPriority.Background,
            (_, _) => Rm.RefreshAdapters());
        timer.Start();
    }

    // MARK: - Status

    private enum ListenState { Off, Waiting, Listening, Failed }

    private ListenState State
    {
        get
        {
            if (Rm.Listening) return ListenState.Listening;
            if (!Rm.Enabled) return Rm.Error == null ? ListenState.Off : ListenState.Failed;
            if (Rm.Error is { } e && e.Contains("isn't connected")) return ListenState.Waiting;
            return Rm.Error == null ? ListenState.Waiting : ListenState.Failed;
        }
    }

    public string SelectedTitle => M.HeldIp is { } ip ? M.DisplayName(ip) : "—";
    public TallyTag? SelectedTally => TallyTag.For(M.TallyState(M.HeldIp));
    public IBrush SelectedBrush => M.HeldIp == null ? Brushes2.R("Dim") : Brushes2.R("Value");
    public string SelectedDetail
    {
        get
        {
            if (M.HeldIp is not { } ip)
                return Rm.Listening ? "MOVE THE JOYSTICK OR PRESS A CAMERA BUTTON ON THE PANEL" : "NOT LISTENING";
            return M.Row(ip)?.Input is { } input
                ? $"→ {M.InputLabel(input)}  ·  {M.DestinationTarget}".ToUpperInvariant()
                : "NO INPUT SET FOR THIS CAMERA";
        }
    }
    public IBrush SelectedDetailBrush =>
        M.HeldIp != null && (M.Row(M.HeldIp)?.Input == null || M.Follow && M.DestinationConnected)
            ? Brushes2.R("Accent") : Brushes2.R("Label");

    public string ListenTitle => State switch
    {
        ListenState.Off => "Not listening",
        ListenState.Waiting => Rm.Error == null ? "Starting…" : "Adapter not connected",
        ListenState.Listening => $"Listening · {Rm.AdapterFor(Rm.PanelSide)?.Title.Split(' ')[0] ?? "adapter"}",
        _ => "Listening failed",
    };
    public IBrush ListenBrush => State switch
    {
        ListenState.Off => Brushes2.R("Dim"),
        ListenState.Waiting => Brushes2.R("Accent"),
        ListenState.Listening => Brushes2.R("Online"),
        _ => Brushes2.R("Offline"),
    };

    public string DestinationTitle
    {
        get
        {
            var name = DestinationChoices.First(c => c.Value == M.Destination.ToString()).Label;
            if (string.IsNullOrEmpty(M.DestinationHost)) return $"No {name}";
            return M.Destination switch
            {
                Destination.Atem => M.Atem.Full ? "ATEM full" : M.Atem.Connected ? M.Atem.ProductName ?? "ATEM connected" : "ATEM connecting…",
                Destination.VMix => M.VMix.Connected ? $"vMix {M.VMix.Version}".Trim() : "vMix connecting…",
                _ => M.Ross.Connected ? "Carbonite connected" : "Carbonite connecting…",
            };
        }
    }
    public IBrush DestinationBrush =>
        string.IsNullOrEmpty(M.DestinationHost) ? Brushes2.R("Dim")
        : M.Destination == Destination.Atem && M.Atem.Full ? Brushes2.R("Offline")
        : M.DestinationConnected ? Brushes2.R("Online") : Brushes2.R("Accent");

    public string? RmError => Rm.Error;
    public bool HasRmError => Rm.Error != null;
    public IBrush RmErrorBrush => State == ListenState.Waiting ? Brushes2.R("Label") : Brushes2.R("Offline");
    public bool NpcapMissing => Rm.NpcapMissing;

    // MARK: - Connection

    public string TapValue
    {
        get => Rm.Tap.ToString();
        set { if (Enum.TryParse<Tap>(value, out var t)) Rm.Tap = t; }
    }
    public bool IsBridgeTap => Rm.Tap == Tap.Bridge;
    public string TapText => Rm.Tap == Tap.Bridge
        ? "The RM-IP500 is plugged into this PC, and Windows passes its traffic on to the switch through a network bridge, reading along on the way."
        : "A managed switch copies the RM-IP500's port to the port this PC is on. Nothing else changes in the wiring.";
    public IReadOnlyList<string> Steps => Rm.Tap == Tap.Bridge
        ?
        [
            "Plug two spare USB-Ethernet adapters into this PC. The PC's own network connection stays as it is.",
            "Cable the RM-IP500 to adapter A, and adapter B to the switch with the cameras.",
            "Open Network Connections, select both adapters, right-click and choose Bridge Connections. Windows asks for an administrator.",
            "Choose \"Network Bridge\" below and press Listen. The camera selected on the RM-IP500 shows at the top.",
        ]
        :
        [
            "On the switch, mirror the RM-IP500's port (in and out) to the port this PC is on.",
            "Choose that PC port below and press Listen.",
            "The camera selected on the RM-IP500 shows at the top.",
        ];
    public string StepsToggle => ShowSteps ? "▾  HOW TO CONNECT" : "▸  HOW TO CONNECT";
    partial void OnShowStepsChanged(bool value) => OnPropertyChanged(nameof(StepsToggle));
    [RelayCommand] private void ToggleSteps() => ShowSteps = !ShowSteps;

    public string AdapterTitle => Rm.Tap == Tap.Bridge ? "BRIDGE ADAPTER" : "RECEIVES MIRROR";
    public string AdapterSectionTitle => Rm.Tap == Tap.Bridge ? "BRIDGE" : "MIRROR PORT";
    /// <summary>The same list instance while its contents don't change, so an open drop-down stays open.</summary>
    private static IReadOnlyList<Choice> Keep(ref IReadOnlyList<Choice>? cache, List<Choice> fresh)
    {
        if (cache != null && cache.SequenceEqual(fresh)) return cache;
        cache = fresh;
        return fresh;
    }
    private IReadOnlyList<Choice>? _adapterChoices, _auxChoices;

    public IReadOnlyList<Choice> AdapterChoices
    {
        get
        {
            var list = new List<Choice> { new("", "—") };
            list.AddRange(Rm.Adapters.Select(a => new Choice(a.Device, a.Title)));
            if (!string.IsNullOrEmpty(Rm.PanelSide) && Rm.AdapterFor(Rm.PanelSide) == null)
                list.Add(new Choice(Rm.PanelSide, "Not connected adapter"));
            return Keep(ref _adapterChoices, list);
        }
    }
    public string AdapterValue
    {
        get => Rm.PanelSide;
        set { if (value != null && value != Rm.PanelSide) Rm.PanelSide = value; }
    }
    public IBrush AdapterLinkBrush => Rm.AdapterFor(Rm.PanelSide)?.Active == true ? Brushes2.R("Online") : Brushes2.R("Dim");
    public string BridgeStatus => Rm.BridgeAdapter is { } b ? $"On: {b}" : "Off: no network bridge on this PC";
    public IBrush BridgeBrush => Rm.BridgeAdapter != null ? Brushes2.R("Online") : Brushes2.R("Dim");
    public string? DiagramPort => Rm.AdapterFor(Rm.PanelSide)?.Title.Split(' ')[0];
    public bool DiagramLink => Rm.AdapterFor(Rm.PanelSide)?.Active == true;
    public bool DiagramBridgeOn => Rm.BridgeAdapter != null;

    [RelayCommand] private void RefreshAdapters() => Rm.RefreshAdapters();
    [RelayCommand] private static void OpenNetworkConnections() => RmSelection.OpenNetworkConnections();
    [RelayCommand] private static void OpenNpcap() => MainViewModel.Open("https://npcap.com/#download");

    public string ListenButton => Rm.Enabled ? "LISTENING — STOP" : "LISTEN";
    public bool ListenPrimary => !Rm.Enabled;
    public bool CanListen => !string.IsNullOrEmpty(Rm.PanelSide);
    [RelayCommand] private void ToggleListen() => Rm.SetEnabled(!Rm.Enabled);
    public string LastPacketText => !Rm.Listening ? "" :
        Rm.LastPacket is { } t ? $"LAST PACKET {BridgeModel.Age(t).ToUpperInvariant()}" : "NO RM-IP500 TRAFFIC YET";

    // MARK: - Destination

    public string DestinationValue
    {
        get => M.Destination.ToString();
        set
        {
            if (!Enum.TryParse<Destination>(value, out var d) || d == M.Destination) return;
            M.Destination = d;
            HostField = M.DestinationHost;
        }
    }
    public bool IsAtem => M.Destination == Destination.Atem;
    public bool IsVMix => M.Destination == Destination.VMix;
    public bool IsRoss => M.Destination == Destination.Ross;
    public bool IsBeta => M.Destination != Destination.Atem;
    public string BetaText => M.Destination == Destination.VMix
        ? "Beta: vMix's Web API (port 8088) puts the camera's input on Preview or on Output 2, 3 or 4. Not yet tested on a real vMix."
        : "Beta: RossTalk (port 7788) puts the camera's input on an aux bus with XPT AUX:n:IN:m. The Carbonite doesn't report back, so input names and the current aux source can't be shown. Not yet tested on a real Carbonite.";
    public string AddressPrompt => M.Destination switch
    {
        Destination.Atem => "IP address",
        Destination.VMix => "IP address (port 8088)",
        _ => "IP address (port 7788)",
    };
    public bool HasHost => !string.IsNullOrEmpty(M.DestinationHost);
    public string ConnectTitle => HasHost && M.DestinationHost == HostField.Trim() ? "RECONNECT" : "CONNECT";
    partial void OnHostFieldChanged(string value) => OnPropertyChanged(nameof(ConnectTitle));
    [RelayCommand] private void Connect() => M.SetHost(HostField);
    [RelayCommand] private void DisconnectDestination() { HostField = ""; M.SetHost(""); }

    public IReadOnlyList<Choice> AuxChoices
    {
        get
        {
            var reported = M.Atem.AuxSources.Keys.Select(k => k + 1).ToList();
            var list = (reported.Count == 0 ? Enumerable.Range(1, 6).ToList() : reported).Append(M.Aux).Distinct().OrderBy(k => k);
            return Keep(ref _auxChoices, list.Select(a =>
            {
                if (!M.Atem.AuxSources.TryGetValue(a - 1, out var source)) return new Choice(a.ToString(), $"AUX {a}");
                var name = M.Atem.InputNames.TryGetValue(source, out var n) ? $" · {n}" : "";
                return new Choice(a.ToString(), $"AUX {a}  (now {source}{name})");
            }).ToList());
        }
    }
    public string AuxValue
    {
        get => M.Aux.ToString();
        set { if (int.TryParse(value, out var a) && a != M.Aux) M.Aux = a; }
    }
    public string VMixTargetValue
    {
        get => M.VMixTarget.ToString();
        set { if (Enum.TryParse<VMixTarget>(value, out var t)) M.VMixTarget = t; }
    }
    public string RossAuxValue
    {
        get => M.RossAux.ToString();
        set { if (int.TryParse(value, out var a) && a != M.RossAux) M.RossAux = a; }
    }
    public static IReadOnlyList<Choice> OnOff { get; } = [new("off", "OFF"), new("on", "ON")];
    public string FollowValue
    {
        get => M.Follow ? "on" : "off";
        set => M.Follow = value == "on";
    }

    public string TallyValue
    {
        get => M.TallyLamps ? "on" : "off";
        set => M.TallyLamps = value == "on";
    }
    public bool TallySupported => M.TallySupported;
    public string TallyText => M.TallySupported
        ? "Beta: lights each camera's own tally lamp over VISCA: red on program, green on preview, from its input in the table below. Set Tally Control to External in the camera's menu (FR7: Technical › Tally › Tally Control)."
        : "The Carbonite doesn't report program and preview over RossTalk, so the camera tally lamps can't follow it.";
    public IBrush TallyTextBrush => M.TallyLamps && M.TallySupported ? Brushes2.R("Accent") : Brushes2.R("Label");

    /// <summary>Error first, else a note, else the last route.</summary>
    public string? RouteLine => M.DestinationError ?? (M.Follow ? M.RouteNote : null) ?? M.LastRouted;
    public IBrush RouteBrush => M.DestinationError != null ? Brushes2.R("Offline")
        : M.Follow && M.RouteNote != null ? Brushes2.R("Accent") : Brushes2.R("Label");
    public string? RossReply => M.Destination == Destination.Ross && M.Ross.LastReply is { } r ? $"Carbonite said: {r}" : null;

    // MARK: - Cameras

    public bool HasCameras => M.Cameras.Count > 0;
    public bool CanAdd => BridgeModel.IsIPv4(NewIp.Trim());
    partial void OnNewIpChanged(string value) => OnPropertyChanged(nameof(CanAdd));
    [RelayCommand] private void AddCamera() { M.AddCamera(NewIp); NewIp = ""; }
    [RelayCommand] private void RemoveCamera(CameraRow row) => M.RemoveCamera(row);
    public string HoldText =>
        $"The bar shows commands to each camera in the last 1.5 s; the busiest one is the selected camera. A new selection counts after {BridgeModel.HoldTime:0.0} s.";
}

/// <summary>The Setup page: device list on the left, the selected device on the right.</summary>
public sealed partial class SetupViewModel : ObservableObject
{
    public DeviceFinder Finder { get; }

    [ObservableProperty] private Device? _selected;
    [ObservableProperty] private DeviceEditorViewModel? _editor;

    public SetupViewModel(DeviceFinder finder)
    {
        Finder = finder;
        Finder.PropertyChanged += (_, e) =>
        {
            if (e.PropertyName != nameof(DeviceFinder.Devices)) { OnPropertyChanged(string.Empty); return; }
            // Keep the selection on the same device (by MAC) after a new search.
            if (Selected != null) Selected = Finder.Devices.FirstOrDefault(d => d.Mac == Selected.Mac);
            OnPropertyChanged(string.Empty);
        };
    }

    partial void OnSelectedChanged(Device? value)
    {
        if (value == null) { Editor = null; return; }
        if (Editor?.Device.Mac == value.Mac) Editor.Update(value);
        else Editor = new DeviceEditorViewModel(this, value);
    }

    public IReadOnlyList<DeviceRowViewModel> ControllerRows =>
        Finder.Controllers.Select(d => new DeviceRowViewModel(d, d.Mac == Selected?.Mac, this)).ToList();
    public IReadOnlyList<DeviceRowViewModel> CameraRows =>
        Finder.Cameras.Select(d => new DeviceRowViewModel(d, d.Mac == Selected?.Mac, this)).ToList();
    public bool HasControllers => Finder.Controllers.Any();
    public bool HasCameras => Finder.Cameras.Any();
    public void Select(Device device)
    {
        Selected = device;
        OnPropertyChanged(nameof(ControllerRows));
        OnPropertyChanged(nameof(CameraRows));
    }
    public string ControllersTitle => $"CONTROLLERS · {Finder.Controllers.Count()}";
    public string CamerasTitle => $"CAMERAS · {Finder.Cameras.Count()}";
    public bool AnyLocked => Finder.Controllers.Any(c => !c.Writable);
    public bool IsEmpty => Finder.Devices.Count == 0;
    public bool ShowEmptyNote => IsEmpty && !Finder.Searching;
    public string SearchTitle => Finder.Searching ? "SEARCHING…" : "SEARCH";
    public bool CanSearch => !Finder.Searching;
    public bool CanExport => Finder.Devices.Count > 0;
    public string? LastSearchText => Finder.LastSearch is { } t ? $"LAST SEARCH {t:HH:mm:ss}" : null;
    public string? Error => Finder.Error;

    [RelayCommand] private Task Search() => Finder.Search();

    /// <summary>
    /// For some seconds after start Windows may still be asking about the
    /// firewall; keep trying while nothing was found.
    /// </summary>
    public async Task SearchAtStart()
    {
        await Finder.Search();
        foreach (var delay in new[] { 3, 4, 5, 8 })
        {
            await Task.Delay(TimeSpan.FromSeconds(delay));
            if (Finder.Devices.Count > 0) break;
            await Finder.Search();
        }
    }
}

/// <summary>Network settings of one device, with a confirmation before anything is sent.</summary>
public sealed partial class DeviceEditorViewModel : ObservableObject
{
    private readonly SetupViewModel _setup;
    public Device Device { get; private set; }

    [ObservableProperty] private string _name;
    [ObservableProperty] private string _ip;
    [ObservableProperty] private string _mask;
    [ObservableProperty] private string _gateway;
    [ObservableProperty] private bool _sending;

    public DeviceEditorViewModel(SetupViewModel setup, Device device)
    {
        _setup = setup;
        Device = device;
        _name = device.Name;
        _ip = device.Ip;
        _mask = device.Mask;
        _gateway = device.Gateway;
    }

    /// <summary>A new search returned this device again: take the new values unless edited.</summary>
    public void Update(Device device)
    {
        var wasEdited = Edited;
        Device = device;
        if (!wasEdited) Revert();
        OnPropertyChanged(string.Empty);
    }

    public DeviceFinder Finder => _setup.Finder;
    public NetworkChange Change => new(Name, Ip, Mask, Gateway);
    public bool Edited => Change != NetworkChange.From(Device);
    public IReadOnlyList<string> Problems => Edited ? Change.Problems : [];
    public bool CanUpload => Device.Writable && Edited && Change.Problems.Count == 0 && !Sending;
    public bool CanRevert => Edited && !Sending;
    public bool Locked => !Device.Writable;
    public bool LockedController => !Device.Writable && Device.IsController;
    public bool LockedCamera => !Device.Writable && !Device.IsController;
    public string Title => Device.Title.ToUpperInvariant();
    public string Kind => Device.IsController ? "CONTROLLER" : "CAMERA";
    public string WritableLabel => Device.IsController ? "UPDATE MODE" : "ACCEPTS SETTINGS";
    public string WritableText => Device.Writable ? (Device.IsController ? "ON" : "YES") : (Device.IsController ? "OFF" : "NO");
    public IBrush WritableBrush => Device.Writable ? Brushes2.R("Online") : Brushes2.R("Accent");
    public string SoftVersion => string.IsNullOrEmpty(Device.SoftVersion) ? "—" : Device.SoftVersion;
    public IReadOnlyList<ReportedField> Fields => Device.Fields.Select(f => new ReportedField(f.Key, f.Value)).ToList();

    partial void OnNameChanged(string value) => OnPropertyChanged(string.Empty);
    partial void OnIpChanged(string value) => OnPropertyChanged(string.Empty);
    partial void OnMaskChanged(string value) => OnPropertyChanged(string.Empty);
    partial void OnGatewayChanged(string value) => OnPropertyChanged(string.Empty);
    partial void OnSendingChanged(bool value) => OnPropertyChanged(string.Empty);

    [RelayCommand] private void Revert()
    {
        Name = Device.Name;
        Ip = Device.Ip;
        Mask = Device.Mask;
        Gateway = Device.Gateway;
    }

    [RelayCommand] private Task CheckAgain() => _setup.Finder.Search();

    /// <summary>"Name: CAM1 → CAM5" lines for the confirmation.</summary>
    public string Summary
    {
        get
        {
            var before = NetworkChange.From(Device);
            var lines = new[] { ("Name", before.Name, Name), ("IP address", before.Ip, Ip),
                                ("Subnet mask", before.Mask, Mask), ("Gateway", before.Gateway, Gateway) }
                .Where(l => l.Item2 != l.Item3).Select(l => $"{l.Item1}: {l.Item2} → {l.Item3}");
            return string.Join("\n", lines);
        }
    }

    public async Task<(string Title, string Message)> Upload()
    {
        Sending = true;
        var (result, detail) = await _setup.Finder.Apply(Change, Device);
        Sending = false;
        return result switch
        {
            // Seen on a real RM-IP500 (v2.10): it leaves Update Mode after every
            // accepted change and refuses the next one until it's turned on again.
            ApplyResult.Accepted => ("Settings accepted", Device.IsController
                ? "The list refreshes in a few seconds. The RM-IP500 leaves Update Mode after each change: turn it on again on the panel (Maintenance › Update Mode) before the next upload."
                : "The list refreshes in a few seconds."),
            ApplyResult.Refused => ("Device refused the settings",
                (detail.Length == 0 ? "The device answered NAK." : $"The device answered NAK ({detail}).")
                + (Device.IsController ? " Is the RM-IP500 still in Update Mode? (Maintenance › Update Mode)" : "")),
            _ => ("No answer", "The device didn't confirm within 3 seconds. Search again to see whether the change took effect."),
        };
    }
}

/// <summary>One device in the Setup list, drawn as a tile; the selected one is amber.</summary>
public sealed partial class DeviceRowViewModel(Device device, bool selected, SetupViewModel setup)
{
    public Device Device { get; } = device;
    public bool IsSelected { get; } = selected;
    public string Title => Device.Title;
    public string Detail => $"{Device.Ip} · {Device.Model}".ToUpperInvariant();
    public string Icon => Device.IsController ? "▭" : "◉";
    public IBrush Background => IsSelected ? Brushes2.R("Accent") : Brushes2.R("Tile");
    public IBrush BorderBrush => IsSelected ? Brushes.Transparent : Brushes2.R("Border");
    public IBrush Foreground => IsSelected ? Brushes.Black : Brushes2.R("Value");
    public IBrush DetailBrush => IsSelected ? new SolidColorBrush(Color.FromArgb(180, 0, 0, 0)) : Brushes2.R("Label");
    /// <summary>Controllers: UPDATE (green) or LOCKED (amber outline). Cameras: a green dot when they accept settings.</summary>
    public bool ShowTag => Device.IsController;
    public string Tag => Device.Writable ? "UPDATE" : "LOCKED";
    public IBrush TagBackground => Device.Writable ? Brushes2.R("Online") : Brushes.Transparent;
    public IBrush TagForeground => Device.Writable ? Brushes.Black : Brushes2.R("Accent");
    public IBrush TagBorder => Device.Writable ? Brushes.Transparent : Brushes2.R("Accent");
    public string TagTip => Device.Writable ? "Update Mode on: accepts settings" : "Update Mode off: settings can't be uploaded";
    public bool ShowDot => !Device.IsController && Device.Writable;

    [RelayCommand] private void Select() => setup.Select(Device);
}

/// <summary>One "KEY:value" field a device reported.</summary>
public sealed record ReportedField(string Key, string Value);

/// <summary>"PGM" in red or "PVW" in green for a camera on program or preview.</summary>
public sealed record TallyTag(string Text, IBrush Background, IBrush Foreground)
{
    public static TallyTag? For(Lamp state) => state switch
    {
        Lamp.Program => new("PGM", Brushes2.R("Offline"), Brushes.White),
        Lamp.Preview => new("PVW", Brushes2.R("Online"), Brushes.Black),
        _ => null,
    };
}
