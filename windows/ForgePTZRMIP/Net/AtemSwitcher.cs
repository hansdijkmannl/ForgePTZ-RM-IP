using System.Net.Sockets;
using CommunityToolkit.Mvvm.ComponentModel;

namespace ForgePTZ.RMIP.Net;

/// <summary>
/// Minimal ATEM client: speaks just enough of the switcher's UDP protocol
/// (port 9910) to stay connected, read input names and aux sources, and set an
/// aux output's source (CAuS), and follow program and preview (tally). The only
/// command it ever sends is "set aux source". Port of the macOS
/// app's ATEMSwitcher. All state changes happen on the UI thread.
/// </summary>
public sealed partial class AtemSwitcher : ObservableObject
{
    [ObservableProperty] private bool _connected;
    /// <summary>The switcher answered, but every connection it allows is in use.</summary>
    [ObservableProperty] private bool _full;
    [ObservableProperty] private string? _productName;
    /// <summary>Long names of the external inputs (source id &lt; 1000).</summary>
    public Dictionary<int, string> InputNames { get; private set; } = new();
    /// <summary>Source on each aux output (0-based aux index → source id).</summary>
    public Dictionary<int, int> AuxSources { get; private set; } = new();
    /// <summary>Sources on program and preview (keyers included), from tally by source.</summary>
    public HashSet<int> Program { get; private set; } = new();
    public HashSet<int> Preview { get; private set; } = new();
    private bool _hasSourceTally;
    /// <summary>Goes up with every new connection.</summary>
    public int Generation { get; private set; }
    /// <summary>Raised when input names or aux sources change.</summary>
    public event Action? TablesChanged;

    public string Host { get; private set; } = "";
    public int Port { get; set; } = 9910;

    private UdpClient? _udp;
    private CancellationTokenSource? _cts;
    private ushort _sessionId = 0x53AB;
    private DateTime _lastReceived = DateTime.MinValue;
    private DateTime _retryAt = DateTime.MinValue;
    private static readonly TimeSpan FullRetry = TimeSpan.FromSeconds(10);
    private bool _askedAgain;
    private ushort _localId;
    private readonly Dictionary<ushort, byte[]> _unacked = new();

    private const byte AckRequest = 0x01, Hello = 0x02, AckReply = 0x10;

    public void Connect(string host)
    {
        Disconnect();
        Host = host;
        if (string.IsNullOrEmpty(host)) return;
        _cts = new CancellationTokenSource();
        var token = _cts.Token;
        OpenConnection();
        // Reconnect when the switcher goes quiet (it pings about twice a second).
        _ = Task.Run(async () =>
        {
            while (!token.IsCancellationRequested)
            {
                try { await Task.Delay(2000, token); } catch { return; }
                Ui.Post(() =>
                {
                    if (token.IsCancellationRequested) return;
                    if (DateTime.Now >= _retryAt && (DateTime.Now - _lastReceived).TotalSeconds > 5)
                    {
                        MarkDisconnected();
                        OpenConnection();
                    }
                });
            }
        }, token);
    }

    public void Disconnect()
    {
        _cts?.Cancel();
        _cts = null;
        _udp?.Dispose();
        _udp = null;
        Host = "";
        _retryAt = DateTime.MinValue;
        Full = false;
        MarkDisconnected();
        InputNames = new();
        ProductName = null;
        TablesChanged?.Invoke();
    }

    private void MarkDisconnected()
    {
        Connected = false;
        AuxSources = new();
        Program = new();
        Preview = new();
        _hasSourceTally = false;
        TablesChanged?.Invoke();
    }

