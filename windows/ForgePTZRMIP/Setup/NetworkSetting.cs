using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Text;

namespace ForgePTZ.RMIP.Setup;

/// <summary>
/// Sony's VISCA over IP "network setting" protocol (UDP 52380), as described in
/// the technical manuals of Sony's IP PTZ cameras and used for RM-IP
/// controllers too. Messages are STX (0x02), "KEY:value" fields each ended by
/// 0xFF, then ETX (0x03):
///
///   inquiry   02 "ENQ:network" FF 03                       (broadcast)
///   reply     02 "MAC:…" FF "MODEL:…" FF "IPADR:…" FF … "WRITE:on" FF 03
///   setting   02 "MAC:…" FF "IPADR:…" FF "MASK:…" FF "GATEWAY:…" FF "NAME:…" FF 03
///   answer    02 "ACK:…" FF 03  or  02 "NAK:…" FF 03
///
/// Devices answer by broadcast to port 52380, so we listen on that port.
/// Port of the macOS app's NetworkSetting.
/// </summary>
public static class NetworkSetting
{
    public const int Port = 52380;

    public static byte[] Encode(IEnumerable<(string Key, string Value)> fields)
    {
        var data = new List<byte> { 0x02 };
        foreach (var (key, value) in fields)
        {
            data.AddRange(Encoding.UTF8.GetBytes($"{key}:{value}"));
            data.Add(0xFF);
        }
        data.Add(0x03);
        return data.ToArray();
    }

    public static byte[] Inquiry => Encode(new[] { ("ENQ", "network") });

    /// <summary>Fields in order of appearance; keys are upper-cased.</summary>
    public static List<(string Key, string Value)>? Decode(byte[] data)
    {
        if (data.Length == 0 || data[0] != 0x02) return null;
        var end = Array.IndexOf(data, (byte)0x03, 1);
        ReadOnlySpan<byte> body = data.AsSpan(1, (end < 0 ? data.Length : end) - 1);
        var fields = new List<(string, string)>();
        while (!body.IsEmpty)
        {
            var stop = body.IndexOf((byte)0xFF);
            var chunk = stop < 0 ? body : body[..stop];
            body = stop < 0 ? ReadOnlySpan<byte>.Empty : body[(stop + 1)..];
            if (chunk.IsEmpty) continue;
            var text = Encoding.UTF8.GetString(chunk);
            var colon = text.IndexOf(':');
            fields.Add(colon < 0 ? (text.ToUpperInvariant(), "") : (text[..colon].ToUpperInvariant(), text[(colon + 1)..]));
        }
        return fields;
    }

    /// <summary>The PC's active IPv4 addresses with their masks (no loopback, no link-local).</summary>
    private static IEnumerable<(uint Address, uint Mask)> OwnSubnets()
    {
        foreach (var nic in NetworkInterface.GetAllNetworkInterfaces())
        {
            if (nic.OperationalStatus != OperationalStatus.Up || nic.NetworkInterfaceType == NetworkInterfaceType.Loopback) continue;
            foreach (var u in nic.GetIPProperties().UnicastAddresses)
            {
                if (u.Address.AddressFamily != AddressFamily.InterNetwork) continue;
                var address = ToUInt(u.Address);
                if (address >> 16 == 0xA9FE) continue; // link-local
                var mask = u.IPv4Mask is { } m && !m.Equals(IPAddress.Any) ? ToUInt(m) : PrefixMask(u.PrefixLength);
                yield return (address, mask);
            }
        }
    }

    /// <summary>Every IPv4 broadcast address of this PC's active interfaces, plus the limited broadcast.</summary>
    public static List<string> BroadcastAddresses(bool includeLimited = true)
    {
        var result = includeLimited ? new List<string> { "255.255.255.255" } : new List<string>();
        foreach (var (address, mask) in OwnSubnets())
        {
            var broadcast = FromUInt(address | ~mask);
            if (!result.Contains(broadcast)) result.Add(broadcast);
        }
        return result.Count == 0 ? new List<string> { "255.255.255.255" } : result;
    }

    /// <summary>
    /// Every host address in this PC's own IPv4 subnets (up to /22 each), except
    /// the PC itself. The RM-IP500 ignores broadcast inquiries and only answers
    /// one sent straight to its address.
    /// </summary>
    public static List<string> SubnetHosts()
    {
        var hosts = new List<string>();
        foreach (var (address, mask) in OwnSubnets())
        {
            var size = ~mask;
            if (size < 3 || size > 1023) continue;
            var network = address & mask;
            for (uint host = 1; host < size; host++)
                if (network + host != address) hosts.Add(FromUInt(network + host));
        }
        return hosts;
    }

    private static uint ToUInt(IPAddress ip)
    {
        var b = ip.GetAddressBytes();
        return (uint)(b[0] << 24 | b[1] << 16 | b[2] << 8 | b[3]);
    }

    private static string FromUInt(uint a) => $"{a >> 24}.{(a >> 16) & 255}.{(a >> 8) & 255}.{a & 255}";

    private static uint PrefixMask(int prefix) => prefix <= 0 ? 0 : prefix >= 32 ? 0xFFFFFFFF : ~((1u << (32 - prefix)) - 1);
}

/// <summary>
/// A UDP socket bound to port 52380 that can broadcast. Blocking with a
/// 200 ms receive timeout; use it off the UI thread.
/// </summary>
public sealed class NetworkSettingSocket : IDisposable
{
    private readonly Socket _socket;

    public NetworkSettingSocket()
    {
        _socket = new Socket(AddressFamily.InterNetwork, SocketType.Dgram, ProtocolType.Udp);
        _socket.SetSocketOption(SocketOptionLevel.Socket, SocketOptionName.ReuseAddress, true);
        _socket.EnableBroadcast = true;
        _socket.ReceiveTimeout = 200;
        try
        {
            _socket.Bind(new IPEndPoint(IPAddress.Any, NetworkSetting.Port));
        }
        catch (SocketException e)
        {
            _socket.Dispose();
            throw new InvalidOperationException(
                $"Could not listen on UDP port 52380 ({e.Message}). Is the Sony RM-IP Setup Tool or another app using it?", e);
        }
    }

    public void Send(byte[] data, string ip, int port = NetworkSetting.Port)
    {
        try { _socket.SendTo(data, new IPEndPoint(IPAddress.Parse(ip), port)); } catch { /* unreachable host */ }
    }

    /// <summary>Next datagram, or null after the 200 ms receive timeout.</summary>
    public (byte[] Data, string From)? Receive()
    {
        var buffer = new byte[4096];
        EndPoint from = new IPEndPoint(IPAddress.Any, 0);
        try
        {
            var count = _socket.ReceiveFrom(buffer, ref from);
            return count > 0 ? (buffer[..count], ((IPEndPoint)from).Address.ToString()) : null;
        }
        catch (SocketException)
        {
            return null;
        }
    }

    public void Dispose() => _socket.Dispose();
}
