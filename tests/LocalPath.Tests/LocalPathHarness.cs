using System.Net;
using System.Net.Sockets;
using AngleSharp.Html.Dom;
using AngleSharp.Html.Parser;
using ContainerService;
using ExternalService;
using Microsoft.AspNetCore.Builder;

namespace LocalPath.Tests;

/// <summary>test client -> external-service -> fake AGC -> container-service, all on real local ports.</summary>
public sealed class LocalPathHarness : IAsyncDisposable
{
    public const string Hostname = "container-service.poc.test";
    public const string PodName = "container-service-test-pod";

    /// <summary>The browser connects from its own loopback address so it differs from the other hops.</summary>
    public const string BrowserAddress = "127.0.0.2";

    /// <summary>The address the fake AGC sees external-service connect from.</summary>
    public const string OutboundAddress = "127.0.0.1";

    private readonly List<IAsyncDisposable> _servers = [];

    /// <summary>Holds the port of a target that is not the fake AGC: refusing, or accepting and silent.</summary>
    private Socket? _deadTarget;

    private LocalPathHarness()
    {
    }

    public HttpClient Browser { get; private set; } = null!;

    public Uri ExternalServiceAddress => Browser.BaseAddress!;

    public int AgcPort { get; private set; }

    public static async Task<LocalPathHarness> StartAsync(LocalPathOptions? options = null)
    {
        options ??= new LocalPathOptions();
        var harness = new LocalPathHarness();
        using var pki = new TestPki();
        using var otherPki = new TestPki("Some other CA");

        var containerService = await harness.StartAsync(ContainerServiceApp.Build(
        [
            "--urls=http://127.0.0.1:0",
            $"--POD_NAME={PodName}",
            "--Logging:LogLevel:Default=Warning",
        ]));

        var serverPki = options.AgcCertificateFromUntrustedCa ? otherPki : pki;
        var agc = await FakeAgc.StartAsync(
            containerService,
            Hostname,
            serverPki.IssueServer(options.AgcCertificateName ?? Hostname),
            pki.CaCertificate,
            options.ForwardedForFromAgc,
            options.AgcRefusesClientCertificatesWithHttp400);
        harness._servers.Add(agc);
        harness.AgcPort = agc.Port;

        var clientPki = options.ClientCertificateFromUntrustedCa ? otherPki : pki;
        var externalService = await harness.StartAsync(ExternalServiceApp.Build(
        [
            "--urls=http://127.0.0.1:0",
            $"--Agc:Address={harness.TargetAddress(options)}",
            $"--Agc:Hostname={Hostname}",
            $"--Agc:ClientCertificatePem={clientPki.IssueClientPem("external-service")}",
            $"--Agc:RogueClientCertificatePem={otherPki.IssueClientPem("rogue-external-service")}",
            $"--Agc:TimeoutSeconds={(options.AgcNeverAnswers ? 2 : 20)}",
            $"--Agc:CaCertificatePem={pki.CaPem}",
            $"--Edge:FrontEndSuppliesClientAddress={options.FrontEndSuppliesClientAddress}",
            "--Logging:LogLevel:Default=Warning",
        ]));

        harness.Browser = CreateBrowser(externalService);
        return harness;
    }

    /// <summary>Browses to external-service and reads both what it sent and what container-service saw.</summary>
    public async Task<ProxiedPage> BrowseAsync(string path = "/", params (string Name, string Value)[] headers)
    {
        using var request = new HttpRequestMessage(HttpMethod.Get, path);
        foreach (var (name, value) in headers)
        {
            Assert.True(request.Headers.TryAddWithoutValidation(name, value));
        }

        using var response = await Browser.SendAsync(request);
        return ProxiedPage.Parse(response.StatusCode, await response.Content.ReadAsStringAsync());
    }

    private string TargetAddress(LocalPathOptions options)
    {
        if (options.Unreachable == UnreachableTarget.UnknownName)
        {
            // .invalid is reserved and never resolves.
            return "https://no-such-target.invalid";
        }

        if (options.Unreachable is null && !options.AgcNeverAnswers)
        {
            return $"https://127.0.0.1:{AgcPort}";
        }

        // A bound socket refuses connections until it listens. A listening one that nobody accepts from
        // completes the TCP handshake and then says nothing.
        _deadTarget = new Socket(AddressFamily.InterNetwork, SocketType.Stream, ProtocolType.Tcp);
        _deadTarget.Bind(new IPEndPoint(IPAddress.Loopback, 0));
        if (options.AgcNeverAnswers)
        {
            _deadTarget.Listen();
        }

        return $"https://127.0.0.1:{((IPEndPoint)_deadTarget.LocalEndPoint!).Port}";
    }

