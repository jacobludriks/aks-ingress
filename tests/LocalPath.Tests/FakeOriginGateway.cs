using System.Net;
using System.Net.Security;
using System.Security.Cryptography.X509Certificates;
using System.Text;
using Microsoft.AspNetCore.Builder;
using Microsoft.AspNetCore.Hosting;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Server.Kestrel.Https;
using Microsoft.Extensions.Logging;

namespace LocalPath.Tests;

/// <summary>
/// Stands in for the origin gateway of one ingress pattern and the private path behind it: serves TLS,
/// requires a client certificate from the test CA, adds the forwarding headers as that pattern's chain
/// would and forwards to container-service. As pattern 1's it refuses a missing or untrusted client
/// certificate during TLS, like real AGC; as pattern 2's or 3's it completes the handshake and answers
/// HTTP 400, as Application Gateway is documented to do in strict mode. Pattern 1's can be told to
/// answer 400 too, so that a test can read which certificate was offered. Unlike the real gateways it
/// does not list the issuers it accepts (SChannel will not without machine settings). Pattern 2's chain,
/// added headers and 400 answers follow what was observed in Azure on 2026-12-04. Pattern 3's have not
/// been observed: what Application Gateway does is taken from pattern 2, what API Management appends and
/// passes on is expected. It proves nothing about real AGC, Application Gateway, API Management or Istio.
/// </summary>
public sealed class FakeOriginGateway : IAsyncDisposable
{
    public const string RequestId = "fake-request-id";

    /// <summary>Made-up private addresses at which the later hops of patterns 2 and 3 see each other.</summary>
    public const string ApplicationGatewayAddress = "10.0.5.4";

    public const string ApiManagementAddress = "10.0.7.4";

    /// <summary>The name of the ingress gateway's entry for pattern 2 or 3, as deployed.</summary>
    private static string IngressHostnameOf(int pattern) => $"ingress-{pattern}.aks-ingress-poc.internal";

    /// <summary>Real AGC and Application Gateway add the TLS fingerprint of their caller.</summary>
    private const string Fingerprint = "fake-ja4-fingerprint";

    private readonly WebApplication _app;
    private readonly HttpClient _backend;
    private readonly X509Certificate2 _serverCertificate;

    private FakeOriginGateway(WebApplication app, HttpClient backend, X509Certificate2 serverCertificate)
    {
        _app = app;
        _backend = backend;
        _serverCertificate = serverCertificate;
    }

    public int Port => new Uri(_app.Urls.Single()).Port;

    public static async Task<FakeOriginGateway> StartAsync(
        int pattern,
        Uri backendAddress,
        string hostname,
        X509Certificate2 serverCertificate,
        X509Certificate2 clientCa,
        string? forwardedForOverride,
        string? patternHeaderOverride,
        bool refuseClientCertificatesWithHttp400)
    {
        // Application Gateway, the origin gateway of patterns 2 and 3, refuses over HTTP, not during TLS.
        var refusesOverHttp = pattern != 1 || refuseClientCertificatesWithHttp400;
        var builder = WebApplication.CreateBuilder();
        builder.Logging.ClearProviders();
        builder.WebHost.ConfigureKestrel(kestrel => kestrel.Listen(IPAddress.Loopback, 0, listen =>
        {
            // Outside TLS, so it runs after a refused handshake and before the socket closes. Closing at
            // once, with the caller's request unread, resets the connection and can destroy the alert
            // that says why. Real AGC's alert reaches external-service.
            listen.Use(next => async connection =>
            {
                await next(connection);
                await Task.Delay(TimeSpan.FromMilliseconds(200));
            });
            listen.UseHttps(new HttpsConnectionAdapterOptions
            {
                // Serving the certificate only for the expected SNI makes a wrong SNI visible to callers.
                ServerCertificateSelector = (_, sni) => sni == hostname ? serverCertificate : null,
                // To answer a bad certificate over HTTP, the handshake has to let it through.
                ClientCertificateMode = refusesOverHttp
                    ? ClientCertificateMode.AllowCertificate
                    : ClientCertificateMode.RequireCertificate,
                ClientCertificateValidation = (certificate, _, _) =>
                    refusesOverHttp || IsSignedBy(certificate, clientCa),
            });
        }));

        var app = builder.Build();
        var backend = new HttpClient(new SocketsHttpHandler
        {
            UseProxy = false,
            UseCookies = false,
            ActivityHeadersPropagator = null,
            RequestHeaderEncodingSelector = (_, _) => Encoding.UTF8,
        })
        {
            BaseAddress = backendAddress,
        };
        app.Run(context =>
            context.Connection.ClientCertificate is { } presented && IsSignedBy(presented, clientCa)
                ? ForwardAsync(context, pattern, backend, forwardedForOverride, patternHeaderOverride)
                : RefuseAsync(context));
        await app.StartAsync();
        return new FakeOriginGateway(app, backend, serverCertificate);
    }

