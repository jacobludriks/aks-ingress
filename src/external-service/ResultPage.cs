using System.Net;
using System.Text;

namespace ExternalService;

/// <summary>What external-service sent, beside what came back through AGC.</summary>
internal static class ResultPage
{
    public static string Render(AgcExchange exchange)
    {
        var html = new StringBuilder();
        html.Append("<!DOCTYPE html><html lang=\"en\"><head><meta charset=\"utf-8\"><title>external-service</title>");
        html.Append("<style>main{display:grid;grid-template-columns:1fr 1fr;gap:1rem}td{vertical-align:top;word-break:break-all}");
        html.Append("iframe{width:100%;height:80vh}</style></head><body><h1>external-service</h1><main>");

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
            html.Append($"<p>HTTP status <span id=\"agc-status\">{(int)response.Status}</span></p>");
            // The returned page is shown in a sandboxed frame so nothing in it runs as external-service.
            html.Append($"<iframe id=\"received\" sandbox title=\"Returned through AGC\" srcdoc=\"{Encode(response.Body)}\"></iframe>");
        }
        else
        {
            html.Append($"<p id=\"agc-failure\">No response from the target: {Encode(exchange.Failure ?? "")}</p>");
        }

        html.Append("</section></main></body></html>");
        return html.ToString();
    }

    private static string Encode(string value) => WebUtility.HtmlEncode(value);
}
