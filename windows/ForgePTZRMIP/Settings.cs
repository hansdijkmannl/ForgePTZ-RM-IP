using System.Text.Json;
using System.Text.Json.Serialization;
using ForgePTZ.RMIP.Bridge;
using ForgePTZ.RMIP.Net;

namespace ForgePTZ.RMIP;

/// <summary>One camera the panel controls and the input it is on.</summary>
public sealed class Mapping
{
    public string Ip { get; set; } = "";
    public string Name { get; set; } = "";
    /// <summary>Input number on the destination (1 = input 1); null = not routed.</summary>
    public int? Input { get; set; }
}

/// <summary>Where the selected camera is routed.</summary>
public enum Destination { Atem, VMix, Ross }

/// <summary>Everything the app remembers, in %APPDATA%\ForgePTZ RM-IP\settings.json.</summary>
public sealed class Settings
{
    public string Tab { get; set; } = "setup";
    public Tap Tap { get; set; } = Tap.Mirror;
    public string PanelSide { get; set; } = "";
    public bool Listen { get; set; }
    /// <summary>Offers the Npcap loopback adapter, for testing with tools/mock_panel.py.</summary>
    public bool ShowLoopback { get; set; }
    public Destination Destination { get; set; } = Destination.Atem;
    public string AtemHost { get; set; } = "";
    public int AtemAux { get; set; } = 1;
    public string VMixHost { get; set; } = "";
    public VMixTarget VMixTarget { get; set; } = VMixTarget.Preview;
    public string RossHost { get; set; } = "";
    public int RossAux { get; set; } = 1;
    public bool Follow { get; set; } = true;
    /// <summary>Light the cameras' tally lamps from the switcher.</summary>
    public bool TallyLamps { get; set; }
    public List<Mapping> Mappings { get; set; } = new();

    private static readonly JsonSerializerOptions Options = new()
    {
        WriteIndented = true,
        Converters = { new JsonStringEnumConverter() },
    };

    public static string Folder => Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "ForgePTZ RM-IP");
    private static string FilePath => Path.Combine(Folder, "settings.json");

    public static Settings Load()
    {
        try
        {
            if (File.Exists(FilePath))
                return JsonSerializer.Deserialize<Settings>(File.ReadAllText(FilePath), Options) ?? new Settings();
        }
        catch { /* a damaged file starts fresh */ }
        return new Settings();
    }

    public void Save()
    {
        try
        {
            Directory.CreateDirectory(Folder);
            File.WriteAllText(FilePath, JsonSerializer.Serialize(this, Options));
        }
        catch { /* not fatal */ }
    }
}
