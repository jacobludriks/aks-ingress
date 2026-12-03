using System.Net;
using System.Net.Security;
using System.Net.Sockets;
using System.Security.Cryptography.X509Certificates;

namespace LocalPath.Tests;

/// <summary>When a target that is not the fake AGC ends each connection.</summary>
public enum TargetCloses
{
    DuringTheHandshake,
    AfterTheRequest,
    WithAResetAfterTheRequest,
}

/// <summary>
/// A target that accepts connections and ends them without an HTTP response and without a TLS alert,
/// as something that is broken, restarting or in the way would. It judges no client certificate.
/// </summary>
internal sealed class ClosingTarget : IAsyncDisposable
{
    private readonly TcpListener _listener = new(IPAddress.Loopback, 0);
    private readonly Task _serving;

    private ClosingTarget(X509Certificate2 serverCertificate, TargetCloses when)
    {
        _listener.Start();
        _serving = ServeAsync(serverCertificate, when);
    }

    public int Port => ((IPEndPoint)_listener.LocalEndpoint).Port;

    public static ClosingTarget Start(X509Certificate2 serverCertificate, TargetCloses when) =>
        new(serverCertificate, when);

    private async Task ServeAsync(X509Certificate2 serverCertificate, TargetCloses when)
    {
        while (true)
        {
            Socket socket;
            try
            {
                socket = await _listener.AcceptSocketAsync();
            }
            catch (Exception stopped) when (stopped is SocketException or ObjectDisposedException)
            {
                return;
            }

            using (socket)
            {
                await using var stream = new NetworkStream(socket);
                var buffer = new byte[16 * 1024];
                if (when == TargetCloses.DuringTheHandshake)
                {
                    // Reading what the client opened with first makes the close a plain end of stream.
                    _ = await stream.ReadAsync(buffer);
                }
                else
                {
                    await using var tls = new SslStream(stream);
                    await tls.AuthenticateAsServerAsync(serverCertificate);
                    _ = await tls.ReadAsync(buffer);
                    if (when == TargetCloses.WithAResetAfterTheRequest)
                    {
                        socket.LingerState = new LingerOption(true, 0);
                        socket.Close();
                        continue;
                    }
                }

                socket.Shutdown(SocketShutdown.Both);
            }
        }
    }

    public async ValueTask DisposeAsync()
    {
        _listener.Stop();
        await _serving;
    }
}
