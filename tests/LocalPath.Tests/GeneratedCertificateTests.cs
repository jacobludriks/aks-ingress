using System.Diagnostics;
using System.Net;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;

namespace LocalPath.Tests;

/// <summary>The certificates the deployment script generates, used on the local path.</summary>
public sealed class GeneratedCertificateTests(GeneratedCertificates generated) : IClassFixture<GeneratedCertificates>
{
    [Fact]
    public async Task The_generated_certificates_carry_a_request_through_the_path()
    {
        await using var path = await LocalPathHarness.StartAsync(new() { CertificateDirectory = generated.Directory });

        var page = await path.BrowseAsync();

        // external-service has checked the server certificate's issuer and name, the target the client's.
        Assert.Equal(HttpStatusCode.OK, page.Status);
        Assert.Equal(LocalPathHarness.PodName, page.ReceivedText("pod-name"));
    }

    [Fact]
    public async Task The_generated_rogue_certificate_is_not_signed_by_the_private_CA()
    {
        await using var path = await LocalPathHarness.StartAsync(new()
        {
            CertificateDirectory = generated.Directory,
            GatewayRefusesClientCertificatesWithHttp400 = true,
        });

        var page = await path.BrowseAsync("/?client-certificate=rogue");

        Assert.Equal(HttpStatusCode.BadRequest, page.Status);
        Assert.Equal("Refused: CN=aks-ingress-poc rogue client", page.ReceivedHtml);
    }

    [Theory]
    [InlineData(2)]
    [InlineData(3)]
    public async Task The_generated_PFX_serves_the_patterns_origin_gateway(int pattern)
    {
        await using var path = await LocalPathHarness.StartAsync(new() { CertificateDirectory = generated.Directory });

        var page = await path.BrowseAsync($"/?ingress-pattern={pattern}");

        Assert.Equal(HttpStatusCode.OK, page.Status);
        Assert.Equal(LocalPathHarness.PodName, page.ReceivedText("pod-name"));
    }

    /// <summary>Application Gateway wants the listener certificate with its key and the chain up to the root.</summary>
    [Fact]
    public void The_generated_PFX_holds_one_key_and_the_chain_to_the_private_CA()
    {
        var chain = X509CertificateLoader.LoadPkcs12Collection(
            File.ReadAllBytes(generated.PathOf("pattern-2-origin.pfx")),
            File.ReadAllText(generated.PathOf("pattern-2-origin.pfx.password")));
        using var ca = X509Certificate2.CreateFromPem(File.ReadAllText(generated.PathOf("ca.crt")));

        Assert.Equal(2, chain.Count);
        var leaf = Assert.Single(chain, certificate => certificate.HasPrivateKey);
        Assert.True(leaf.MatchesHostname(LocalPathHarness.HostnameOf(2)));
        Assert.Contains(chain, certificate => certificate.RawData.SequenceEqual(ca.RawData));
    }

    [Fact]
    public void The_ingress_gateways_certificate_for_pattern_2_names_its_host_and_is_signed_by_the_private_CA()
    {
        // Loading both fails unless the key belongs to the certificate.
        using var server = X509Certificate2.CreateFromPem(
            File.ReadAllText(generated.PathOf("pattern-2-ingress.crt")),
            File.ReadAllText(generated.PathOf("pattern-2-ingress.key")));
        using var ca = X509Certificate2.CreateFromPem(File.ReadAllText(generated.PathOf("ca.crt")));
        using var chain = new X509Chain();
        chain.ChainPolicy.TrustMode = X509ChainTrustMode.CustomRootTrust;
        chain.ChainPolicy.CustomTrustStore.Add(ca);
        chain.ChainPolicy.RevocationMode = X509RevocationMode.NoCheck;
        chain.ChainPolicy.ApplicationPolicy.Add(new Oid("1.3.6.1.5.5.7.3.1"));

        Assert.True(chain.Build(server));
        Assert.True(server.MatchesHostname(GeneratedCertificates.IngressHostname));
    }

