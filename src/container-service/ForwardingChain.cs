using Microsoft.Extensions.Primitives;

namespace ContainerService;

internal sealed record Hop(string Address, string Label);

/// <summary>
/// The route according to X-Forwarded-For. Each proxy appends on the right, so labels are assigned from
/// the right: only the entries added by AGC and external-service can be relied on.
/// </summary>
internal static class ForwardingChain
{
    private static readonly string[] LabelsFromRight =
    [
        "external-service outbound address (appended by AGC)",
        "End user (appended by external-service)",
    ];

    private const string Untrusted = "Untrusted: supplied by the client";

    public static IReadOnlyList<Hop> Parse(StringValues forwardedFor)
    {
        var entries = forwardedFor
            .SelectMany(line => (line ?? "").Split(',', StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries))
            .ToArray();

        return entries
            .Select((address, index) =>
            {
                var fromRight = entries.Length - 1 - index;
                return new Hop(address, fromRight < LabelsFromRight.Length ? LabelsFromRight[fromRight] : Untrusted);
            })
            .ToList();
    }
}
