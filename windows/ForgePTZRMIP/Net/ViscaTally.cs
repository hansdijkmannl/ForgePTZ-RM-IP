using System.Net;
using System.Net.Sockets;

namespace ForgePTZ.RMIP.Net;

/// <summary>What a camera's tally lamps show.</summary>
public enum Lamp { Off, Program, Preview }

/// <summary>
/// Lights the cameras' own tally lamps over VISCA over IP (UDP 52381):
/// red on program, green on preview.
///
///   red    8x 01 7E 01 0A 00 0p FF   (p: 2 on, 3 off)
///   green  8x 01 7E 04 1A 00 0p FF
///
/// A Sony camera turns a lamp off when it hasn't heard "on" for 15 s, so lamps
/// that are on are sent again every 10 s. The camera only follows this with
/// Tally Control set to External in its menu. Everything goes out from one UDP
/// socket, so <see cref="LocalPort"/> tells the RM-IP500 listener which
/// captured packets are our own. Port of the macOS ViscaTally.
/// </summary>
public sealed class ViscaTally : IDisposable
{
    private readonly UdpClient _udp;
    private readonly object _lock = new();
    private readonly Dictionary<string, uint> _sequence = new();
    private readonly Dictionary<string, Lamp> _state = new();

    public int LocalPort { get; }

    public ViscaTally()
    {
        _udp = new UdpClient(new IPEndPoint(IPAddress.Any, 0));
        // Windows: an ICMP "port unreachable" would otherwise end the socket's use.
        try { _udp.Client.IOControl(-1744830452 /* SIO_UDP_CONNRESET */, new byte[] { 0 }, null); } catch { }
        LocalPort = ((IPEndPoint)_udp.Client.LocalEndPoint!).Port;
    }

    /// <summary>Sets the lamps of the camera at <paramref name="ip"/>; sends only on a change.</summary>
    public void Set(Lamp lamp, string ip)
    {
        bool first;
        lock (_lock)
        {
            if (_state.TryGetValue(ip, out var old) && old == lamp) return;
            _state[ip] = lamp;
            first = !_sequence.ContainsKey(ip);
        }
        if (first) Reset(ip);
        Send(lamp, ip, includingOff: true);
    }

    /// <summary>Repeats "on" for every lamp that is on, before the camera's 15 s timeout.</summary>
    public void Refresh()
    {
        List<KeyValuePair<string, Lamp>> lit;
        lock (_lock) lit = _state.Where(kv => kv.Value != Lamp.Off).ToList();
        foreach (var (ip, lamp) in lit) Send(lamp, ip, includingOff: false);
    }

    /// <summary>Both lamps off on every camera we lit, and forget them (also on quit).</summary>
    public void ReleaseAll()
    {
        List<string> ips;
        lock (_lock)
        {
            ips = _state.Keys.ToList();
            _state.Clear();
        }
        foreach (var ip in ips) Send(Lamp.Off, ip, includingOff: true);
    }

    /// <summary>Lamps off for cameras no longer in the table.</summary>
    public void Forget(IReadOnlySet<string> keep)
    {
        List<string> gone;
        lock (_lock)
        {
            gone = _state.Keys.Where(ip => !keep.Contains(ip)).ToList();
            foreach (var ip in gone) _state.Remove(ip);
        }
        foreach (var ip in gone) Send(Lamp.Off, ip, includingOff: true);
    }

    private void Send(Lamp lamp, string ip, bool includingOff)
    {
        bool red = lamp == Lamp.Program, green = lamp == Lamp.Preview;
        if (red || includingOff) Command(new byte[] { 0x81, 0x01, 0x7E, 0x01, 0x0A, 0x00, (byte)(red ? 0x02 : 0x03), 0xFF }, ip);
        if (green || includingOff) Command(new byte[] { 0x81, 0x01, 0x7E, 0x04, 0x1A, 0x00, (byte)(green ? 0x02 : 0x03), 0xFF }, ip);
    }

    /// <summary>VISCA over IP: payload type 01 00 (command), length, sequence number, payload.</summary>
    private void Command(byte[] payload, string ip)
    {
        uint seq;
        lock (_lock)
        {
            seq = _sequence.GetValueOrDefault(ip) + 1;
            _sequence[ip] = seq;
        }
        var packet = new byte[8 + payload.Length];
        packet[0] = 0x01; packet[1] = 0x00; packet[2] = 0x00; packet[3] = (byte)payload.Length;
        packet[4] = (byte)(seq >> 24); packet[5] = (byte)(seq >> 16); packet[6] = (byte)(seq >> 8); packet[7] = (byte)seq;
        payload.CopyTo(packet, 8);
        Transmit(packet, ip);
    }

    /// <summary>Control "reset": the camera starts our sequence numbers from 1 again.</summary>
    private void Reset(string ip)
    {
        lock (_lock) _sequence[ip] = 0;
        Transmit(new byte[] { 0x02, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x01 }, ip);
    }

    private void Transmit(byte[] bytes, string ip)
    {
        if (!IPAddress.TryParse(ip, out var address)) return;
        try { _udp.Send(bytes, bytes.Length, new IPEndPoint(address, 52381)); } catch { /* unreachable now */ }
    }

    public void Dispose() => _udp.Dispose();
}
