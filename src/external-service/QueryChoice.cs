namespace ExternalService;

/// <summary>Reads a query parameter that is meant for external-service itself.</summary>
internal static class QueryChoice
{
    /// <summary>
    /// The decoded value of every occurrence of the parameter, and the query without them. What remains
    /// stays exactly as the caller wrote it.
    /// </summary>
    public static (IReadOnlyList<string> Values, QueryString Remaining) Take(QueryString query, string parameter)
    {
        bool IsParameter(string segment) =>
            Decode(segment.Split('=')[0]).Equals(parameter, StringComparison.OrdinalIgnoreCase);

        var segments = query.HasValue ? query.Value![1..].Split('&') : [];
        var chosen = segments.Where(IsParameter).ToList();
        if (chosen.Count == 0)
        {
            return ([], query);
        }

        var others = segments.Where(segment => !IsParameter(segment)).ToList();
        return (
            chosen.Select(segment => Decode(segment[(segment.IndexOf('=') + 1)..])).ToList(),
            others.Count == 0 ? QueryString.Empty : new QueryString("?" + string.Join('&', others)));
    }

    private static string Decode(string value) => Uri.UnescapeDataString(value.Replace('+', ' '));
}
