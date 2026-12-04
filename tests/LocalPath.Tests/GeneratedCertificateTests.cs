using System.Diagnostics;
using System.Net;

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

    public string Directory { get; } =
        Path.Combine(Path.GetTempPath(), "aks-ingress-poc-certs-" + Guid.NewGuid().ToString("N"));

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
