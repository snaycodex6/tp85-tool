using System.Net;
using System.Net.Sockets;

namespace TP85;

internal sealed class TcpTransport : ITransport
{
    private readonly Socket socket = new(AddressFamily.InterNetwork, SocketType.Stream, ProtocolType.Tcp);
    public string Description { get; }

    public TcpTransport(string ip, int port)
    {
        Description = $"{ip}:{port}";
        using var timeout = new CancellationTokenSource(3500);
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
            if (!socket.Poll(milliseconds * 1000, SelectMode.SelectRead)) return [];
            var buffer = new byte[4096];
            int count = socket.Receive(buffer);
            if (count == 0) throw new Issue("L’imprimante a fermé la connexion réseau.", "disconnected");
            return buffer[..count];
        }
        catch (SocketException) { throw new Issue("Connexion réseau interrompue.", "disconnected"); }
    }

    public void Dispose() => socket.Dispose();
}
