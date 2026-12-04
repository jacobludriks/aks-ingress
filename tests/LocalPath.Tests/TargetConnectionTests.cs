using System.Net;

namespace LocalPath.Tests;

public class TargetConnectionTests
{
    [Theory]
    [InlineData("//elsewhere.example/steal")]
    [InlineData("/@elsewhere.example/steal")]
    [InlineData("/?url=https://elsewhere.example/")]
    public async Task The_caller_cannot_change_which_target_is_called(string pathAndQuery)
    {
        await using var path = await LocalPathHarness.StartAsync();

        var page = await path.BrowseAsync(
            new Uri(path.ExternalServiceAddress, "/").AbsoluteUri.TrimEnd('/') + pathAndQuery,
            ("Host", "elsewhere.example"));

        Assert.Equal(HttpStatusCode.OK, page.Status);
        Assert.Equal(
            $"GET https://127.0.0.1:{path.AgcPort}{pathAndQuery}",
            page.External.GetElementById("sent-request")?.TextContent);
        Assert.Equal([LocalPathHarness.Hostname], page.ReceivedHeaders.Where(h => h.Name == "host").Select(h => h.Value));
    }

    [Fact]
    public async Task Headers_that_belong_to_the_browser_connection_are_not_forwarded()
    {
        await using var path = await LocalPathHarness.StartAsync();

        var page = await path.BrowseAsync(
            "/", ("Connection", "X-This-Hop-Only"), ("X-This-Hop-Only", "1"), ("Accept-Encoding", "gzip"));

        Assert.DoesNotContain(
            page.ReceivedHeaders,
            header => header.Name is "x-this-hop-only" or "accept-encoding" or "connection");
    }

    [Fact]
    public async Task A_header_value_beyond_ASCII_is_forwarded_as_the_browser_sent_it()
    {
        await using var path = await LocalPathHarness.StartAsync();

        var page = await path.BrowseAsync("/", ("X-Anything-Else", "Zürich 東京"));

        Assert.Equal(HttpStatusCode.OK, page.Status);
        Assert.Contains(("x-anything-else", "Zürich 東京"), page.SentHeaders);
        Assert.Contains(("x-anything-else", "Zürich 東京"), page.ReceivedHeaders);
    }

    [Theory]
    [MemberData(nameof(FailedHandshakes))]
    public async Task The_call_fails_unless_both_certificates_check_out(LocalPathOptions options, string outcome)
    {
        await using var path = await LocalPathHarness.StartAsync(options);

        var page = await path.BrowseAsync();

        Assert.Equal(HttpStatusCode.BadGateway, page.Status);
        Assert.Equal(outcome, page.Outcome);
        Assert.Null(page.External.QuerySelector("iframe#received"));
        Assert.StartsWith("No response from the target:", page.External.GetElementById("origin-failure")?.TextContent);
    }

    public static TheoryData<LocalPathOptions, string> FailedHandshakes => new()
    {
        // AGC's certificate must come from the private CA and name the configured hostname.
        { new LocalPathOptions { AgcCertificateFromUntrustedCa = true }, "server-certificate-refused" },
        { new LocalPathOptions { AgcCertificateName = "someone-else.poc.test" }, "server-certificate-refused" },
        // AGC must accept the client certificate external-service presents.
        { new LocalPathOptions { ClientCertificateFromUntrustedCa = true }, "tls-failure" },
    };
}
