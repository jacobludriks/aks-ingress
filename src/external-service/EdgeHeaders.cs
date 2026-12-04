using System.Net;
using Microsoft.Extensions.Primitives;

namespace ExternalService;

/// <summary>How the browser's connection reaches external-service.</summary>
/// <param name="FrontEndSuppliesClientAddress">
/// True behind App Service's front end, which has already appended the browser's address (possibly
/// with a port) to X-Forwarded-For and added headers of its own. False when browsers connect to
/// external-service directly.
/// </param>
internal sealed record EdgeOptions(bool FrontEndSuppliesClientAddress);

/// <summary>The request headers external-service sends to an origin gateway, as an edge provider would set them.</summary>
internal static class EdgeHeaders
{
    private const string ForwardedFor = "X-Forwarded-For";

    // These describe the browser's connection to external-service, not the one to the origin gateway. Accept-Encoding
    // is dropped too, so the returned page arrives uncompressed and can be shown.
    private static readonly string[] NotForwarded =
    [
        "Host", "Connection", "Keep-Alive", "Proxy-Authenticate", "Proxy-Authorization", "Proxy-Connection",
        "TE", "Trailer", "Transfer-Encoding", "Upgrade", "Expect", "Accept-Encoding",
    ];

    // What App Service's front end was seen to add to a request, and the client certificate it adds
    // when asked to. An edge provider would not receive these from a browser. X-Forwarded-For is
    // handled separately. The path behind the origin gateway sets its own X-Forwarded-Proto.
    private static readonly string[] AddedByFrontEnd =
    [
        "CLIENT-IP", "X-Client-IP", "X-Client-Port", "DISGUISED-HOST", "WAS-DEFAULT-HOSTNAME",
        "X-SITE-DEPLOYMENT-ID", "X-Original-URL", "X-WAWS-Unencoded-URL", "X-AppService-Proto",
        "X-Forwarded-Proto", "X-Forwarded-TlsVersion", "X-ARR-LOG-ID", "X-ARR-SSL", "X-ARR-ClientCert",
        "Max-Forwards",
    ];

    public static IReadOnlyList<KeyValuePair<string, string>> For(HttpContext context, EdgeOptions options)
    {
        var headers = new HeaderDictionary(
            context.Request.Headers.ToDictionary(header => header.Key, header => header.Value, StringComparer.OrdinalIgnoreCase));
        var platform = options.FrontEndSuppliesClientAddress ? AddedByFrontEnd : [];
        foreach (var name in NotForwarded.Concat(platform).Concat(Entries(headers["Connection"])).ToList())
        {
            headers.Remove(name);
        }

        var chain = Entries(headers[ForwardedFor]);
        var endUser = Plain(context.Connection.RemoteIpAddress!);
        if (options.FrontEndSuppliesClientAddress && chain is [.., var last] && IPEndPoint.TryParse(last, out var supplied))
        {
            // Replace the front end's hop with the bare address rather than adding it a second time.
            endUser = Plain(supplied.Address);
            chain.RemoveAt(chain.Count - 1);
        }

        chain.Add(endUser);
        headers[ForwardedFor] = string.Join(", ", chain);
        headers["True-Client-IP"] = endUser;

        return headers
            .SelectMany(header => header.Value, (header, value) => KeyValuePair.Create(header.Key, value ?? ""))
            .ToList();
    }

    /// <summary>The entries of a comma-separated header, across all its lines.</summary>
    private static List<string> Entries(StringValues header) => header
        .SelectMany(line => (line ?? "").Split(',', StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries))
        .ToList();

    private static string Plain(IPAddress address) =>
        (address.IsIPv4MappedToIPv6 ? address.MapToIPv4() : address).ToString();
}
