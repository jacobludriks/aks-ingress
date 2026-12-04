namespace ExternalService;

/// <summary>The test mode: which client certificate external-service connects to an origin gateway with.</summary>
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
        var (values, remaining) = QueryChoice.Take(query, Parameter);
        if (values.Count == 0)
        {
            return new(ClientCertificateMode.Valid, remaining.ToUriComponent());
        }

        if (values is not [var value])
        {
            return null;
        }

        foreach (var mode in Enum.GetValues<ClientCertificateMode>())
        {
            if (value == NameOf(mode))
            {
                return new(mode, remaining.ToUriComponent());
            }
        }

        return null;
    }
}