    private static Task RefuseAsync(HttpContext context)
    {
        context.Response.StatusCode = StatusCodes.Status400BadRequest;
        return context.Response.WriteAsync(
            $"Refused: {context.Connection.ClientCertificate?.Subject ?? "no client certificate"}");
    }

    private static async Task ForwardAsync(
        HttpContext context, int pattern, HttpClient backend, string? forwardedForOverride, string? patternHeaderOverride)
    {
        var headers = context.Request.Headers;
        var peer = context.Connection.RemoteIpAddress!.ToString();
        // Application Gateway appends its caller with the port.
        var peerAndPort = $"{peer}:{context.Connection.RemotePort}";
        string[] appended = pattern switch
        {
            1 => [peer],
            2 => [peerAndPort, ApplicationGatewayAddress],
            // API Management appends the address it was called from twice.
            _ => [peerAndPort, ApplicationGatewayAddress, ApplicationGatewayAddress, ApiManagementAddress],
        };
        var received = string.Join(", ", headers["X-Forwarded-For"].ToArray());
        // Real AGC and the Istio ingress gateway append after a bare comma, Application Gateway after a
        // comma and a space. API Management rewrites the whole list with bare commas.
        var chain = string.Join(',', appended);
        headers["X-Forwarded-For"] = forwardedForOverride
            ?? (received.Length == 0 ? chain : received + (pattern == 2 ? ", " : ",") + chain);
        if (pattern == 3)
        {
            headers["X-Forwarded-For"] = headers["X-Forwarded-For"].ToString().Replace(", ", ",");
        }
        // These replace whatever the caller sent. The last is how container-service learns the pattern.
        headers["X-Forwarded-Proto"] = "https";
        headers["X-Request-Id"] = RequestId;
        headers["X-Ingress-Pattern"] = patternHeaderOverride ?? pattern.ToString();
        if (patternHeaderOverride is "")
        {
            headers.Remove("X-Ingress-Pattern");
        }
        // Added by AGC and by Application Gateway.
        headers["X-Azure-JA4-Fingerprint"] = Fingerprint;
        if (pattern != 1)
        {
            // Application Gateway keeps the caller's host name aside. The ingress gateway is called by the
            // pattern's own name there: by Application Gateway in pattern 2, by API Management in pattern 3.
            headers["X-Original-Host"] = headers.Host;
            headers["X-Original-URL"] = context.Request.Path.ToUriComponent() + context.Request.QueryString;
            headers["X-Forwarded-Port"] = "443";
            headers["X-AppGW-Trace-Id"] = "fake-appgw-trace-id";
            headers.Host = IngressHostnameOf(pattern);
        }

        using var request = new HttpRequestMessage(
            HttpMethod.Get,
            backend.BaseAddress!.GetLeftPart(UriPartial.Authority)
                + context.Request.Path.ToUriComponent() + context.Request.QueryString);
        foreach (var header in headers)
        {
            request.Headers.TryAddWithoutValidation(header.Key, (IEnumerable<string?>)header.Value);
        }

        using var response = await backend.SendAsync(request);
        context.Response.StatusCode = (int)response.StatusCode;
        context.Response.ContentType = response.Content.Headers.ContentType?.ToString();
        await response.Content.CopyToAsync(context.Response.Body);
    }

    private static bool IsSignedBy(X509Certificate2 certificate, X509Certificate2 ca)
    {
        using var chain = new X509Chain();
        chain.ChainPolicy.TrustMode = X509ChainTrustMode.CustomRootTrust;
        chain.ChainPolicy.CustomTrustStore.Add(ca);
        chain.ChainPolicy.RevocationMode = X509RevocationMode.NoCheck;
        return chain.Build(certificate);
    }

    public async ValueTask DisposeAsync()
    {
        await _app.DisposeAsync();
        _backend.Dispose();
        _serverCertificate.Dispose();
    }
}
