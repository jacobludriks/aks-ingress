namespace ExternalService;

/// <summary>An ingress pattern, by its number.</summary>
internal enum IngressPattern
{
    Agc = 1,
    ApplicationGateway = 2,
    ApiManagement = 3,
}

/// <summary>
/// The pattern the caller chose with the <c>ingress-pattern</c> query parameter. Like the test mode,
/// the parameter is meant for external-service and is not passed on.
/// </summary>
internal sealed record IngressPatternChoice(IngressPattern Pattern, QueryString RemainingQuery)
{
    public const string Parameter = "ingress-pattern";

    public const IngressPattern Default = IngressPattern.Agc;

    public static string NumberOf(IngressPattern pattern) => ((int)pattern).ToString();

    public static string LabelOf(IngressPattern pattern) => pattern switch
    {
        IngressPattern.Agc => "Pattern 1: AGC",
        IngressPattern.ApplicationGateway => "Pattern 2: Application Gateway",
        IngressPattern.ApiManagement => "Pattern 3: Application Gateway and API Management",
        _ => throw new ArgumentOutOfRangeException(nameof(pattern), pattern, "This ingress pattern has no label."),
    };

    /// <summary>What to tell a caller whose choice names no pattern.</summary>
    public static string Usage { get; } =
        $"Give {Parameter} once, as one of: {string.Join(", ", Enum.GetValues<IngressPattern>().Select(NumberOf))}.";

    /// <summary>Null when the parameter is repeated or names no pattern.</summary>
    public static IngressPatternChoice? From(QueryString query)
    {
        var (values, remaining) = QueryChoice.Take(query, Parameter);
        if (values.Count == 0)
        {
            return new(Default, remaining);
        }

        if (values is not [var value])
        {
            return null;
        }

        foreach (var pattern in Enum.GetValues<IngressPattern>())
        {
            if (value == NumberOf(pattern))
            {
                return new(pattern, remaining);
            }
        }

        return null;
    }
}