    private void OpenConnection()
    {
        _udp?.Dispose();
        // "Full" stays shown while asking again, until that goes unanswered too.
        if (Full)
        {
            if (_askedAgain) Full = false;
            _askedAgain = true;
        }
        UdpClient udp;
        try
        {
            udp = new UdpClient();
            udp.Connect(Host, Port);
        }
        catch
        {
            return;
        }
        _udp = udp;
        _sessionId = 0x53AB;
        _localId = 0;
        _unacked.Clear();
        var token = _cts?.Token ?? CancellationToken.None;
        _ = Task.Run(async () =>
        {
            while (!token.IsCancellationRequested)
            {
                UdpReceiveResult result;
                try { result = await udp.ReceiveAsync(token); }
                catch (OperationCanceledException) { return; }
                catch (ObjectDisposedException) { return; }
                catch (SocketException) { continue; } // e.g. port unreachable before the switcher is up
                var data = result.Buffer;
                Ui.Post(() => { if (_udp == udp) Handle(data); });
            }
        }, token);
        Send(new byte[] { 0x10, 0x14, 0x53, 0xAB, 0, 0, 0, 0, 0, 0x3A, 0, 0, 0x01, 0, 0, 0, 0, 0, 0, 0 });
    }

    private void Send(byte[] bytes)
    {
        try { _udp?.Send(bytes, bytes.Length); } catch { /* not reachable yet */ }
    }

    private void SendAck(ushort remoteId) =>
        Send(new byte[] { 0x80, 0x0C, (byte)(_sessionId >> 8), (byte)(_sessionId & 0xFF),
                          (byte)(remoteId >> 8), (byte)(remoteId & 0xFF), 0, 0, 0, 0, 0, 0 });

    private void Handle(byte[] b)
    {
        if (b.Length < 12) return;
        var flags = b[0] >> 3;
        var length = Math.Min(((b[0] & 0x07) << 8) | b[1], b.Length);
        _sessionId = (ushort)((b[2] << 8) | b[3]);
        var remoteId = (ushort)((b[10] << 8) | b[11]);
        _lastReceived = DateTime.Now;

        if ((flags & Hello) != 0)
        {
            // Status of the answer: 2 connected, 3 no free connection, 4 start over.
            switch (b.Length > 12 ? b[12] : 2)
            {
                case 3:
                    Full = true;
                    _askedAgain = false;
                    _retryAt = DateTime.Now + FullRetry;
                    _lastReceived = DateTime.MinValue;
                    MarkDisconnected();
                    break;
                case 4:
                    _lastReceived = DateTime.MinValue;
                    break;
                default:
                    SendAck(0);
                    break;
            }
            return;
        }
        if ((flags & AckReply) != 0)
        {
            var acked = (ushort)((b[4] << 8) | b[5]);
            foreach (var id in _unacked.Keys.Where(k => k <= acked).ToList()) _unacked.Remove(id);
        }
        if ((flags & AckRequest) != 0) SendAck(remoteId);
        if (Full) Full = false;
        if (!Connected)
        {
            Generation++;
            Connected = true;
        }

        var changed = false;
        var i = 12;
        while (i + 8 <= length)
        {
            var size = (b[i] << 8) | b[i + 1];
            if (size < 8 || i + size > length) break;
            var name = System.Text.Encoding.ASCII.GetString(b, i + 4, 4);
            changed |= HandleCommand(name, b.AsSpan(i + 8, size - 8));
            i += size;
        }
        if (changed) TablesChanged?.Invoke();
    }

