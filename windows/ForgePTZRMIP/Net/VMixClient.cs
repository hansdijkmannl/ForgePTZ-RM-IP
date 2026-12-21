using System.Net.Sockets;
using System.Text;
using System.Xml.Linq;
using CommunityToolkit.Mvvm.ComponentModel;

namespace ForgePTZ.RMIP.Net;

/// <summary>Where the selected camera goes in vMix.</summary>
public enum VMixTarget { Preview, Output2, Output3, Output4 }

public static class VMixTargetExtensions
{
    public static string Title(this VMixTarget t) => t switch
    {
        VMixTarget.Preview => "Preview",
        VMixTarget.Output2 => "Output 2",
        VMixTarget.Output3 => "Output 3",
        _ => "Output 4",
    };
}

/// <summary>
/// Minimal vMix client over its HTTP Web API (port 8088): reads the input list
/// and what is on preview and program, and puts an input on Preview or on
/// Output 2, 3 or 4. Tally comes from the TCP API (port 8099, SUBSCRIBE TALLY).
/// Nothing else is ever sent. Port of the macOS VMixClient.
/// </summary>
public sealed partial class VMixClient : ObservableObject
{
    [ObservableProperty] private bool _connected;
    [ObservableProperty] private string? _version;
    [ObservableProperty] private int? _preview;
    [ObservableProperty] private int? _active;
    [ObservableProperty] private string? _lastError;
    /// <summary>Inputs on program and preview, from the TCP API's tally (port 8099).</summary>
    public HashSet<int> TallyProgram { get; private set; } = new();
    public HashSet<int> TallyPreview { get; private set; } = new();
    /// <summary>Input number → title, as vMix reports them.</summary>
    public Dictionary<int, string> InputNames { get; private set; } = new();
    public int Generation { get; private set; }
    public event Action? TablesChanged;

    public string Host { get; private set; } = "";
    private CancellationTokenSource? _cts;
    private static readonly HttpClient Http = new() { Timeout = TimeSpan.FromSeconds(2) };

    /// <summary>"192.0.2.20" or "192.0.2.20:8088"; empty disconnects.</summary>
    public void Connect(string host)
    {
        Disconnect();
        Host = host;
        if (string.IsNullOrEmpty(host)) return;
        _cts = new CancellationTokenSource();
        var token = _cts.Token;
        _ = Task.Run(async () =>
        {
            while (!token.IsCancellationRequested)
            {
                await Poll(token);
                try { await Task.Delay(1500, token); } catch { return; }
            }
        }, token);
        _ = Task.Run(() => RunTally(token), token);
    }

    /// <summary>
    /// The TCP API on port 8099 of the same host: SUBSCRIBE TALLY, then
    /// "TALLY OK 0121…" (one digit per input from input 1; 0 off, 1 program, 2 preview).
    /// </summary>
    private async Task RunTally(CancellationToken token)
    {
        var name = Host.Split(':')[0];
        while (!token.IsCancellationRequested)
        {
            try
            {
                using var tcp = new TcpClient { NoDelay = true };
                using (var timeout = CancellationTokenSource.CreateLinkedTokenSource(token))
                {
                    timeout.CancelAfter(3000);
                    await tcp.ConnectAsync(name, 8099, timeout.Token);
                }
                var stream = tcp.GetStream();
                await stream.WriteAsync(Encoding.UTF8.GetBytes("SUBSCRIBE TALLY\r\n"), token);
                using var reader = new StreamReader(stream, Encoding.UTF8);
                while (!token.IsCancellationRequested)
                {
                    var line = await reader.ReadLineAsync(token);
                    if (line == null) break;
                    var parts = line.Trim().Split(' ');
                    if (parts.Length < 3 || parts[0] != "TALLY" || parts[1] != "OK") continue;
                    var pgm = new HashSet<int>();
                    var pvw = new HashSet<int>();
                    for (var i = 0; i < parts[2].Length; i++)
                    {
                        if (parts[2][i] == '1') pgm.Add(i + 1);
                        if (parts[2][i] == '2') pvw.Add(i + 1);
                    }
                    Ui.Post(() =>
                    {
                        if (token.IsCancellationRequested) return;
                        TallyProgram = pgm;
                        TallyPreview = pvw;
                        TablesChanged?.Invoke();
                    });
                }
            }
            catch (OperationCanceledException) when (token.IsCancellationRequested) { return; }
            catch { /* not reachable now: try again below */ }
            Ui.Post(() =>
            {
                if (token.IsCancellationRequested) return;
                TallyProgram = new();
                TallyPreview = new();
                TablesChanged?.Invoke();
            });
            try { await Task.Delay(3000, token); } catch { return; }
        }
    }

