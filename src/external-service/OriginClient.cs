using System.ComponentModel;
using System.Net;
using System.Net.Security;
using System.Net.Sockets;
using System.Security.Authentication;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.Text;

namespace ExternalService;

/// <summary>Connects to an origin gateway over TLS, with the client certificate the test mode selects.</summary>
internal sealed class OriginClient : IDisposable
{
    private readonly OriginTargets _configured;
    private readonly X509ChainPolicy _trust;
    private readonly SslStreamCertificateContext _valid;
    private readonly SslStreamCertificateContext _rogue;

    public OriginClient(OriginTargets configured)
    {
        _configured = configured;
        _trust = new X509ChainPolicy
        {
            TrustMode = X509ChainTrustMode.CustomRootTrust,
            RevocationMode = X509RevocationMode.NoCheck,
        };
        _trust.CustomTrustStore.Add(configured.CaCertificate);

        // A certificate context is sent even if the server's list of acceptable issuers does not
        // cover it. Otherwise the rogue certificate could silently be left out.
        _valid = SslStreamCertificateContext.Create(configured.ClientCertificate, null, offline: true);
        _rogue = SslStreamCertificateContext.Create(configured.RogueClientCertificate, null, offline: true);
    }

    public async Task<OriginExchange> GetAsync(
        OriginTarget target,
        ClientCertificateMode mode,
        string pathAndQuery,
        IEnumerable<KeyValuePair<string, string>> headers,
        CancellationToken cancellation)
    {
        // The authority always comes from configuration; the caller only chooses the path and query.
        var uri = new Uri(target.Address.GetLeftPart(UriPartial.Authority) + pathAndQuery);
        using var request = new HttpRequestMessage(HttpMethod.Get, uri);

        // Setting Host also makes it the SNI name and the name the server certificate must carry.
        request.Headers.Host = target.Hostname;
        foreach (var (name, value) in headers)
        {
            request.Headers.TryAddWithoutValidation(name, value);
        }

        var sent = new SentRequest(
            $"{request.Method} {uri.AbsoluteUri}",
            request.Headers.NonValidated
                .SelectMany(header => header.Value, (header, value) => KeyValuePair.Create(header.Key, value))
                .ToList());

        var connected = false;
        var serverCertificateErrors = SslPolicyErrors.None;

        // Each call has its own handler, so it makes a new connection, no mode can ride on a connection
        // another one authenticated, and the outcome is current.
        using var invoker = new HttpMessageInvoker(new SocketsHttpHandler
        {
            AllowAutoRedirect = false,
            UseCookies = false,
            UseProxy = false,
            // Nothing goes on the wire that the page does not list as sent.
            ActivityHeadersPropagator = null,
            // The web server read the browser's header values as UTF-8, so this puts the same bytes on
            // the wire. By default HttpClient refuses anything beyond ASCII before sending.
            RequestHeaderEncodingSelector = (_, _) => Encoding.UTF8,
            ConnectTimeout = _configured.Timeout,
            ConnectCallback = async (context, token) =>
            {
                var socket = new Socket(SocketType.Stream, ProtocolType.Tcp) { NoDelay = true };
                try
                {
                    await socket.ConnectAsync(context.DnsEndPoint, token);
                }
                catch
                {
                    socket.Dispose();
                    throw;
                }

                connected = true;
                return new NetworkStream(socket, ownsSocket: true);
            },
            SslOptions = new SslClientAuthenticationOptions
            {
                AllowTlsResume = false,
                // On Windows .NET begins a handshake without a certificate even when it has one, and
                // SChannel then lets a later connection without a certificate inherit it, resumption off or
                // not. A setting the other modes do not use gives this mode credentials of its own. It does
                // not change validation, which CertificateChainPolicy decides.
                CertificateRevocationCheckMode = mode == ClientCertificateMode.None
                    ? X509RevocationMode.Online
                    : X509RevocationMode.NoCheck,
                CertificateChainPolicy = _trust.Clone(),
                ClientCertificateContext = mode switch
                {
                    ClientCertificateMode.Valid => _valid,
                    ClientCertificateMode.Rogue => _rogue,
                    _ => null,
                },
                RemoteCertificateValidationCallback = (_, _, _, errors) =>
                    (serverCertificateErrors = errors) == SslPolicyErrors.None,
            },
        });

        using var deadline = CancellationTokenSource.CreateLinkedTokenSource(cancellation);
        deadline.CancelAfter(_configured.Timeout);

        OriginExchange Failed(OriginFailureKind kind, Exception failure) =>
            new(mode, sent, null, new OriginFailure(kind, Describe(failure)));

        HttpResponseMessage? response = null;
        try
        {
            response = await invoker.SendAsync(request, deadline.Token);
            var body = await response.Content.ReadAsStringAsync(deadline.Token);
            return new OriginExchange(mode, sent, new OriginResponse(response.StatusCode, body), null);
        }
        catch (Exception failure) when (
            failure is HttpRequestException or IOException or OperationCanceledException
            && !cancellation.IsCancellationRequested)
        {
            if (serverCertificateErrors != SslPolicyErrors.None)
            {
                return Failed(OriginFailureKind.ServerCertificateRefused, failure);
            }

            if (!connected)
            {
                return Failed(OriginFailureKind.Unreachable, failure);
            }

            // In TLS 1.3 a server refuses a client certificate after the client has finished its side of
            // the handshake, so the refusal can surface either then or on the first read. Where the
            // connection broke therefore says nothing; only an error from the TLS layer itself does.
            var kind = OriginFailureKind.NoResponse;
            if (response is null && failure is HttpRequestException)
            {
                var causes = Causes(failure).ToList();
                if (causes.Any(IsTlsError))
                {
                    kind = OriginFailureKind.TlsFailure;
                }
                else if (causes.Any(cause => cause is IOException))
                {
                    kind = OriginFailureKind.ConnectionClosed;
                }
            }

            return Failed(kind, failure);
        }
        finally
        {
            response?.Dispose();
        }
    }

