using CommunityToolkit.Mvvm.ComponentModel;

namespace ForgePTZ.RMIP.Setup;

/// <summary>One button of an RM-IP controller: the camera it controls, or empty.</summary>
public sealed record CameraSlot(string Mac, string Ip, string Name)
{
    public static readonly CameraSlot Empty = new("", "", "");
    public bool IsEmpty => Mac.Length == 0 && Ip.Length == 0;
}

/// <summary>
/// The camera table of an RM-IP500: 112 slots, of which CAM001–CAM100 are
/// Group1-1 … Group10-10 (ten buttons per group).
///
///   read   02 "ENQ:camtable1" FF 03  …  "ENQ:camtable4"
///          → "MAC:&lt;panel&gt;" "INFO:camtableN" "CAM001:&lt;cam-mac&gt;:&lt;ip&gt;:&lt;name&gt;" … (28 slots each;
///            an empty slot is "CAM005:::")
///   write  "MAC:&lt;panel&gt;" "CAMxxx:&lt;cam-mac&gt;:&lt;ip&gt;:&lt;name&gt;" … with only the changed slots
///          → "ACK:&lt;panel-mac&gt;" or "NAK:…"
///
/// Unlike a network setting, a table write leaves the controller in Update Mode.
/// Port of the macOS app's CameraTable.
/// </summary>
public static class CameraTable
{
    public const int Groups = 10, ButtonsPerGroup = 10, SlotsPerMessage = 28, MessageCount = 4;

    public static int Slot(int group, int button) => (group - 1) * ButtonsPerGroup + button;
    public static string Key(int slot) => $"CAM{slot:000}";
    public static string Label(int slot) => $"Group{(slot - 1) / ButtonsPerGroup + 1}-{(slot - 1) % ButtonsPerGroup + 1}";

    /// <summary>"CAM001" field value "&lt;mac&gt;:&lt;ip&gt;:&lt;name&gt;" → slot number and contents.</summary>
    public static (int, CameraSlot)? Parse(string key, string value)
    {
        if (!key.StartsWith("CAM") || !int.TryParse(key[3..], out var number)) return null;
        var parts = value.Split(':', 3);
        return parts.Length != 3 ? (number, CameraSlot.Empty) : (number, new CameraSlot(parts[0], parts[1], parts[2]));
    }

    /// <summary>Reads all slots from the controller. Blocking; call off the UI thread.</summary>
    public static Dictionary<int, CameraSlot> Read(string panelIp, string panelMac)
    {
        using var socket = new NetworkSettingSocket();
        var slots = new Dictionary<int, CameraSlot>();
        for (var part = 1; part <= MessageCount; part++)
        {
            var answered = false;
            // Two tries per part; replies come back as broadcast to our port.
            for (var attempt = 0; attempt < 2 && !answered; attempt++)
            {
                socket.Send(NetworkSetting.Encode(new[] { ("ENQ", $"camtable{part}") }), panelIp);
                var end = DateTime.Now.AddSeconds(1.5);
                while (DateTime.Now < end && !answered)
                {
                    if (socket.Receive() is not { } packet || NetworkSetting.Decode(packet.Data) is not { } fields) continue;
                    if (fields.Count == 0 || fields[0].Key != "MAC" || !fields[0].Value.Equals(panelMac, StringComparison.OrdinalIgnoreCase)) continue;
                    if (!fields.Any(f => f.Key == "INFO" && f.Value == $"camtable{part}")) continue;
                    foreach (var f in fields)
                        if (Parse(f.Key, f.Value) is { } slot) slots[slot.Item1] = slot.Item2;
                    answered = true;
                }
            }
            if (!answered) throw new InvalidOperationException($"The controller didn't answer (part {part} of the camera table).");
        }
        return slots;
    }