    public void Disconnect()
    {
        _cts?.Cancel();
        _cts = null;
        Host = "";
        Connected = false;
        Version = null;
        Preview = null;
        Active = null;
        LastError = null;
        InputNames = new();
        TallyProgram = new();
        TallyPreview = new();
        TablesChanged?.Invoke();
    }

    private Uri? BaseUri
    {
        get
        {
            var withPort = Host.Contains(':') ? Host : $"{Host}:8088";
            return Uri.TryCreate($"http://{withPort}/api/", UriKind.Absolute, out var u) ? u : null;
        }
    }

    private async Task Poll(CancellationToken token)
    {
        var uri = BaseUri;
        if (uri == null) { Ui.Post(() => LastError = "Not a valid address."); return; }
        try
        {
            using var response = await Http.GetAsync(uri, token);
            response.EnsureSuccessStatusCode();
            var xml = XDocument.Parse(await response.Content.ReadAsStringAsync(token));
            var root = xml.Root ?? throw new FormatException();
            if (root.Name.LocalName != "vmix") throw new FormatException();
            var inputs = new Dictionary<int, string>();
            foreach (var input in root.Element("inputs")?.Elements("input") ?? [])
            {
                if (int.TryParse((string?)input.Attribute("number"), out var number))
                    inputs[number] = (string?)input.Attribute("title") ?? (string?)input.Attribute("shortTitle") ?? "";
            }
            var version = (string?)root.Element("version");
            int? preview = int.TryParse((string?)root.Element("preview"), out var p) ? p : null;
            int? active = int.TryParse((string?)root.Element("active"), out var a) ? a : null;
            Ui.Post(() =>
            {
                if (token.IsCancellationRequested) return;
                if (!Connected) Generation++;
                Connected = true;
                LastError = null;
                Version = version;
                Preview = preview;
                Active = active;
                if (!inputs.OrderBy(k => k.Key).SequenceEqual(InputNames.OrderBy(k => k.Key)))
                {
                    InputNames = inputs;
                    TablesChanged?.Invoke();
                }
            });
        }
        catch (OperationCanceledException) when (token.IsCancellationRequested) { }
        catch
        {
            Ui.Post(() =>
            {
                if (token.IsCancellationRequested) return;
                Connected = false;
                LastError = $"No answer from vMix on {uri.Host}.";
            });
        }
    }

    /// <summary>Puts <paramref name="input"/> on the target. False when not connected.</summary>
    public bool Route(int input, VMixTarget target)
    {
        var baseUri = BaseUri;
        if (!Connected || baseUri == null) return false;
        var query = target == VMixTarget.Preview
            ? $"Function=PreviewInput&Input={input}"
            : $"Function=SetOutput{(int)target + 1}&Value=Input&Input={input}";
        var uri = new Uri(baseUri, "?" + query);
        _ = Task.Run(async () =>
        {
            try
            {
                using var response = await Http.GetAsync(uri);
                if (!response.IsSuccessStatusCode)
                    Ui.Post(() => LastError = $"vMix refused the command (HTTP {(int)response.StatusCode}).");
            }
            catch
            {
                Ui.Post(() => LastError = "vMix didn't answer the command.");
            }
        });
        return true;
    }
}