    private async Task<Uri> StartAsync(WebApplication app)
    {
        _servers.Add(app);
        await app.StartAsync();
        return new Uri(app.Urls.Single());
    }

    private static HttpClient CreateBrowser(Uri address)
    {
        var handler = new SocketsHttpHandler
        {
            UseProxy = false,
            ConnectCallback = async (context, cancellation) =>
            {
                var socket = new Socket(AddressFamily.InterNetwork, SocketType.Stream, ProtocolType.Tcp);
                socket.Bind(new IPEndPoint(IPAddress.Parse(BrowserAddress), 0));
                await socket.ConnectAsync(context.DnsEndPoint, cancellation);
                return new NetworkStream(socket, ownsSocket: true);
            },
        };
        return new HttpClient(handler) { BaseAddress = address };
    }

    public async ValueTask DisposeAsync()
    {
        Browser?.Dispose();
        _deadTarget?.Dispose();
        for (var i = _servers.Count - 1; i >= 0; i--)
        {
            await _servers[i].DisposeAsync();
        }
    }
}

public sealed record LocalPathOptions
{
    public bool FrontEndSuppliesClientAddress { get; init; }
    public bool AgcCertificateFromUntrustedCa { get; init; }
    public string? AgcCertificateName { get; init; }
    public bool ClientCertificateFromUntrustedCa { get; init; }

    /// <summary>Replaces the X-Forwarded-For chain the fake AGC forwards. Empty removes the header.</summary>
    public string? ForwardedForFromAgc { get; init; }

    public bool AgcRefusesClientCertificatesWithHttp400 { get; init; }
    public bool AgcNeverAnswers { get; init; }
    public UnreachableTarget? Unreachable { get; init; }
}

public enum UnreachableTarget
{
    ConnectionRefused,
    UnknownName,
}

/// <summary>The HTML external-service returned, with the embedded container-service page.</summary>
public sealed record ProxiedPage(HttpStatusCode Status, string Html, IHtmlDocument External)
{
    public static ProxiedPage Parse(HttpStatusCode status, string html) =>
        new(status, html, new HtmlParser().ParseDocument(html));

    public string ReceivedHtml =>
        External.QuerySelector("iframe#received")?.GetAttribute("srcdoc")
        ?? throw new Xunit.Sdk.XunitException($"No container-service page in ({(int)Status}):\n{Html}");

    /// <summary>The client certificate test mode external-service says it used.</summary>
    public string Mode => ExternalText("client-certificate-mode");

    /// <summary>The kind of outcome external-service reports for its call to the target.</summary>
    public string? Outcome => External.GetElementById("outcome")?.GetAttribute("data-outcome");

    public string ExternalText(string id) => Text(External, id, Html);

    public IHtmlDocument Received => new HtmlParser().ParseDocument(ReceivedHtml);

    /// <summary>The X-Forwarded-For hops as listed on the page, leftmost first.</summary>
    public (string Address, string Label)[] Hops => Rows(Received, "#forwarded-for");

    /// <summary>The headers external-service says it sent.</summary>
    public (string Name, string Value)[] SentHeaders => HeaderRows(External, "#sent-headers");

    /// <summary>The raw request headers container-service listed.</summary>
    public (string Name, string Value)[] ReceivedHeaders => HeaderRows(Received, "#received-headers");

    /// <summary>Header names are case-insensitive, so they are read in lower case.</summary>
    private static (string, string)[] HeaderRows(IHtmlDocument document, string table) =>
        Rows(document, table).Select(row => (row.Item1.ToLowerInvariant(), row.Item2)).ToArray();

    private static (string, string)[] Rows(IHtmlDocument document, string table) => document
        .QuerySelectorAll($"{table} tbody tr")
        .Select(row => (row.Children[0].TextContent, row.Children[1].TextContent))
        .ToArray();

    public string ReceivedText(string id) => Text(Received, id, ReceivedHtml);

    private static string Text(IHtmlDocument document, string id, string html) =>
        document.GetElementById(id)?.TextContent.Trim()
        ?? throw new Xunit.Sdk.XunitException($"No element '{id}' in:\n{html}");
}
