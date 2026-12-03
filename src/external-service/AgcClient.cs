using System.Net;
using System.Net.Security;
using System.Security.Cryptography.X509Certificates;

namespace ExternalService;

/// <summary>Connects to the AGC target with mutual TLS.</summary>
internal sealed class AgcClient : IDisposable
{
    private readonly AgcTarget _target;
    private readonly HttpMessageInvoker _invoker;

    public AgcClient(AgcTarget target)
    {
        _target = target;
        var trust = new X509ChainPolicy
        {
            TrustMode = X509ChainTrustMode.CustomRootTrust,
            RevocationMode = X509RevocationMode.NoCheck,
        };
        trust.CustomTrustStore.Add(target.CaCertificate);

        _invoker = new HttpMessageInvoker(new SocketsHttpHandler
        {
            AllowAutoRedirect = false,
            UseCookies = false,
            UseProxy = false,
            // Nothing goes on the wire that the page does not list as sent.
            ActivityHeadersPropagator = null,
            SslOptions = new SslClientAuthenticationOptions
            {
                CertificateChainPolicy = trust,
                ClientCertificateContext =
                    SslStreamCertificateContext.Create(target.ClientCertificate, null, offline: true),
            },
        });
    }

    public async Task<AgcExchange> GetAsync(
        string pathAndQuery, IEnumerable<KeyValuePair<string, string>> headers, CancellationToken cancellation)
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

        try
        {
            using var response = await _invoker.SendAsync(request, cancellation);
            var body = await response.Content.ReadAsStringAsync(cancellation);
            return new AgcExchange(sent, new AgcResponse(response.StatusCode, body), null);
        }
        catch (HttpRequestException failure)
        {
            return new AgcExchange(sent, null, Describe(failure));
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
        _invoker.Dispose();
        // Disposing also removes the temporary key Windows needed for it.
        _target.ClientCertificate.Dispose();
    }
}

internal sealed record SentRequest(string RequestLine, IReadOnlyList<KeyValuePair<string, string>> Headers);

internal sealed record AgcResponse(HttpStatusCode Status, string Body);

/// <summary>One call to the target: either a response or the reason there was none.</summary>
internal sealed record AgcExchange(SentRequest Sent, AgcResponse? Response, string? Failure);