    /// <summary>
    /// An alert from the target, or bytes that are not valid TLS. Windows reports these as an SChannel
    /// status, Linux as an OpenSSL error. A closed, reset or broken connection is only a socket error.
    /// </summary>
    private static bool IsTlsError(Exception cause) =>
        cause is AuthenticationException or CryptographicException or Win32Exception and not SocketException;

    private static IEnumerable<Exception> Causes(Exception failure)
    {
        for (var current = failure; current is not null; current = current.InnerException)
        {
            yield return current;
        }
    }

    private static string Describe(Exception failure) =>
        string.Join(" -> ", Causes(failure).Select(cause => cause.Message));

    public void Dispose()
    {
        // Disposing also removes the temporary keys Windows needed for them.
        _configured.ClientCertificate.Dispose();
        _configured.RogueClientCertificate.Dispose();
    }
}

internal sealed record SentRequest(string RequestLine, IReadOnlyList<KeyValuePair<string, string>> Headers);

internal sealed record OriginResponse(HttpStatusCode Status, string Body);

/// <summary>Why a call to the target produced no response.</summary>
internal enum OriginFailureKind
{
    /// <summary>No TCP connection was made.</summary>
    Unreachable,

    /// <summary>external-service did not accept the certificate the target presented.</summary>
    ServerCertificateRefused,

    /// <summary>The TLS layer reported an error, such as an alert from the target, instead of a response.</summary>
    TlsFailure,

    /// <summary>The connection ended without a response and without a TLS error, so why is not known.</summary>
    ConnectionClosed,

    /// <summary>The connection was made, but no complete, readable response arrived in time.</summary>
    NoResponse,
}

internal sealed record OriginFailure(OriginFailureKind Kind, string Detail);

/// <summary>One call to the target: either a response or the reason there was none.</summary>
internal sealed record OriginExchange(
    ClientCertificateMode Mode, SentRequest Sent, OriginResponse? Response, OriginFailure? Failure);
