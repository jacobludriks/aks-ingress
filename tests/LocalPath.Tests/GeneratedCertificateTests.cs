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

    [Fact]
    public async Task The_generated_PFX_serves_pattern_2s_origin_gateway()
    {
        await using var path = await LocalPathHarness.StartAsync(new() { CertificateDirectory = generated.Directory });

        var page = await path.BrowseAsync("/?ingress-pattern=2");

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

    /// <summary>A set made before pattern 2 had certificates cannot be added to: its CA's key is gone.</summary>
    [Fact]
    public void An_older_set_without_pattern_2s_certificates_is_generated_afresh()
    {
        using var own = new GeneratedCertificates();
        var before = File.ReadAllText(own.PathOf("ca.crt"));
        foreach (var added in Directory.GetFiles(own.Directory, "pattern-2-*"))
        {
            File.Delete(added);
        }

        own.Generate();

        Assert.NotEqual(before, File.ReadAllText(own.PathOf("ca.crt")));
        Assert.True(File.Exists(own.PathOf("pattern-2-origin.pfx")));
        Assert.True(File.Exists(own.PathOf("pattern-2-ingress.key")));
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