    /// <summary>
    /// API Management is given only the thumbprint of the issuer, so what the ingress gateway serves has to
    /// bring the issuer along: the server certificate first, then the private CA.
    /// </summary>
    [Fact]
    public void The_ingress_gateways_certificate_for_pattern_3_comes_with_the_private_CA()
    {
        var chain = new X509Certificate2Collection();
        chain.ImportFromPemFile(generated.PathOf("pattern-3-ingress.crt"));
        using var ca = X509Certificate2.CreateFromPem(File.ReadAllText(generated.PathOf("ca.crt")));
        // Loading both fails unless the key belongs to the first certificate.
        using var server = X509Certificate2.CreateFromPem(
            File.ReadAllText(generated.PathOf("pattern-3-ingress.crt")),
            File.ReadAllText(generated.PathOf("pattern-3-ingress.key")));

        Assert.Equal(2, chain.Count);
        Assert.Equal(ca.RawData, chain[1].RawData);
        Assert.True(server.MatchesHostname(GeneratedCertificates.Pattern3IngressHostname));
        // API Management also compares the subject's common name.
        Assert.Equal(
            GeneratedCertificates.Pattern3IngressHostname,
            server.GetNameInfo(X509NameType.SimpleName, forIssuer: false));
        Assert.True(IsSignedBy(server, ca, "1.3.6.1.5.5.7.3.1"));
    }

    /// <summary>
    /// The ingress gateway admits a client certificate to pattern 3 by the name in it, so API Management's
    /// carries that name and external-service's, signed by the same CA, does not.
    /// </summary>
    [Fact]
    public void Only_API_Managements_client_certificate_carries_the_name_pattern_3_requires()
    {
        var password = File.ReadAllText(generated.PathOf("apim-client.pfx.password"));
        var uploaded = X509CertificateLoader.LoadPkcs12Collection(
            File.ReadAllBytes(generated.PathOf("apim-client.pfx")), password);
        var pem = File.ReadAllText(generated.PathOf("apim-client.pem"));
        using var presented = X509Certificate2.CreateFromPem(pem, pem);
        var edge = File.ReadAllText(generated.PathOf("client.pem"));
        using var edgeCertificate = X509Certificate2.CreateFromPem(edge, edge);
        using var ca = X509Certificate2.CreateFromPem(File.ReadAllText(generated.PathOf("ca.crt")));

        var leaf = Assert.Single(uploaded, certificate => certificate.HasPrivateKey);
        Assert.Equal(presented.RawData, leaf.RawData);
        Assert.Equal([GeneratedCertificates.ApimClientName], DnsNames(leaf));
        Assert.Empty(DnsNames(edgeCertificate));
        Assert.True(IsSignedBy(leaf, ca, "1.3.6.1.5.5.7.3.2"));
    }

    private static string[] DnsNames(X509Certificate2 certificate) => certificate.Extensions
        .OfType<X509SubjectAlternativeNameExtension>()
        .SelectMany(extension => extension.EnumerateDnsNames())
        .ToArray();

    private static bool IsSignedBy(X509Certificate2 certificate, X509Certificate2 ca, string usage)
    {
        using var chain = new X509Chain();
        chain.ChainPolicy.TrustMode = X509ChainTrustMode.CustomRootTrust;
        chain.ChainPolicy.CustomTrustStore.Add(ca);
        chain.ChainPolicy.RevocationMode = X509RevocationMode.NoCheck;
        chain.ChainPolicy.ApplicationPolicy.Add(new Oid(usage));
        return chain.Build(certificate);
    }

