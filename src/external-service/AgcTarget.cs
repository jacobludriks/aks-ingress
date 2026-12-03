using System.Security.Cryptography.X509Certificates;

namespace ExternalService;

/// <summary>The one AGC frontend external-service calls, and the certificates for that connection.</summary>
/// <param name="Address">Where to connect, for example the AGC-generated FQDN.</param>
/// <param name="Hostname">The name sent as SNI and <c>Host</c>, and expected in AGC's certificate.</param>
/// <param name="ClientCertificate">Signed by the private CA, which AGC trusts.</param>
/// <param name="RogueClientCertificate">Signed by another CA, for the test mode AGC must reject.</param>
/// <param name="CaCertificate">The private CA, the only issuer trusted for AGC's certificate.</param>
/// <param name="Timeout">How long one call may take before it is reported as failed.</param>
internal sealed record AgcTarget(
    Uri Address,
    string Hostname,
    X509Certificate2 ClientCertificate,
    X509Certificate2 RogueClientCertificate,
    X509Certificate2 CaCertificate,
    TimeSpan Timeout)
{
    public static AgcTarget From(IConfiguration configuration)
    {
        string Required(string key) => configuration[key] is { Length: > 0 } value
            ? value
            : throw new InvalidOperationException($"Setting Agc:{key} is required.");

        var address = new Uri(Required("Address"), UriKind.Absolute);
        if (address.Scheme != Uri.UriSchemeHttps)
        {
            throw new InvalidOperationException("Setting Agc:Address must be an https URL.");
        }

        return new AgcTarget(
            address,
            Required("Hostname"),
            LoadWithKey(Required("ClientCertificatePem")),
            LoadWithKey(Required("RogueClientCertificatePem")),
            X509Certificate2.CreateFromPem(Required("CaCertificatePem")),
            TimeSpan.FromSeconds(configuration.GetValue("TimeoutSeconds", 20)));
    }

    private static X509Certificate2 LoadWithKey(string pem)
    {
        using var certificate = X509Certificate2.CreateFromPem(pem, pem);

        // Windows TLS cannot use a key loaded straight from PEM, so round-trip through PKCS#12.
        return X509CertificateLoader.LoadPkcs12(certificate.Export(X509ContentType.Pkcs12), null);
    }
}
