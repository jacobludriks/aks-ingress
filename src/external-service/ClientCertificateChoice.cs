namespace ExternalService;

/// <summary>The test mode: which client certificate external-service connects to AGC with.</summary>
internal enum ClientCertificateMode
{
    Valid,
    None,
    Rogue,
}

/// <summary>
/// The mode the caller chose with the <c>client-certificate</c> query parameter. The parameter is
/// meant for external-service, so it is taken out of the query that goes to the target.
/// </summary>
internal sealed record ClientCertificateChoice(ClientCertificateMode Mode, string ForwardedQuery)
{
    public const string Parameter = "client-certificate";

    public static string NameOf(ClientCertificateMode mode) => mode.ToString().ToLowerInvariant();

    public static string LabelOf(ClientCertificateMode mode) => mode switch
    {
        ClientCertificateMode.Valid => "Valid certificate",
        ClientCertificateMode.None => "No certificate",
        _ => "Rogue-CA certificate",
    };

    /// <summary>What to tell a caller whose choice names no mode.</summary>
    public static string Usage { get; } =
        $"Give {Parameter} once, as one of: {string.Join(", ", Enum.GetValues<ClientCertificateMode>().Select(NameOf))}.";

    /// <summary>Null when the parameter is repeated or names no mode.</summary>
    public static ClientCertificateChoice? From(QueryString query)
    {
        var segments = query.HasValue ? query.Value![1..].Split('&') : [];
        var forwarded = segments.Where(segment => !IsParameter(segment)).ToList();
        if (forwarded.Count == segments.Length)
        {
            return new(ClientCertificateMode.Valid, query.ToUriComponent());
        }

        if (segments.Where(IsParameter).ToList() is not [var chosen])
        {
            return null;
        }

        var value = Decode(chosen[(chosen.IndexOf('=') + 1)..]);
        foreach (var mode in Enum.GetValues<ClientCertificateMode>())
        {
            if (value == NameOf(mode))
            {
                return new(mode, forwarded.Count == 0 ? "" : "?" + string.Join('&', forwarded));
            }
        }

        return null;
    }

    private static bool IsParameter(string segment) =>
        Decode(segment.Split('=')[0]).Equals(Parameter, StringComparison.OrdinalIgnoreCase);

    private static string Decode(string value) => Uri.UnescapeDataString(value.Replace('+', ' '));
}
