using System.Net;
using System.Net.Sockets;
using System.Security.Cryptography.X509Certificates;
using System.Text;
using AngleSharp.Html.Dom;
using AngleSharp.Html.Parser;
using ContainerService;
using ExternalService;
using Microsoft.AspNetCore.Builder;

namespace LocalPath.Tests;

/// <summary>
/// test client -> external-service -> fake origin gateway -> container-service, all on real local ports.
/// There is one fake origin gateway per ingress pattern; pattern 1's stands in for AGC.
/// </summary>
public sealed class LocalPathHarness : IAsyncDisposable
{
    public const string Hostname = "container-service.poc.test";
    public const string PodName = "container-service-test-pod";

    /// <summary>The name the origin gateway of an ingress pattern answers to.</summary>
    public static string HostnameOf(int pattern) => pattern == 1 ? Hostname : $"pattern-{pattern}.poc.test";

    /// <summary>The browser connects from its own loopback address so it differs from the other hops.</summary>
    public const string BrowserAddress = "127.0.0.2";

    /// <summary>The address a fake origin gateway sees external-service connect from.</summary>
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

    private readonly Dictionary<int, int> _furtherPorts = [];

    /// <summary>The port of the fake origin gateway of an ingress pattern.</summary>
    public int GatewayPort(int pattern) => pattern == 1 ? AgcPort : _furtherPorts[pattern];

    public static async Task<LocalPathHarness> StartAsync(LocalPathOptions? options = null)
    {
        var harness = new LocalPathHarness();
        try
        {
            await harness.StartPathAsync(options ?? new LocalPathOptions());
            return harness;
        }
        catch
        {
            await harness.DisposeAsync();
            throw;
        }
    }

