using System.Net;
using System.Text;

namespace ContainerService;

/// <summary>The HTML page describing the client connection as this pod sees it.</summary>
internal static class ConnectionPage
{
    private const string NotReceived = "(not received)";

    public static string Render(HttpContext context, string podName)
    {
        var connection = context.Connection;
        var peer = new IPEndPoint(connection.RemoteIpAddress ?? IPAddress.None, connection.RemotePort);
        var headers = context.Request.Headers;

        var pattern = IngressPatterns.From(headers);

        var html = new StringBuilder();
        html.Append("<!DOCTYPE html><html lang=\"en\"><head><meta charset=\"utf-8\"><title>container-service</title></head><body>");
        html.Append("<h1>Client connection as seen by container-service</h1><dl>");
        Fact(html, "ingress-pattern", "Ingress pattern", IngressPatterns.FactsOf(pattern).Name);
        Fact(html, "pod-name", "Served by pod", podName);
        Fact(html, "tcp-peer", "TCP peer address", peer.ToString());
        Header(html, headers, "True-Client-IP");
        Header(html, headers, "X-Forwarded-Proto");
        Header(html, headers, "X-Request-Id");
        Header(html, headers, "X-Forwarded-Client-Cert");
        html.Append("</dl>");
        html.Append("<p id=\"identity-note\">");
        html.Append(Encode(IngressPatterns.FactsOf(pattern).IdentityNote));
        html.Append("</p>");

        html.Append("<h2>Route according to X-Forwarded-For</h2>");
        Chain(html, ForwardingChain.Parse(headers["X-Forwarded-For"], pattern));

        html.Append("<h2>All request headers</h2>");
        Table(html, "received-headers", "Header", "Value", headers
            .SelectMany(header => header.Value, (header, value) => (header.Key, value ?? "")));
        html.Append("</body></html>");
        return html.ToString();
    }

    private static void Chain(StringBuilder html, IReadOnlyList<Hop> hops)
    {
        if (hops.Count == 0)
        {
            html.Append("<p id=\"forwarded-for-empty\">No X-Forwarded-For entries were received.</p>");
            return;
        }

        Table(html, "forwarded-for", "Address", "Hop", hops.Select(hop => (hop.Address, hop.Label)));
    }

    private static void Header(StringBuilder html, IHeaderDictionary headers, string name) =>
        Fact(html, name.ToLowerInvariant(), name, headers.TryGetValue(name, out var value) ? value.ToString() : NotReceived);

    private static void Fact(StringBuilder html, string id, string name, string value) =>
        html.Append($"<dt>{Encode(name)}</dt><dd id=\"{id}\">{Encode(value)}</dd>");

    private static void Table(
        StringBuilder html, string id, string first, string second, IEnumerable<(string, string)> rows)
    {
        html.Append($"<table id=\"{id}\"><thead><tr><th>{first}</th><th>{second}</th></tr></thead><tbody>");
        foreach (var (left, right) in rows)
        {
            html.Append($"<tr><td>{Encode(left)}</td><td>{Encode(right)}</td></tr>");
        }

        html.Append("</tbody></table>");
    }

    private static string Encode(string value) => WebUtility.HtmlEncode(value);
}
