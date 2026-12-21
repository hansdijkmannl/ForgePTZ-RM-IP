using System.Net.Sockets;
using System.Text;
using CommunityToolkit.Mvvm.ComponentModel;

namespace ForgePTZ.RMIP.Net;

/// <summary>
/// Minimal RossTalk client for a Ross Carbonite (TCP port 7788): keeps a
/// connection open and sends <c>XPT AUX:&lt;aux&gt;:IN:&lt;input&gt;</c>. Nothing else
/// is ever sent. RossTalk has no documented way to ask what is on an aux, so
/// the app can't read back the result or the input names: it only sends.
/// Port of the macOS RossTalkClient.
/// </summary>
public sealed partial class RossTalkClient : ObservableObject
{
    [ObservableProperty] private bool _connected;
    /// <summary>The last line the switcher sent, if it sends anything at all.</summary>
    [ObservableProperty] private string? _lastReply;
    [ObservableProperty] private string? _lastError;
    public int Generation { get; private set; }

    public string Host { get; private set; } = "";
    private TcpClient? _tcp;
    private NetworkStream? _stream;
    private CancellationTokenSource? _cts;

    /// <summary>"192.0.2.30" or "192.0.2.30:7788"; empty disconnects.</summary>
    public void Connect(string host)
    {
        Disconnect();
        Host = host;
        if (string.IsNullOrEmpty(host)) return;
        _cts = new CancellationTokenSource();
        var token = _cts.Token;
        _ = Task.Run(() => Run(token), token);
    }

    public void Disconnect()
    {
        _cts?.Cancel();
        _cts = null;
        _stream = null;
        _tcp?.Dispose();
        _tcp = null;
        Host = "";
        Connected = false;
        LastReply = null;
        LastError = null;
    }

    private async Task Run(CancellationToken token)
    {
        var parts = Host.Split(':');
        var name = parts[0];
        var port = parts.Length == 2 && int.TryParse(parts[1], out var p) ? p : 7788;
        while (!token.IsCancellationRequested)
        {
            var tcp = new TcpClient { NoDelay = true };
            try
            {
                using var connectTimeout = CancellationTokenSource.CreateLinkedTokenSource(token);
                connectTimeout.CancelAfter(3000);
                await tcp.ConnectAsync(name, port, connectTimeout.Token);
                var stream = tcp.GetStream();
                Ui.Post(() =>
                {
                    if (token.IsCancellationRequested) return;
                    _tcp = tcp;
                    _stream = stream;
                    Generation++;
                    Connected = true;
                    LastError = null;
                });
                var buffer = new byte[4096];
                while (!token.IsCancellationRequested)
                {
                    var n = await stream.ReadAsync(buffer, token);
                    if (n == 0) break; // closed by the switcher
                    var text = Encoding.UTF8.GetString(buffer, 0, n);
                    var line = text.Split('\r', '\n', StringSplitOptions.RemoveEmptyEntries).LastOrDefault();
                    if (!string.IsNullOrEmpty(line)) Ui.Post(() => LastReply = line);
                }
            }
            catch (OperationCanceledException) when (token.IsCancellationRequested)
            {
                tcp.Dispose();
                return;
            }
            catch
            {
                // Refused, unreachable or dropped: say so and try again below.
            }
            tcp.Dispose();
            Ui.Post(() =>
            {
                if (token.IsCancellationRequested) return;
                _stream = null;
                Connected = false;
                LastError = $"No connection to the Carbonite on {name} port {port}.";
            });
            try { await Task.Delay(3000, token); } catch { return; }
        }
    }

    /// <summary>The RossTalk line that routes <paramref name="input"/> to aux bus <paramref name="aux"/> (both 1-based).</summary>
    public static string Command(int aux, int input) => $"XPT AUX:{aux}:IN:{input}";

    /// <summary>Routes <paramref name="input"/> to aux bus <paramref name="aux"/>. False when not connected.</summary>
    public bool Route(int input, int aux)
    {
        var stream = _stream;
        if (!Connected || stream == null) return false;
        var bytes = Encoding.ASCII.GetBytes(Command(aux, input) + "\r\n");
        _ = Task.Run(async () =>
        {
            try { await stream.WriteAsync(bytes); }
            catch (Exception e) { Ui.Post(() => LastError = $"Sending to the Carbonite failed: {e.Message}"); }
        });
        return true;
    }
}
