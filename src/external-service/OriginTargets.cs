using System.Security.Cryptography.X509Certificates;

namespace ExternalService;

/// <summary>The origin gateway of one ingress pattern, as external-service is configured to call it.</summary>
/// <param name="Address">Where to connect, for example the AGC-generated FQDN.</param>
/// <param name="Hostname">The name sent as SNI and <c>Host</c>, and expected in the origin gateway's certificate.</param>
internal sealed record OriginTarget(Uri Address, string Hostname);

/// <summary>
/// The only origin gateways external-service calls, at most one per ingress pattern, and the
/// certificates it uses with all of them.
/// </summary>
/// <param name="Targets">Pattern 1 is always there; the others only when configured.</param>
/// <param name="ClientCertificate">Signed by the private CA, which the origin gateways trust.</param>
/// <param name="RogueClientCertificate">Signed by another CA, for the test mode they must reject.</param>
/// <param name="CaCertificate">The private CA, the only issuer trusted for their certificates.</param>
/// <param name="Timeout">How long one call may take before it is reported as failed.</param>
internal sealed record OriginTargets(
    IReadOnlyDictionary<IngressPattern, OriginTarget> Targets,
    X509Certificate2 ClientCertificate,
    X509Certificate2 RogueClientCertificate,
    X509Certificate2 CaCertificate,
    TimeSpan Timeout)
{
    /// <summary>The section of pattern 1's address and hostname.</summary>
    private const string Pattern1Section = "Agc";

    /// <summary>
    /// The section of the certificates and the timeout, which serve every origin gateway. It is pattern
    /// 1's section only because deployments have set them there since that was the one pattern.
    /// </summary>
    private const string SharedSection = Pattern1Section;

    /// <summary>
    /// Pattern 1's target is required. Every other pattern has an optional section of its own, such as
    /// <c>Pattern2</c>, holding only its address and hostname.
    /// </summary>
    public static OriginTargets From(IConfiguration configuration)
    {
        var targets = new Dictionary<IngressPattern, OriginTarget>
        {
            [IngressPattern.Agc] = Target(configuration.GetSection(Pattern1Section)),
        };
        foreach (var pattern in new[] { IngressPattern.ApplicationGateway, IngressPattern.ApiManagement })
        {
            var section = configuration.GetSection($"Pattern{(int)pattern}");
            if (section["Address"] is { Length: > 0 } || section["Hostname"] is { Length: > 0 })
            {
                targets[pattern] = Target(section);
            }
        }

        var shared = configuration.GetSection(SharedSection);
        return new OriginTargets(
            targets,
            LoadWithKey(Required(shared, "ClientCertificatePem")),
            LoadWithKey(Required(shared, "RogueClientCertificatePem")),
            X509Certificate2.CreateFromPem(Required(shared, "CaCertificatePem")),
            TimeSpan.FromSeconds(shared.GetValue("TimeoutSeconds", 20)));
    }

    private static OriginTarget Target(IConfigurationSection section)
    {
        var address = new Uri(Required(section, "Address"), UriKind.Absolute);
        if (address.Scheme != Uri.UriSchemeHttps)
        {
            throw new InvalidOperationException($"Setting {section.Path}:Address must be an https URL.");
        }

        return new OriginTarget(address, Required(section, "Hostname"));
    }

    private static string Required(IConfigurationSection section, string key) => section[key] is { Length: > 0 } value
        ? value
        : throw new InvalidOperationException($"Setting {section.Path}:{key} is required.");

    private static X509Certificate2 LoadWithKey(string pem)
    {
        using var certificate = X509Certificate2.CreateFromPem(pem, pem);

        // Windows TLS cannot use a key loaded straight from PEM, so round-trip through PKCS#12.
        return X509CertificateLoader.LoadPkcs12(certificate.Export(X509ContentType.Pkcs12), null);
    }
}
