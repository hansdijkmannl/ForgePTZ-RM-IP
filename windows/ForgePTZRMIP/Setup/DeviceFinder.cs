using System.Text;
using CommunityToolkit.Mvvm.ComponentModel;

namespace ForgePTZ.RMIP.Setup;

/// <summary>One controller or camera that answered the network inquiry.</summary>
public sealed record Device(
    string Mac, string ReplyFrom, string Model, string SoftVersion, string Ip, string Mask, string Gateway,
    string Name, bool Writable, IReadOnlyList<(string Key, string Value)> Fields)
{
    public bool IsController => Model.StartsWith("RM-", StringComparison.OrdinalIgnoreCase);
    public string Title => string.IsNullOrEmpty(Name) ? Model : Name;

    public static Device? From(List<(string Key, string Value)> raw, string address)
    {
        string V(string key) => raw.FirstOrDefault(f => f.Key == key).Value ?? "";
        if (string.IsNullOrEmpty(V("MAC"))) return null;
        return new Device(V("MAC"), address, V("MODEL"), V("SOFTVERSION"), V("IPADR"), V("MASK"), V("GATEWAY"),
                          V("NAME"), V("WRITE").Equals("on", StringComparison.OrdinalIgnoreCase), raw);
    }
}

/// <summary>New network settings for one device.</summary>
public sealed record NetworkChange(string Name, string Ip, string Mask, string Gateway)
{
    public static NetworkChange From(Device d) => new(d.Name, d.Ip, d.Mask, d.Gateway);

    /// <summary>Name: at most 8 characters from the set Sony's setup tool allows.</summary>
    private const string NameCharacters =
        " ,!#$&'()*+-./0123456789;<=>?@ABCDEFGHIJKLMNOPQRSTUVWXYZ[\\]^_`abcdefghijklmnopqrstuvwxyz{|}";

    public List<string> Problems
    {
        get
        {
            var problems = new List<string>();
            if (Name.Length is 0 or > 8) problems.Add("Name must be 1–8 characters.");
            if (!Name.All(NameCharacters.Contains)) problems.Add("Name contains a character the device doesn't accept.");
            foreach (var (label, value) in new[] { ("IP address", Ip), ("Subnet mask", Mask), ("Gateway", Gateway) })
                if (!IsIPv4(value)) problems.Add($"{label} is not a valid IPv4 address.");
            return problems;
        }
    }

    public static bool IsIPv4(string text)
    {
        var parts = text.Split('.');
        return parts.Length == 4 && parts.All(p => int.TryParse(p, out var n) && n is >= 0 and <= 255 && p.Length > 0);
    }
}

public enum ApplyResult { Accepted, Refused, NoAnswer }

/// <summary>Finds controllers and cameras and changes their network settings. Port of the macOS app's DeviceFinder.</summary>
public sealed partial class DeviceFinder : ObservableObject
{
    [ObservableProperty] private IReadOnlyList<Device> _devices = [];
    [ObservableProperty] private bool _searching;
    [ObservableProperty] private DateTime? _lastSearch;
    [ObservableProperty] private string? _error;

    public IEnumerable<Device> Controllers => Devices.Where(d => d.IsController);
    public IEnumerable<Device> Cameras => Devices.Where(d => !d.IsController);

    /// <summary>Broadcasts the inquiry on every interface and collects answers for 2 s.</summary>
    public async Task Search()
    {
        if (Searching) return;
        Searching = true;
        Error = null;
        try
        {
            var found = await Task.Run(() =>
            {
                using var socket = new NetworkSettingSocket();
                // Broadcast reaches cameras even on another subnet of the same
                // segment; the RM-IP500 only answers an inquiry sent to it
                // directly, so also ask every address of our own subnets.
                foreach (var address in NetworkSetting.BroadcastAddresses()) socket.Send(NetworkSetting.Inquiry, address);
                foreach (var host in NetworkSetting.SubnetHosts()) socket.Send(NetworkSetting.Inquiry, host);
                var result = new Dictionary<string, Device>();
                var end = DateTime.Now.AddSeconds(2);
                while (DateTime.Now < end)
                {
                    if (socket.Receive() is not { } packet) continue;
                    if (NetworkSetting.Decode(packet.Data) is not { } fields) continue;
                    if (Device.From(fields, packet.From) is { } device) result[device.Mac] = device;
                }
                return result.Values.ToList();
            });
            Devices = found.OrderBy(d => d.IsController ? 0 : 1)
                           .ThenBy(d => d.Ip, Bridge.NaturalComparer.Instance).ToList();
        }
        catch (Exception e)
        {
            Error = e.Message;
        }
        LastSearch = DateTime.Now;
        Searching = false;
    }

    /// <summary>
    /// Sends new network settings to one device and waits for ACK or NAK. Straight
    /// to the address it answered from first (the RM-IP500 ignores broadcasts);
    /// only without an answer, broadcast once per interface.
    /// </summary>
    public async Task<(ApplyResult Result, string Detail)> Apply(NetworkChange change, Device device)
    {
        var message = NetworkSetting.Encode(new[]
        {
            ("MAC", device.Mac), ("IPADR", change.Ip), ("MASK", change.Mask), ("GATEWAY", change.Gateway), ("NAME", change.Name),
        });
        var result = await Task.Run<(ApplyResult, string)>(() =>
        {
            NetworkSettingSocket socket;
            try { socket = new NetworkSettingSocket(); } catch { return (ApplyResult.NoAnswer, ""); }
            using (socket)
            {
                (ApplyResult, string)? AwaitAnswer(double seconds)
                {
                    var end = DateTime.Now.AddSeconds(seconds);
                    while (DateTime.Now < end)
                    {
                        if (socket.Receive() is not { } packet || NetworkSetting.Decode(packet.Data) is not { } fields) continue;
                        var ack = fields.FirstOrDefault(f => f.Key == "ACK");
                        if (ack.Key != null && (ack.Value.Length == 0 || ack.Value.Equals(device.Mac, StringComparison.OrdinalIgnoreCase)))
                            return (ApplyResult.Accepted, "");
                        var nak = fields.FirstOrDefault(f => f.Key == "NAK");
                        if (nak.Key != null && (nak.Value.Length == 0 || nak.Value.Contains(device.Mac, StringComparison.OrdinalIgnoreCase)))
                            return (ApplyResult.Refused, nak.Value);
                    }
                    return null;
                }
                socket.Send(message, device.ReplyFrom);
                if (AwaitAnswer(1.5) is { } first) return first;
                foreach (var address in NetworkSetting.BroadcastAddresses(includeLimited: false)) socket.Send(message, address);
                return AwaitAnswer(2) ?? (ApplyResult.NoAnswer, "");
            }
        });
        // Devices may restart after a change; look again once they're back.
        if (result.Item1 == ApplyResult.Accepted)
            _ = Task.Delay(4000).ContinueWith(_ => Ui.Post(() => _ = Search()));
        return result;
    }

    /// <summary>The device list as CSV, for keeping a record of a setup.</summary>
    public string Csv()
    {
        var sb = new StringBuilder("Type,Name,Model,IP address,Subnet mask,Gateway,MAC address,Version,Update mode\n");
        foreach (var d in Devices)
        {
            var row = new[] { d.IsController ? "Controller" : "Camera", d.Name, d.Model, d.Ip, d.Mask, d.Gateway, d.Mac,
                              d.SoftVersion, d.Writable ? "on" : "off" };
            sb.AppendLine(string.Join(",", row.Select(v => v.Contains(',') ? $"\"{v}\"" : v)));
        }
        return sb.ToString();
    }
}
