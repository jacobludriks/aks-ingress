using System.Net;
using System.Net.Security;
using System.Net.Sockets;
using System.Security.Authentication;
using System.Security.Cryptography.X509Certificates;

namespace ExternalService;

/// <summary>Connects to the AGC target over TLS, with the client certificate the test mode selects.</summary>
internal sealed class AgcClient : IDisposable
{
    private readonly AgcTarget _target;
    private readonly X509ChainPolicy _trust;
    private readonly SslStreamCertificateContext _valid;
    private readonly SslStreamCertificateContext _rogue;

    public AgcClient(AgcTarget target)
    {
        _target = target;
        _trust = new X509ChainPolicy
        {
            TrustMode = X509ChainTrustMode.CustomRootTrust,
            RevocationMode = X509RevocationMode.NoCheck,
        };
        _trust.CustomTrustStore.Add(target.CaCertificate);

        // A certificate context is sent even if the server's list of acceptable issuers does not
        // cover it. Otherwise the rogue certificate could silently be left out.
        _valid = SslStreamCertificateContext.Create(target.ClientCertificate, null, offline: true);
        _rogue = SslStreamCertificateContext.Create(target.RogueClientCertificate, null, offline: true);
    }

    public async Task<AgcExchange> GetAsync(
        ClientCertificateMode mode,
        string pathAndQuery,
        IEnumerable<KeyValuePair<string, string>> headers,
        CancellationToken cancellation)
    {
        // The authority always comes from configuration; the caller only chooses the path and query.
        var uri = new Uri(_target.Address.GetLeftPart(UriPartial.Authority) + pathAndQuery);
        using var request = new HttpRequestMessage(HttpMethod.Get, uri);

        // Setting Host also makes it the SNI name and the name the server certificate must carry.
        request.Headers.Host = _target.Hostname;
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
            ConnectTimeout = _target.Timeout,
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
        deadline.CancelAfter(_target.Timeout);

        AgcExchange Failed(AgcFailureKind kind, Exception failure) =>
            new(mode, sent, null, new AgcFailure(kind, Describe(failure)));

        HttpResponseMessage? response = null;
        try
        {
            response = await invoker.SendAsync(request, deadline.Token);
            var body = await response.Content.ReadAsStringAsync(deadline.Token);
            return new AgcExchange(mode, sent, new AgcResponse(response.StatusCode, body), null);
        }
        catch (Exception failure) when (
            failure is HttpRequestException or IOException or OperationCanceledException
            && !cancellation.IsCancellationRequested)
        {
            if (serverCertificateErrors != SslPolicyErrors.None)
            {
                return Failed(AgcFailureKind.ServerCertificateRefused, failure);
            }

            if (!connected)
            {
                return Failed(AgcFailureKind.Unreachable, failure);
            }

            // In TLS 1.3 a server refuses a client certificate after the client has finished its side of
            // the handshake, so the refusal can surface either then or on the first read.
            var endedByTarget = response is null && failure is HttpRequestException
            {
                HttpRequestError: HttpRequestError.SecureConnectionError
                    or HttpRequestError.ResponseEnded
                    or HttpRequestError.Unknown,
            };
            return Failed(endedByTarget ? AgcFailureKind.TlsFailure : AgcFailureKind.NoResponse, failure);
        }
        finally
        {
            response?.Dispose();
        }
    }

    private static string Describe(Exception failure)
    {
        var messages = new List<string>();
        for (var current = failure; current is not null; current = current.InnerException)
        {
            messages.Add(current.Message);
        }

        return string.Join(" -> ", messages);
    }

    public void Dispose()
    {
        // Disposing also removes the temporary keys Windows needed for them.
        _target.ClientCertificate.Dispose();
        _target.RogueClientCertificate.Dispose();
    }
}

internal sealed record SentRequest(string RequestLine, IReadOnlyList<KeyValuePair<string, string>> Headers);

internal sealed record AgcResponse(HttpStatusCode Status, string Body);

/// <summary>Why a call to the target produced no response.</summary>
internal enum AgcFailureKind
{
    /// <summary>No TCP connection was made.</summary>
    Unreachable,

    /// <summary>external-service did not accept the certificate the target presented.</summary>
    ServerCertificateRefused,

    /// <summary>The target ended the TLS connection without an HTTP response.</summary>
    TlsFailure,

    /// <summary>The connection was made, but no complete, readable response arrived in time.</summary>
    NoResponse,
}

internal sealed record AgcFailure(AgcFailureKind Kind, string Detail);

/// <summary>One call to the target: either a response or the reason there was none.</summary>
internal sealed record AgcExchange(
    ClientCertificateMode Mode, SentRequest Sent, AgcResponse? Response, AgcFailure? Failure);
