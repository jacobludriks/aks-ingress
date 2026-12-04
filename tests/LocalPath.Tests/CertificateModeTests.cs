using System.Net;

namespace LocalPath.Tests;

/// <summary>The test modes: which client certificate external-service connects with, and what happened.</summary>
public class CertificateModeTests
{
    [Theory]
    [InlineData("/")]
    [InlineData("/?client-certificate=valid")]
    public async Task The_valid_certificate_gets_through_and_the_status_is_reported(string pathAndQuery)
    {
        await using var path = await LocalPathHarness.StartAsync();

        var page = await path.BrowseAsync(pathAndQuery);

        Assert.Equal(HttpStatusCode.OK, page.Status);
        Assert.Equal("valid", page.Mode);
        Assert.Equal("http", page.Outcome);
        Assert.Equal("200", page.ExternalText("origin-status"));
        Assert.Equal(LocalPathHarness.PodName, page.ReceivedText("pod-name"));
    }

    [Theory]
    [InlineData("none")]
    [InlineData("rogue")]
    public async Task A_certificate_refused_during_TLS_is_reported_as_a_TLS_failure(string mode)
    {
        await using var path = await LocalPathHarness.StartAsync();

        var page = await path.BrowseAsync($"/?client-certificate={mode}");

        Assert.Equal(HttpStatusCode.BadGateway, page.Status);
        Assert.Equal(mode, page.Mode);
        Assert.Equal("tls-failure", page.Outcome);
        Assert.Null(page.External.QuerySelector("iframe#received"));
    }

    // Real AGC refuses during TLS (above). A target that answers instead is still reported faithfully, and
    // its answer is how these tests see which certificate was offered.
    [Theory]
    [InlineData("none", "no client certificate")]
    [InlineData("rogue", "CN=rogue-external-service")]
    public async Task A_certificate_refused_with_an_HTTP_status_is_reported_with_that_status(string mode, string presented)
    {
        await using var path = await LocalPathHarness.StartAsync(new() { GatewayRefusesClientCertificatesWithHttp400 = true });

        var page = await path.BrowseAsync($"/?client-certificate={mode}");

        Assert.Equal(HttpStatusCode.BadRequest, page.Status);
        Assert.Equal("http", page.Outcome);
        Assert.Equal("400", page.ExternalText("origin-status"));
        // The rogue certificate really is offered, not silently left out.
        Assert.Equal($"Refused: {presented}", page.ReceivedHtml);
    }

    [Theory]
    [InlineData("valid", UnreachableTarget.ConnectionRefused)]
    [InlineData("none", UnreachableTarget.ConnectionRefused)]
    [InlineData("rogue", UnreachableTarget.ConnectionRefused)]
    [InlineData("none", UnreachableTarget.UnknownName)]
    public async Task An_unreachable_target_is_not_reported_as_a_rejection(string mode, UnreachableTarget target)
    {
        await using var path = await LocalPathHarness.StartAsync(new() { Unreachable = target });

        var page = await path.BrowseAsync($"/?client-certificate={mode}");

        Assert.Equal(HttpStatusCode.BadGateway, page.Status);
        Assert.Equal("unreachable", page.Outcome);
    }

    [Fact]
    public async Task A_target_that_connects_but_never_answers_is_not_reported_as_a_rejection()
    {
        await using var path = await LocalPathHarness.StartAsync(new() { AgcNeverAnswers = true });

        var page = await path.BrowseAsync("/?client-certificate=none");

        Assert.Equal("no-response", page.Outcome);
    }

    [Theory]
    [InlineData(TargetCloses.DuringTheHandshake)]
    [InlineData(TargetCloses.AfterTheRequest)]
    [InlineData(TargetCloses.WithAResetAfterTheRequest)]
    public async Task A_connection_closed_without_a_TLS_error_is_not_reported_as_a_rejection(TargetCloses when)
    {
        await using var path = await LocalPathHarness.StartAsync(new() { AgcCloses = when });

        var page = await path.BrowseAsync("/?client-certificate=none");

        Assert.Equal(HttpStatusCode.BadGateway, page.Status);
        Assert.Equal("connection-closed", page.Outcome);
    }

