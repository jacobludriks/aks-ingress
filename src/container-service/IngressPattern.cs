namespace ContainerService;

/// <summary>
/// The ingress pattern a request took, as told by the <c>X-Ingress-Pattern</c> header. The last
/// component in front of the pod must set it, replacing anything a caller sent: that is what keeps a
/// caller from choosing the labels.
/// </summary>
internal enum IngressPattern
{
    /// <summary>The header names no pattern.</summary>
    Unidentified = 0,
    Agc = 1,
    ApplicationGateway = 2,
    ApiManagement = 3,
}

internal static class IngressPatterns
{
    public const string Header = "X-Ingress-Pattern";

    public static IngressPattern From(IHeaderDictionary headers)
    {
        // Pattern 1 was deployed before there was such a header, and may still be running without it.
        if (!headers.TryGetValue(Header, out var value))
        {
            return IngressPattern.Agc;
        }

        return value.ToString() switch
        {
            "1" => IngressPattern.Agc,
            "2" => IngressPattern.ApplicationGateway,
            "3" => IngressPattern.ApiManagement,
            _ => IngressPattern.Unidentified,
        };
    }

    private const string EndUser = "End user (appended by external-service)";

    // The chains of patterns 2 and 3 are as observed in Azure on 2026-12-04. Application Gateway appends
    // its caller with the port; API Management appends the address it was called from twice.
    private const string OutboundViaApplicationGateway =
        "external-service outbound address (appended by Application Gateway)";

    private const string BehindApplicationGateway =
        "The pod sees the Istio ingress gateway's mesh identity, not external-service's client certificate. "
        + "That certificate is verified by Application Gateway and terminates there.";

    private static readonly IngressPatternFacts Agc = new(
        "Pattern 1: Application Gateway for Containers",
        "The pod sees AGC's mesh identity, not external-service's client certificate. "
        + "That certificate is verified by AGC and terminates there.",
        [
            "external-service outbound address (appended by AGC)",
            EndUser,
        ]);

    private static readonly IngressPatternFacts ApplicationGateway = new(
        "Pattern 2: Application Gateway and Istio ingress gateway",
        BehindApplicationGateway
        + " Application Gateway presents no client certificate to the Istio ingress gateway, which "
        + "admits it by its source address.",
        [
            "Application Gateway address (appended by the Istio ingress gateway)",
            OutboundViaApplicationGateway,
            EndUser,
        ]);

    private static readonly IngressPatternFacts ApiManagement = new(
        "Pattern 3: Application Gateway, API Management and Istio ingress gateway",
        BehindApplicationGateway
        + " API Management presents a client certificate of its own to the Istio ingress gateway.",
        [
            "API Management address (appended by the Istio ingress gateway)",
            "Application Gateway address (appended a second time by API Management)",
            "Application Gateway address (appended by API Management)",
            OutboundViaApplicationGateway,
            EndUser,
        ]);

    private static readonly IngressPatternFacts Unidentified = new(
        "Not identified",
        "The ingress pattern was not identified, so what connected to the pod is not known. It was not "
        + "external-service's client certificate, which terminates before the pod.",
        null);

    public static IngressPatternFacts FactsOf(IngressPattern pattern) => pattern switch
    {
        IngressPattern.Agc => Agc,
        IngressPattern.ApplicationGateway => ApplicationGateway,
        IngressPattern.ApiManagement => ApiManagement,
        IngressPattern.Unidentified => Unidentified,
        _ => throw new ArgumentOutOfRangeException(nameof(pattern), pattern, "Nothing is known of this ingress pattern."),
    };
}

/// <summary>What the pod can say about one ingress pattern.</summary>
/// <param name="Name">The pattern, as the page names it.</param>
/// <param name="IdentityNote">What connected to the pod, and where the edge's client certificate ended.</param>
/// <param name="HopLabelsFromRight">
/// Who appended the entries of <c>X-Forwarded-For</c> that can be relied on, rightmost first. Null
/// where the pattern is not identified, so no entry can be labelled.
/// </param>
internal sealed record IngressPatternFacts(
    string Name, string IdentityNote, IReadOnlyList<string>? HopLabelsFromRight);