    /// <summary>Writes only the changes, at most 28 slots per message, each confirmed with ACK. Blocking.</summary>
    public static void Write(Dictionary<int, CameraSlot> changes, string panelIp, string panelMac)
    {
        using var socket = new NetworkSettingSocket();
        var ordered = changes.Keys.OrderBy(k => k).ToList();
        for (int start = 0, index = 1; start < ordered.Count; start += SlotsPerMessage, index++)
        {
            var fields = new List<(string, string)> { ("MAC", panelMac) };
            foreach (var number in ordered.Skip(start).Take(SlotsPerMessage))
            {
                var slot = changes[number];
                fields.Add((Key(number), $"{slot.Mac}:{slot.Ip}:{slot.Name}"));
            }
            socket.Send(NetworkSetting.Encode(fields), panelIp);
            var end = DateTime.Now.AddSeconds(3);
            var done = false;
            while (DateTime.Now < end && !done)
            {
                if (socket.Receive() is not { } packet || NetworkSetting.Decode(packet.Data) is not { } reply) continue;
                var ack = reply.FirstOrDefault(f => f.Key == "ACK");
                if (ack.Key != null && ack.Value.Equals(panelMac, StringComparison.OrdinalIgnoreCase)) { done = true; break; }
                var nak = reply.FirstOrDefault(f => f.Key == "NAK");
                if (nak.Key != null && nak.Value.Contains(panelMac, StringComparison.OrdinalIgnoreCase))
                {
                    var detail = nak.Value.Replace(panelMac, "", StringComparison.OrdinalIgnoreCase).Trim();
                    throw new InvalidOperationException(detail.Length == 0 ? "The controller refused (NAK)." : $"The controller refused: {detail}");
                }
            }
            if (!done) throw new InvalidOperationException($"The controller didn't answer (part {index} of the camera table).");
        }
    }
}

/// <summary>Camera table of one controller as shown and edited in the UI.</summary>
public sealed partial class CameraTableModel : ObservableObject
{
    public string PanelIp { get; }
    public string PanelMac { get; }

    /// <summary>What the controller last reported.</summary>
    public Dictionary<int, CameraSlot> Stored { get; private set; } = new();
    /// <summary>Edits not sent yet.</summary>
    public Dictionary<int, CameraSlot> Edits { get; } = new();
    [ObservableProperty] private bool _loaded;
    [ObservableProperty] private bool _busy;
    [ObservableProperty] private string? _error;
    [ObservableProperty] private int _revision;

    public CameraTableModel(string panelIp, string panelMac)
    {
        PanelIp = panelIp;
        PanelMac = panelMac;
    }

    public CameraSlot Slot(int number) => Edits.GetValueOrDefault(number) ?? Stored.GetValueOrDefault(number) ?? CameraSlot.Empty;

    public void Set(int number, CameraSlot slot)
    {
        if (slot == (Stored.GetValueOrDefault(number) ?? CameraSlot.Empty)) Edits.Remove(number);
        else Edits[number] = slot;
        Revision++;
    }

    public bool HasEdits => Edits.Count > 0;

    public void Revert()
    {
        Edits.Clear();
        Revision++;
    }

    /// <summary>Number of assigned buttons in a group, for the group picker.</summary>
    public int Assigned(int group) =>
        Enumerable.Range(1, CameraTable.ButtonsPerGroup).Count(b => !Slot(CameraTable.Slot(group, b)).IsEmpty);

    /// <summary>"Group1-2: FR7-02 → FR7-03" lines for the confirmation.</summary>
    public IEnumerable<string> Summary => Edits.Keys.OrderBy(k => k).Select(n =>
    {
        static string Describe(CameraSlot s) => s.IsEmpty ? "—" : $"{s.Name} ({s.Ip})";
        return $"{CameraTable.Label(n)}: {Describe(Stored.GetValueOrDefault(n) ?? CameraSlot.Empty)} → {Describe(Edits[n])}";
    });

    public async Task Refresh()
    {
        if (Busy) return;
        Busy = true;
        Error = null;
        try
        {
            Stored = await Task.Run(() => CameraTable.Read(PanelIp, PanelMac));
            Edits.Clear();
            Loaded = true;
        }
        catch (Exception e)
        {
            Error = e.Message;
        }
        Busy = false;
        Revision++;
    }

    /// <summary>Sends the edits; on success the table is read back to confirm.</summary>
    public async Task<bool> Apply()
    {
        if (Busy || !HasEdits) return false;
        Busy = true;
        Error = null;
        var changes = new Dictionary<int, CameraSlot>(Edits);
        try
        {
            await Task.Run(() => CameraTable.Write(changes, PanelIp, PanelMac));
        }
        catch (Exception e)
        {
            Error = e.Message;
            Busy = false;
            Revision++;
            return false;
        }
        Busy = false;
        await Refresh();
        return true;
    }
}