    [Fact]
    public async Task No_mode_reuses_what_another_mode_authenticated()
    {
        // This fake answers over HTTP, naming the certificate it was offered on each connection.
        await using var path = await LocalPathHarness.StartAsync(new() { GatewayRefusesClientCertificatesWithHttp400 = true });
        const string Accepted = "accepted";
        const string None = "Refused: no client certificate";
        const string Rogue = "Refused: CN=rogue-external-service";

        var seen = new List<string>();
        foreach (var mode in new[] { "valid", "none", "rogue", "none", "valid", "rogue", "valid", "none" })
        {
            var page = await path.BrowseAsync($"/?client-certificate={mode}");
            seen.Add(page.Status == HttpStatusCode.OK ? Accepted : page.ReceivedHtml);
        }

        Assert.Equal([Accepted, None, Rogue, None, Accepted, Rogue, Accepted, None], seen);
    }

    [Theory]
    [InlineData("valid")]
    [InlineData("none")]
    [InlineData("rogue")]
    public async Task Every_mode_calls_only_the_configured_target(string mode)
    {
        await using var path = await LocalPathHarness.StartAsync();

        var page = await path.BrowseAsync(
            new Uri(path.ExternalServiceAddress, "/").AbsoluteUri.TrimEnd('/')
                + $"//elsewhere.example/steal?client-certificate={mode}&url=https://elsewhere.example/",
            ("Host", "elsewhere.example"));

        Assert.Equal(
            $"GET https://127.0.0.1:{path.AgcPort}//elsewhere.example/steal?url=https://elsewhere.example/",
            page.ExternalText("sent-request"));
        Assert.Contains(("host", LocalPathHarness.Hostname), page.SentHeaders);
    }

    [Theory]
    [InlineData("/page?client-certificate=valid", "/page")]
    [InlineData("/page?a=1&client-certificate=valid&b=%20two", "/page?a=1&b=%20two")]
    public async Task The_mode_choice_is_not_passed_on_to_the_target(string browsed, string forwarded)
    {
        await using var path = await LocalPathHarness.StartAsync();

        var page = await path.BrowseAsync(browsed);

        Assert.Equal($"GET https://127.0.0.1:{path.AgcPort}{forwarded}", page.ExternalText("sent-request"));
    }

    [Theory]
    [InlineData("/?client-certificate=expired")]
    [InlineData("/?client-certificate=")]
    [InlineData("/?client-certificate=none&client-certificate=valid")]
    public async Task An_unclear_mode_choice_is_refused_rather_than_guessed(string pathAndQuery)
    {
        await using var path = await LocalPathHarness.StartAsync();

        var page = await path.BrowseAsync(pathAndQuery);

        Assert.Equal(HttpStatusCode.BadRequest, page.Status);
        Assert.Null(page.External.GetElementById("sent-request"));
    }

    [Fact]
    public async Task The_page_offers_all_three_modes_for_the_same_request()
    {
        await using var path = await LocalPathHarness.StartAsync();

        var page = await path.BrowseAsync(
            new Uri(path.ExternalServiceAddress, "/").AbsoluteUri.TrimEnd('/') + "//elsewhere.example?q=1&client-certificate=none");

        var links = page.External.QuerySelectorAll("#modes a").Select(a => a.GetAttribute("href")!).ToArray();
        // Query-only links, so choosing a mode cannot leave external-service.
        Assert.Equal(
            ["?client-certificate=valid&q=1", "?client-certificate=none&q=1", "?client-certificate=rogue&q=1"],
            links);
        Assert.Equal("No certificate", page.External.QuerySelector("#modes a[aria-current]")?.TextContent);
    }
}
