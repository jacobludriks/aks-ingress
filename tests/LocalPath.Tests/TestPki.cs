using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;

namespace LocalPath.Tests;

/// <summary>A private CA generated for one test run. Nothing is written to a certificate store.</summary>
public sealed class TestPki : IDisposable
{
    private const string ServerAuth = "1.3.6.1.5.5.7.3.1";
    private const string ClientAuth = "1.3.6.1.5.5.7.3.2";

    private readonly X509Certificate2 _ca;

    public TestPki(string name = "PoC test CA")
    {
        using var key = RSA.Create(2048);
        var request = Request(name, key);
        request.CertificateExtensions.Add(new X509BasicConstraintsExtension(true, false, 0, true));
        request.CertificateExtensions.Add(new X509KeyUsageExtension(X509KeyUsageFlags.KeyCertSign, true));
        request.CertificateExtensions.Add(new X509SubjectKeyIdentifierExtension(request.PublicKey, false));
        _ca = request.CreateSelfSigned(DateTimeOffset.UtcNow.AddDays(-1), DateTimeOffset.UtcNow.AddDays(2));
    }

    public string CaPem => _ca.ExportCertificatePem();

    public X509Certificate2 CaCertificate => X509CertificateLoader.LoadCertificate(_ca.RawData);

    public X509Certificate2 IssueServer(string hostname)
    {
        var (certificate, key) = Issue(hostname, ServerAuth, hostname);
        using (certificate)
        using (key)
        using (var withKey = certificate.CopyWithPrivateKey(key))
        {
            // Windows TLS cannot use an in-memory key, so round-trip through PKCS#12.
            return X509CertificateLoader.LoadPkcs12(withKey.Export(X509ContentType.Pkcs12), null);
        }
    }

    /// <summary>A client certificate and its private key in one PEM document.</summary>
    public string IssueClientPem(string name)
    {
        var (certificate, key) = Issue(name, ClientAuth, null);
        using (certificate)
        using (key)
        {
            return certificate.ExportCertificatePem() + "\n" + key.ExportPkcs8PrivateKeyPem();
        }
    }

    private (X509Certificate2, RSA) Issue(string name, string usage, string? dnsName)
    {
        var key = RSA.Create(2048);
        var request = Request(name, key);
        request.CertificateExtensions.Add(new X509BasicConstraintsExtension(false, false, 0, true));
        request.CertificateExtensions.Add(new X509EnhancedKeyUsageExtension([new Oid(usage)], false));
        request.CertificateExtensions.Add(
            X509AuthorityKeyIdentifierExtension.CreateFromCertificate(_ca, true, false));
        if (dnsName is not null)
        {
            var names = new SubjectAlternativeNameBuilder();
            names.AddDnsName(dnsName);
            request.CertificateExtensions.Add(names.Build());
        }

        var certificate = request.Create(
            _ca, _ca.NotBefore, _ca.NotAfter, RandomNumberGenerator.GetBytes(16));
        return (certificate, key);
    }

    private static CertificateRequest Request(string name, RSA key) =>
        new($"CN={name}", key, HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1);

    public void Dispose() => _ca.Dispose();
}
