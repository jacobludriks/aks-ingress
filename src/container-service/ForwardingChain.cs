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
    private const string Untrusted = "Untrusted: supplied by the client";

    public static IReadOnlyList<Hop> Parse(StringValues forwardedFor, IngressPattern pattern)
    {
        var labelsFromRight = IngressPatterns.FactsOf(pattern).HopLabelsFromRight;

        var entries = forwardedFor
            .SelectMany(line => (line ?? "").Split(',', StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries))
            .ToArray();

        return entries
            .Select((address, index) =>
            {
                var fromRight = entries.Length - 1 - index;
                var label = labelsFromRight is null ? "Unlabelled: ingress pattern not identified"
                    : fromRight < labelsFromRight.Count ? labelsFromRight[fromRight]
                    : Untrusted;
                return new Hop(address, label);
            })
            .ToList();
    }
}