    private bool HandleCommand(string name, ReadOnlySpan<byte> body)
    {
        int U16(ReadOnlySpan<byte> s, int at) => s.Length > at + 1 ? (s[at] << 8) | s[at + 1] : 0;
        switch (name)
        {
            case "_pin":
            {
                var n = body[..Math.Min(44, body.Length)];
                var end = n.IndexOf((byte)0);
                var product = System.Text.Encoding.UTF8.GetString(end >= 0 ? n[..end] : n);
                if (ProductName != product) ProductName = product;
                return false;
            }
            case "InPr" when body.Length >= 26:
            {
                // Input properties: source id, then a 20-byte long name.
                var source = U16(body, 0);
                if (source <= 0 || source >= 1000) return false;
                var n = body.Slice(2, 20);
                var end = n.IndexOf((byte)0);
                var inputName = System.Text.Encoding.UTF8.GetString(end >= 0 ? n[..end] : n);
                if (InputNames.GetValueOrDefault(source) == inputName) return false;
                InputNames = new Dictionary<int, string>(InputNames) { [source] = inputName };
                return true;
            }
            case "AuxS" when body.Length >= 4:
            {
                // Aux source: aux index, unused byte, source id.
                int aux = body[0], source = U16(body, 2);
                if (AuxSources.TryGetValue(aux, out var old) && old == source) return false;
                AuxSources = new Dictionary<int, int>(AuxSources) { [aux] = source };
                return true;
            }
            case "TlSr":
            {
                // Tally by source: count, then source id and state (bit 0 program, bit 1 preview).
                _hasSourceTally = true;
                var pgm = new HashSet<int>();
                var pvw = new HashSet<int>();
                for (var k = 0; k < U16(body, 0); k++)
                {
                    var at = 2 + 3 * k;
                    if (body.Length <= at + 2) break;
                    int source = U16(body, at), state = body[at + 2];
                    if ((state & 1) != 0) pgm.Add(source);
                    if ((state & 2) != 0) pvw.Add(source);
                }
                if (pgm.SetEquals(Program) && pvw.SetEquals(Preview)) return false;
                Program = pgm;
                Preview = pvw;
                return true;
            }
            case "PrgI" when !_hasSourceTally && body.Length > 3 && body[0] == 0:
                if (Program.Count == 1 && Program.Contains(U16(body, 2))) return false;
                Program = new HashSet<int> { U16(body, 2) };
                return true;
            case "PrvI" when !_hasSourceTally && body.Length > 3 && body[0] == 0:
                if (Preview.Count == 1 && Preview.Contains(U16(body, 2))) return false;
                Preview = new HashSet<int> { U16(body, 2) };
                return true;
        }
        return false;
    }

    /// <summary>Routes <paramref name="source"/> to aux output <paramref name="aux"/> (0-based).</summary>
    public bool SetAux(int aux, int source)
    {
        if (aux is < 0 or > 255 || source is < 0 or > 0xFFFF) return false;
        // Mask (set source), aux index, source id.
        return SendCommand("CAuS", new byte[] { 0x01, (byte)aux, (byte)(source >> 8), (byte)(source & 0xFF) });
    }

    /// <summary>One command in one reliable packet, resent until acknowledged (three tries).</summary>
    private bool SendCommand(string name, byte[] body)
    {
        if (!Connected) return false;
        var size = 8 + body.Length;
        var payload = new List<byte> { (byte)(size >> 8), (byte)(size & 0xFF), 0, 0 };
        payload.AddRange(System.Text.Encoding.ASCII.GetBytes(name));
        payload.AddRange(body);
        var length = 12 + payload.Count;
        _localId = (ushort)((_localId + 1) & 0x7FFF);
        var id = _localId;
        var packet = new byte[12];
        packet[0] = (byte)(0x08 | ((length >> 8) & 0x07));
        packet[1] = (byte)(length & 0xFF);
        packet[2] = (byte)(_sessionId >> 8); packet[3] = (byte)(_sessionId & 0xFF);
        packet[10] = (byte)(id >> 8); packet[11] = (byte)(id & 0xFF);
        var full = packet.Concat(payload).ToArray();
        _unacked[id] = full;
        Send(full);
        _ = Task.Run(async () =>
        {
            for (var n = 0; n < 2; n++)
            {
                await Task.Delay(250);
                Ui.Post(() => { if (_unacked.TryGetValue(id, out var again)) Send(again); });
            }
            await Task.Delay(250);
            Ui.Post(() => _unacked.Remove(id));
        });
        return true;
    }
}