    /// <summary>A set made before a pattern had certificates cannot be added to: its CA's key is gone.</summary>
    [Theory]
    [InlineData("pattern-2-*")]
    [InlineData("pattern-3-*")]
    [InlineData("apim-client*")]
    public void An_older_set_without_a_later_patterns_certificates_is_generated_afresh(string added)
    {
        using var own = new GeneratedCertificates();
        var before = File.ReadAllText(own.PathOf("ca.crt"));
        var files = Directory.GetFiles(own.Directory, added);
        Assert.NotEmpty(files);
        foreach (var file in files)
        {
            File.Delete(file);
        }

        own.Generate();

        Assert.NotEqual(before, File.ReadAllText(own.PathOf("ca.crt")));
        Assert.All(files, file => Assert.True(File.Exists(file)));
    }

    [Fact]
    public void Generating_again_keeps_the_certificates_that_are_there()
    {
        var before = File.ReadAllText(Path.Combine(generated.Directory, "ca.crt"));

        generated.Generate();

        Assert.Equal(before, File.ReadAllText(Path.Combine(generated.Directory, "ca.crt")));
    }

    [Fact]
    public void An_incomplete_set_is_generated_afresh()
    {
        using var own = new GeneratedCertificates();
        var before = File.ReadAllText(Path.Combine(own.Directory, "ca.crt"));
        File.Delete(Path.Combine(own.Directory, "server.key"));

        own.Generate();

        Assert.NotEqual(before, File.ReadAllText(Path.Combine(own.Directory, "ca.crt")));
        Assert.True(File.Exists(Path.Combine(own.Directory, "server.key")));
    }
}

/// <summary>Runs scripts/new-certificates.ps1 into a temporary directory.</summary>
public sealed class GeneratedCertificates : IDisposable
{
    public GeneratedCertificates() => Generate();

    /// <summary>The name of the ingress gateway's entry for pattern 2, behind its origin gateway.</summary>
    public const string IngressHostname = "ingress-2.poc.test";

    /// <summary>The name of the ingress gateway's entry for pattern 3, behind API Management.</summary>
    public const string Pattern3IngressHostname = "ingress-3.poc.test";

    /// <summary>The name the ingress gateway requires of API Management's client certificate.</summary>
    public const string ApimClientName = "apim-client.poc.test";

    public string Directory { get; } =
        Path.Combine(Path.GetTempPath(), "aks-ingress-poc-certs-" + Guid.NewGuid().ToString("N"));

    public string PathOf(string name) => Path.Combine(Directory, name);

    public void Generate()
    {
        var start = new ProcessStartInfo("powershell.exe")
        {
            RedirectStandardOutput = true,
            RedirectStandardError = true,
        };
        foreach (var argument in new[]
        {
            "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass",
            "-File", Path.Combine(RepositoryRoot(), "scripts", "new-certificates.ps1"),
            "-OutputDirectory", Directory, "-Hostname", LocalPathHarness.Hostname,
            "-Pattern2Hostname", LocalPathHarness.HostnameOf(2), "-Pattern2IngressHostname", IngressHostname,
            "-Pattern3Hostname", LocalPathHarness.HostnameOf(3), "-Pattern3IngressHostname", Pattern3IngressHostname,
            "-ApimClientName", ApimClientName,
        })
        {
            start.ArgumentList.Add(argument);
        }

        // A PowerShell 7 module path inherited from the test host would break Windows PowerShell.
        start.Environment.Remove("PSModulePath");

        using var process = Process.Start(start)!;
        var errors = process.StandardError.ReadToEndAsync();
        var output = process.StandardOutput.ReadToEnd();
        process.WaitForExit();
        Assert.True(process.ExitCode == 0, $"new-certificates.ps1 failed:\n{output}\n{errors.Result}");
    }

    private static string RepositoryRoot()
    {
        var directory = new DirectoryInfo(AppContext.BaseDirectory);
        while (directory is not null && !File.Exists(Path.Combine(directory.FullName, "aks-ingress.slnx")))
        {
            directory = directory.Parent;
        }

        return directory?.FullName ?? throw new InvalidOperationException("Repository root not found.");
    }

    public void Dispose()
    {
        if (System.IO.Directory.Exists(Directory))
        {
            System.IO.Directory.Delete(Directory, recursive: true);
        }
    }
}
