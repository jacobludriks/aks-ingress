using System.Net;
using System.Text;

namespace ExternalService;

/// <summary>What external-service sent, beside what came back through AGC.</summary>
internal static class ResultPage
{
    public static string Render(AgcExchange exchange, string forwardedQuery)
    {
        var html = new StringBuilder();
        html.Append("<!DOCTYPE html><html lang=\"en\"><head><meta charset=\"utf-8\"><title>external-service</title>");
        html.Append("<style>main{display:grid;grid-template-columns:1fr 1fr;gap:1rem}td{vertical-align:top;word-break:break-all}");
        html.Append("nav a{margin-right:1rem}a[aria-current]{font-weight:bold}");
        html.Append("iframe{width:100%;height:80vh}</style></head><body><h1>external-service</h1>");
        AppendModes(html, exchange.Mode, forwardedQuery);
        html.Append("<main>");

        html.Append("<section><h2>Sent by external-service</h2>");
        html.Append($"<p id=\"sent-request\">{Encode(exchange.Sent.RequestLine)}</p>");
        html.Append("<table id=\"sent-headers\"><thead><tr><th>Header</th><th>Value</th></tr></thead><tbody>");
        foreach (var (name, value) in exchange.Sent.Headers)
        {
            html.Append($"<tr><td>{Encode(name)}</td><td>{Encode(value)}</td></tr>");
        }

        html.Append("</tbody></table></section>");

        html.Append("<section><h2>Returned through AGC</h2>");
        if (exchange.Response is { } response)
        {
            html.Append("<p id=\"outcome\" data-outcome=\"http\">");
            html.Append($"HTTP status <span id=\"agc-status\">{(int)response.Status}</span></p>");
            // The returned page is shown in a sandboxed frame so nothing in it runs as external-service.
            html.Append($"<iframe id=\"received\" sandbox title=\"Returned through AGC\" srcdoc=\"{Encode(response.Body)}\"></iframe>");
        }
        else if (exchange.Failure is { } failure)
        {
            var (outcome, summary) = Explain(failure.Kind);
            html.Append($"<p id=\"outcome\" data-outcome=\"{outcome}\"><strong>{Encode(summary)}</strong></p>");
            html.Append($"<p id=\"agc-failure\">No response from the target: {Encode(failure.Detail)}</p>");
        }

        html.Append("</section></main></body></html>");
        return html.ToString();
    }

    private static void AppendModes(StringBuilder html, ClientCertificateMode current, string forwardedQuery)
    {
        html.Append($"<p>Client certificate: <span id=\"client-certificate-mode\">{ClientCertificateChoice.NameOf(current)}</span></p>");
        html.Append("<nav id=\"modes\">");
        var rest = forwardedQuery.TrimStart('?');
        foreach (var mode in Enum.GetValues<ClientCertificateMode>())
        {
            // A link that is only a query stays on this path, whatever the path looks like.
            var link = $"?{ClientCertificateChoice.Parameter}={ClientCertificateChoice.NameOf(mode)}"
                + (rest.Length > 0 ? "&" + rest : "");
            var marker = mode == current ? " aria-current=\"page\"" : "";
            html.Append($"<a href=\"{Encode(link)}\"{marker}>{ClientCertificateChoice.LabelOf(mode)}</a>");
        }

        html.Append("</nav>");
    }

    private static (string Outcome, string Summary) Explain(AgcFailureKind kind) => kind switch
    {
        AgcFailureKind.Unreachable => (
            "unreachable",
            "Target unreachable: no TCP connection was made, so no certificate was judged."),
        AgcFailureKind.ServerCertificateRefused => (
            "server-certificate-refused",
            "external-service refused the target's server certificate and ended the connection."),
        AgcFailureKind.TlsFailure => (
            "tls-failure",
            "TLS failure: the target was reached, but TLS reported an error instead of an HTTP response. "
                + "A refused client certificate appears this way; the error below says what it was."),
        AgcFailureKind.ConnectionClosed => (
            "connection-closed",
            "Connection closed: the target was reached, but the connection ended without an HTTP response "
                + "or a TLS error, so this does not show why. A refused client certificate can end this way "
                + "when the close overtakes the refusal, and so can any other early close. Reload."),
        _ => (
            "no-response",
            "No usable response: the target was reached, but no complete HTTP response arrived."),
    };

    private static string Encode(string value) => WebUtility.HtmlEncode(value);
}
