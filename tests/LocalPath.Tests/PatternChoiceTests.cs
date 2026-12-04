using System.Net;

namespace LocalPath.Tests;

/// <summary>The pattern choice beside the certificate test modes, and what is refused.</summary>
public class PatternChoiceTests
{
    /// <summary>
    /// Application Gateway, the origin gateway of patterns 2 and 3, completes the handshake and refuses
    /// with HTTP 400.
    /// </summary>
    [Theory]
    [InlineData(2, "none", "no client certificate")]
    [InlineData(2, "rogue", "CN=rogue-external-service")]
    [InlineData(3, "none", "no client certificate")]
    [InlineData(3, "rogue", "CN=rogue-external-service")]
    public async Task Application_Gateway_rejects_a_missing_or_rogue_certificate_with_HTTP_400(
        int pattern, string mode, string presented)
    {
        await using var path = await LocalPathHarness.StartAsync();

        var page = await path.BrowseAsync($"/?ingress-pattern={pattern}&client-certificate={mode}");

        Assert.Equal(HttpStatusCode.BadRequest, page.Status);
        Assert.Equal(mode, page.Mode);
        Assert.Equal("400", page.ExternalText("origin-status"));
        // The origin gateway's own answer: the request never reached container-service.
        Assert.Equal($"Refused: {presented}", page.ReceivedHtml);
        Assert.StartsWith($"GET https://127.0.0.1:{path.GatewayPort(pattern)}/", page.ExternalText("sent-request"));
    }

    [Theory]
    [InlineData("/")]
    [InlineData("/?client-certificate=valid")]
    public async Task Without_a_choice_pattern_1_is_used(string pathAndQuery)
    {
        await using var path = await LocalPathHarness.StartAsync();

        var page = await path.BrowseAsync(pathAndQuery);

        Assert.Equal("1", page.ExternalText("chosen-pattern"));
        Assert.StartsWith($"GET https://127.0.0.1:{path.AgcPort}/", page.ExternalText("sent-request"));
        Assert.Equal("Pattern 1: AGC", page.External.QuerySelector("#patterns a[aria-current]")?.TextContent);
    }

    [Fact]
    public async Task The_page_offers_every_pattern_for_the_same_request_and_mode()
    {
        await using var path = await LocalPathHarness.StartAsync();

        var page = await path.BrowseAsync("/page?q=1&client-certificate=none&ingress-pattern=2");

        Assert.Equal(
            [
                "?client-certificate=none&q=1",
                "?ingress-pattern=2&client-certificate=none&q=1",
                "?ingress-pattern=3&client-certificate=none&q=1",
            ],
            Links(page, "#patterns"));
        Assert.Equal(
            [
                "?ingress-pattern=2&client-certificate=valid&q=1",
                "?ingress-pattern=2&client-certificate=none&q=1",
                "?ingress-pattern=2&client-certificate=rogue&q=1",
            ],
            Links(page, "#modes"));
        Assert.Equal("Pattern 2: Application Gateway", page.External.QuerySelector("#patterns a[aria-current]")?.TextContent);
    }

    [Theory]
    [InlineData("/?ingress-pattern=4")]
    [InlineData("/?ingress-pattern=")]
    [InlineData("/?ingress-pattern=agc")]
    [InlineData("/?ingress-pattern=1&ingress-pattern=2")]
    public async Task An_unknown_or_repeated_pattern_is_refused_with_usage(string pathAndQuery)
    {
        await using var path = await LocalPathHarness.StartAsync();

        var page = await path.BrowseAsync(pathAndQuery);

        Assert.Equal(HttpStatusCode.BadRequest, page.Status);
        Assert.Equal("Give ingress-pattern once, as one of: 1, 2, 3.", page.Html);
    }

    [Theory]
    [InlineData(2)]
    [InlineData(3)]
    public async Task A_pattern_with_no_configured_target_is_refused(int pattern)
    {
        await using var path = await LocalPathHarness.StartAsync(new() { FurtherPatterns = [] });

        var page = await path.BrowseAsync($"/?ingress-pattern={pattern}");

        Assert.Equal(HttpStatusCode.BadRequest, page.Status);
        Assert.Equal($"Ingress pattern {pattern} has no configured target. Configured: 1.", page.Html);
    }

    /// <summary>The settings a deployment of pattern 1 alone gives external-service, or empty ones beside them.</summary>
    [Theory]
    [InlineData]
    [InlineData("--Pattern2:Address=", "--Pattern2:Hostname=")]
    public async Task The_settings_of_pattern_1_alone_are_enough(params string[] extra)
    {
        await using var path = await LocalPathHarness.StartAsync(new() { FurtherPatterns = [], ExtraSettings = extra });

        var page = await path.BrowseAsync();

        Assert.Equal(HttpStatusCode.OK, page.Status);
        Assert.Equal(["?client-certificate=valid"], Links(page, "#patterns"));
    }

    [Fact]
    public async Task A_pattern_with_no_configured_target_is_shown_but_not_offered()
    {
        await using var path = await LocalPathHarness.StartAsync(new() { FurtherPatterns = [3] });

        var page = await path.BrowseAsync();

        Assert.Equal(
            ["?client-certificate=valid", "?ingress-pattern=3&client-certificate=valid"],
            Links(page, "#patterns"));
        Assert.Equal(
            "Pattern 2: Application Gateway (not configured)",
            page.External.QuerySelector("#patterns span")?.TextContent);
    }

    [Theory]
    [InlineData("--Pattern2:Address=https://127.0.0.1:1", "Setting Pattern2:Hostname is required.")]
    [InlineData("--Pattern3:Hostname=pattern-3.poc.test", "Setting Pattern3:Address is required.")]
    [InlineData("--Pattern2:Address=http://127.0.0.1:1", "Setting Pattern2:Address must be an https URL.")]
    public async Task A_half_configured_pattern_stops_external_service_from_starting(string setting, string message)
    {
        var failure = await Assert.ThrowsAsync<InvalidOperationException>(
            () => LocalPathHarness.StartAsync(new() { FurtherPatterns = [], ExtraSettings = [setting] }));

        Assert.Equal(message, failure.Message);
    }

    private static string[] Links(ProxiedPage page, string nav) =>
        page.External.QuerySelectorAll($"{nav} a").Select(a => a.GetAttribute("href")!).ToArray();
}
