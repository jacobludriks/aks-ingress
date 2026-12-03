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
/// Stands in for Application Gateway for Containers: serves TLS, requires a client certificate from the
/// test CA, adds the forwarding headers and forwards to container-service. Like real AGC it refuses a
/// missing or untrusted client certificate during TLS. It can instead refuse with HTTP 400, which real
/// AGC was not seen to do, so that a test can read which certificate was offered. Unlike real AGC it
/// does not list the issuers it accepts (SChannel will not without machine settings). It proves
/// nothing about real AGC.
/// </summary>
public sealed class FakeAgc : IAsyncDisposable
{
    public const string RequestId = "fake-agc-request-id";

    /// <summary>Real AGC adds the TLS fingerprint of its caller.</summary>
    private const string Fingerprint = "fake-agc-ja4-fingerprint";

    private readonly WebApplication _app;
    private readonly HttpClient _backend;
    private readonly X509Certificate2 _serverCertificate;

    private FakeAgc(WebApplication app, HttpClient backend, X509Certificate2 serverCertificate)
    {
        _app = app;
        _backend = backend;
        _serverCertificate = serverCertificate;
    }

    public int Port => new Uri(_app.Urls.Single()).Port;

    public static async Task<FakeAgc> StartAsync(
        Uri backendAddress,
        string hostname,
        X509Certificate2 serverCertificate,
        X509Certificate2 clientCa,
        string? forwardedForOverride,
        bool refuseClientCertificatesWithHttp400)
    {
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
                ClientCertificateMode = refuseClientCertificatesWithHttp400
                    ? ClientCertificateMode.AllowCertificate
                    : ClientCertificateMode.RequireCertificate,
                ClientCertificateValidation = (certificate, _, _) =>
                    refuseClientCertificatesWithHttp400 || IsSignedBy(certificate, clientCa),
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
                ? ForwardAsync(context, backend, forwardedForOverride)
                : RefuseAsync(context));
        await app.StartAsync();
        return new FakeAgc(app, backend, serverCertificate);
    }

    private static Task RefuseAsync(HttpContext context)
    {
        context.Response.StatusCode = StatusCodes.Status400BadRequest;
        return context.Response.WriteAsync(
            $"Refused: {context.Connection.ClientCertificate?.Subject ?? "no client certificate"}");
    }

    private static async Task ForwardAsync(HttpContext context, HttpClient backend, string? forwardedForOverride)
    {
        var headers = context.Request.Headers;
        var peer = context.Connection.RemoteIpAddress!.ToString();
        var received = string.Join(", ", headers["X-Forwarded-For"].ToArray());
        // Real AGC appends after a bare comma, without a space.
        headers["X-Forwarded-For"] = forwardedForOverride ?? (received.Length == 0 ? peer : $"{received},{peer}");
        // These two replace whatever the caller sent.
        headers["X-Forwarded-Proto"] = "https";
        headers["X-Request-Id"] = RequestId;
        headers["X-Azure-JA4-Fingerprint"] = Fingerprint;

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
