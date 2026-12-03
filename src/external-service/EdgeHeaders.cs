using System.Net;
using Microsoft.Extensions.Primitives;

namespace ExternalService;

/// <summary>How the browser's connection reaches external-service.</summary>
/// <param name="FrontEndSuppliesClientAddress">
/// True behind a front end such as App Service's, which has already appended the browser's address
/// (possibly with a port) to X-Forwarded-For. False when browsers connect to external-service directly.
/// </param>
internal sealed record EdgeOptions(bool FrontEndSuppliesClientAddress);

/// <summary>The request headers external-service sends to AGC, as an edge provider would set them.</summary>
internal static class EdgeHeaders
{
    private const string ForwardedFor = "X-Forwarded-For";

    // These describe the browser's connection to external-service, not the one to AGC. Accept-Encoding
    // is dropped too, so the returned page arrives uncompressed and can be shown.
    private static readonly string[] NotForwarded =
    [
        "Host", "Connection", "Keep-Alive", "Proxy-Authenticate", "Proxy-Authorization", "Proxy-Connection",
        "TE", "Trailer", "Transfer-Encoding", "Upgrade", "Expect", "Accept-Encoding",
    ];

    public static IReadOnlyList<KeyValuePair<string, string>> For(HttpContext context, EdgeOptions options)
    {
        var headers = new HeaderDictionary(
            context.Request.Headers.ToDictionary(header => header.Key, header => header.Value, StringComparer.OrdinalIgnoreCase));
        foreach (var name in NotForwarded.Concat(Entries(headers["Connection"])).ToList())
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
