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

    private const string BehindApplicationGateway =
        "The pod sees the Istio ingress gateway's mesh identity, not external-service's client certificate. "
        + "That certificate is verified by Application Gateway and terminates there.";

    /// <summary>What connected to the pod, and where the edge's client certificate ended.</summary>
    public static string IdentityNote(IngressPattern pattern) => pattern switch
    {
        IngressPattern.Agc =>
            "The pod sees AGC's mesh identity, not external-service's client certificate. "
            + "That certificate is verified by AGC and terminates there.",
        IngressPattern.ApplicationGateway =>
            BehindApplicationGateway
            + " Application Gateway presents no client certificate to the Istio ingress gateway, which "
            + "admits it by its source address.",
        IngressPattern.ApiManagement =>
            BehindApplicationGateway
            + " API Management presents a client certificate of its own to the Istio ingress gateway.",
        _ =>
            "The ingress pattern was not identified, so what connected to the pod is not known. It was not "
            + "external-service's client certificate, which terminates before the pod.",
    };

    public static string NameOf(IngressPattern pattern) => pattern switch
    {
        IngressPattern.Agc => "Pattern 1: Application Gateway for Containers",
        IngressPattern.ApplicationGateway => "Pattern 2: Application Gateway and Istio ingress gateway",
        IngressPattern.ApiManagement => "Pattern 3: Application Gateway, API Management and Istio ingress gateway",
        _ => "Not identified",
    };
}
