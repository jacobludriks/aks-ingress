using Microsoft.Extensions.Primitives;

namespace ContainerService;

internal sealed record Hop(string Address, string Label);

/// <summary>
/// The route according to X-Forwarded-For. Each proxy appends on the right, so labels are assigned from
/// the right: only the entries added by external-service and the ingress pattern can be relied on. How
/// many those are, and who appended them, depends on the pattern.
/// </summary>
internal static class ForwardingChain
{
    private const string EndUser = "End user (appended by external-service)";
    private const string Untrusted = "Untrusted: supplied by the client";

    private static readonly string[] ThroughAgc =
    [
        "external-service outbound address (appended by AGC)",
        EndUser,
    ];

    // Both chains are as observed in Azure on 2026-12-04. Application Gateway appends its caller with
    // the port; API Management appends the address it was called from twice.
    private const string OutboundViaApplicationGateway =
        "external-service outbound address (appended by Application Gateway)";

    private static readonly string[] ThroughApplicationGateway =
    [
        "Application Gateway address (appended by the Istio ingress gateway)",
        OutboundViaApplicationGateway,
        EndUser,
    ];

    private static readonly string[] ThroughApiManagement =
    [
        "API Management address (appended by the Istio ingress gateway)",
        "Application Gateway address (appended a second time by API Management)",
        "Application Gateway address (appended by API Management)",
        OutboundViaApplicationGateway,
        EndUser,
    ];

    public static IReadOnlyList<Hop> Parse(StringValues forwardedFor, IngressPattern pattern)
    {
        var labelsFromRight = pattern switch
        {
            IngressPattern.Agc => ThroughAgc,
            IngressPattern.ApplicationGateway => ThroughApplicationGateway,
            IngressPattern.ApiManagement => ThroughApiManagement,
            _ => null,
        };

        var entries = forwardedFor
            .SelectMany(line => (line ?? "").Split(',', StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries))
            .ToArray();

        return entries
            .Select((address, index) =>
            {
                var fromRight = entries.Length - 1 - index;
                var label = labelsFromRight is null ? "Unlabelled: ingress pattern not identified"
                    : fromRight < labelsFromRight.Length ? labelsFromRight[fromRight]
                    : Untrusted;
                return new Hop(address, label);
            })
            .ToList();
    }
}