    private async Task StartPathAsync(LocalPathOptions options)
    {
        using var pki = new TestPki();
        using var otherPki = new TestPki("Some other CA");

        var containerService = await StartAsync(ContainerServiceApp.Build(
        [
            "--urls=http://127.0.0.1:0",
            $"--POD_NAME={PodName}",
            "--Logging:LogLevel:Default=Warning",
        ]));

        var serverPki = options.AgcCertificateFromUntrustedCa ? otherPki : pki;
        var clientPki = options.ClientCertificateFromUntrustedCa ? otherPki : pki;
        var certificates = options.CertificateDirectory is { } directory
            ? PathCertificates.Load(directory)
            : new PathCertificates(
                serverPki.IssueServer(options.AgcCertificateName ?? Hostname),
                pki.CaPem,
                clientPki.IssueClientPem("external-service"),
                otherPki.IssueClientPem("rogue-external-service"));
        using var clientCa = X509Certificate2.CreateFromPem(certificates.CaPem);
        var trusted = clientCa.RawData;
        async Task<int> StartGatewayAsync(int pattern, X509Certificate2 serverCertificate)
        {
            var gateway = await FakeOriginGateway.StartAsync(
                pattern,
                containerService,
                HostnameOf(pattern),
                serverCertificate,
                X509CertificateLoader.LoadCertificate(trusted),
                options.ForwardedForFromGateway,
                options.PatternHeaderFromGateway,
                options.GatewayRefusesClientCertificatesWithHttp400);
            _servers.Add(gateway);
            return gateway.Port;
        }

        AgcPort = await StartGatewayAsync(1, certificates.Server);
        List<string> furtherSettings = [];
        foreach (var pattern in options.FurtherPatterns)
        {
            var port = _furtherPorts[pattern] = await StartGatewayAsync(
                pattern,
                certificates.OriginServers.TryGetValue(pattern, out var supplied)
                    ? supplied
                    : serverPki.IssueServer(HostnameOf(pattern)));
            furtherSettings.Add($"--Pattern{pattern}:Address=https://127.0.0.1:{port}");
            furtherSettings.Add($"--Pattern{pattern}:Hostname={HostnameOf(pattern)}");
        }
        if (options.AgcCloses is { } when)
        {
            var closing = ClosingTarget.Start(certificates.Server, when);
            _servers.Add(closing);
            AgcPort = closing.Port;
        }

        var externalService = await StartAsync(ExternalServiceApp.Build(
        [
            "--urls=http://127.0.0.1:0",
            $"--Agc:Address={TargetAddress(options)}",
            $"--Agc:Hostname={Hostname}",
            $"--Agc:ClientCertificatePem={certificates.ClientPem}",
            $"--Agc:RogueClientCertificatePem={certificates.RogueClientPem}",
            $"--Agc:TimeoutSeconds={(options.AgcNeverAnswers ? 2 : 20)}",
            $"--Agc:CaCertificatePem={certificates.CaPem}",
            $"--Edge:FrontEndSuppliesClientAddress={options.FrontEndSuppliesClientAddress}",
            "--Logging:LogLevel:Default=Warning",
            .. furtherSettings,
            .. options.ExtraSettings,
        ]));

        Browser = CreateBrowser(externalService);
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
            // A browser may put more than ASCII in a header value.
            RequestHeaderEncodingSelector = (_, _) => Encoding.UTF8,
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

/// <summary>What the two ends of the connection between external-service and AGC are given.</summary>
internal sealed record PathCertificates(X509Certificate2 Server, string CaPem, string ClientPem, string RogueClientPem)
{
    /// <summary>The files as scripts/new-certificates.ps1 names them.</summary>
    public static PathCertificates Load(string directory)
    {
        string Read(string name) => File.ReadAllText(Path.Combine(directory, name));

        using var server = X509Certificate2.CreateFromPem(Read("server.crt"), Read("server.key"));
        return new PathCertificates(
            // Windows TLS cannot use a key loaded straight from PEM, so round-trip through PKCS#12.
            X509CertificateLoader.LoadPkcs12(server.Export(X509ContentType.Pkcs12), null),
            Read("ca.crt"),
            Read("client.pem"),
            Read("rogue-client.pem"))
        {
            OriginServers = new[] { 2, 3 }.ToDictionary(
                pattern => pattern,
                pattern => X509CertificateLoader.LoadPkcs12FromFile(
                    Path.Combine(directory, $"pattern-{pattern}-origin.pfx"),
                    Read($"pattern-{pattern}-origin.pfx.password"))),
        };
    }

    /// <summary>The certificates of the further patterns' origin gateways, where the set has its own.</summary>
    public IReadOnlyDictionary<int, X509Certificate2> OriginServers { get; init; } =
        new Dictionary<int, X509Certificate2>();
}

public sealed record LocalPathOptions
{
    /// <summary>The ingress patterns that have a configured target besides pattern 1.</summary>
    public int[] FurtherPatterns { get; init; } = [2, 3];

    /// <summary>More command-line settings for external-service.</summary>
    public string[] ExtraSettings { get; init; } = [];

    /// <summary>Replaces the pattern header a fake origin gateway sets. Empty removes the header.</summary>
    public string? PatternHeaderFromGateway { get; init; }

    /// <summary>Uses certificates from this directory instead of ones issued for the run.</summary>
    public string? CertificateDirectory { get; init; }

    public bool FrontEndSuppliesClientAddress { get; init; }
    public bool AgcCertificateFromUntrustedCa { get; init; }
    public string? AgcCertificateName { get; init; }
    public bool ClientCertificateFromUntrustedCa { get; init; }

    /// <summary>Replaces the X-Forwarded-For chain a fake origin gateway forwards. Empty removes the header.</summary>
    public string? ForwardedForFromGateway { get; init; }

    public bool GatewayRefusesClientCertificatesWithHttp400 { get; init; }
    public bool AgcNeverAnswers { get; init; }

    /// <summary>The target is not the fake AGC but one that ends every connection without a word.</summary>
    public TargetCloses? AgcCloses { get; init; }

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
