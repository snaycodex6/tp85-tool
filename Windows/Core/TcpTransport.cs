using System.Net;
using System.Net.Sockets;

namespace TP85;

internal sealed class TcpTransport : ITransport
{
    private readonly Socket socket = new(AddressFamily.InterNetwork, SocketType.Stream, ProtocolType.Tcp);
    public string Description { get; }

    public TcpTransport(string ip, int port, int connectTimeout = 3500)
    {
        Description = $"{ip}:{port}";
        using var timeout = new CancellationTokenSource(connectTimeout);
        try
        {
            socket.ConnectAsync(new IPEndPoint(IPAddress.Parse(ip), port), timeout.Token).GetAwaiter().GetResult();
            socket.NoDelay = true;
        }
        catch (Exception e) when (e is SocketException or OperationCanceledException)
        {
            socket.Dispose();
            throw new Issue("Imprimante injoignable. Vérifiez l’adresse, le port et l’accès au réseau local.", "network");
        }
    }

    public void Write(byte[] bytes)
    {
        using var timeout = new CancellationTokenSource(3000);
        try
        {
            int offset = 0;
            while (offset < bytes.Length)
            {
                int n = socket.SendAsync(bytes.AsMemory(offset), SocketFlags.None, timeout.Token).GetAwaiter().GetResult();
                if (n == 0) throw new Issue("Connexion réseau interrompue pendant l’envoi.", "disconnected");
                offset += n;
            }
        }
        catch (OperationCanceledException) { throw new Issue("Délai d’envoi dépassé.", "timeout"); }
        catch (SocketException) { throw new Issue("Connexion réseau interrompue pendant l’envoi.", "disconnected"); }
    }

    public byte[] Read(int milliseconds)
    {
        try
        {
            int microseconds = Math.Clamp(milliseconds, 0, int.MaxValue / 1000) * 1000;
            if (!socket.Poll(microseconds, SelectMode.SelectRead)) return [];
            var buffer = new byte[4096];
            int count = socket.Receive(buffer);
            if (count == 0) throw new Issue("L’imprimante a fermé la connexion réseau.", "disconnected");
            return buffer[..count];
        }
        catch (SocketException) { throw new Issue("Connexion réseau interrompue.", "disconnected"); }
    }

    public void Dispose()
    {
        // Finish queued output even if the device has no return channel.
        try { socket.Shutdown(SocketShutdown.Send); }
        catch (SocketException) { /* Already closed by the printer. */ }
        finally { socket.Dispose(); }
    }
}

internal static class PrinterLink
{
    internal static bool Local(string ip)
    {
        if (!Settings.IPv4(ip)) return false;
        var bytes = IPAddress.Parse(ip).GetAddressBytes();
        return bytes[0] == 10 || (bytes[0] == 172 && bytes[1] is >= 16 and <= 31) ||
            (bytes[0] == 192 && bytes[1] == 168);
    }

    internal static string Probe(string ip, string expectedId)
    {
        if (!Local(ip)) return "unknown";
        try
        {
            using var link = new TcpTransport(ip, 9100, 2000);
            if (expectedId == "") return "reachable";
            var printer = new Printer(link, Timing.SystemClock, _ => { });
            string actual;
            try { actual = printer.EscposSerial(); }
            catch (Issue) { return "reachable"; }
            if (actual == "") return "reachable";
            return actual == expectedId ? "connected" : "different";
        }
        catch (Issue) { return "unreachable"; }
    }
}
