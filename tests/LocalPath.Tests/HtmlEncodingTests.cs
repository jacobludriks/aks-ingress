using AngleSharp.Html.Dom;

namespace LocalPath.Tests;

public class HtmlEncodingTests
{
    private const string Hostile = "\"><script>alert('x')</script><img src=x onerror=alert(1)>&amp;";

    [Theory]
    [InlineData("X-Anything-Else")]
    [InlineData("X-Forwarded-Client-Cert")]
    [InlineData("X-Forwarded-For")]
    public async Task Hostile_header_values_are_shown_as_text_on_both_pages(string header)
    {
        await using var path = await LocalPathHarness.StartAsync();

        var page = await path.BrowseAsync("/", (header, Hostile));

        AssertNoInjectedElements(page.External);
        AssertNoInjectedElements(page.Received);
        Assert.Contains(page.SentHeaders, sent => sent.Name == header.ToLowerInvariant() && sent.Value.StartsWith(Hostile));
        Assert.Contains(page.ReceivedHeaders, received => received.Name == header.ToLowerInvariant() && received.Value.StartsWith(Hostile));
    }

    [Fact]
    public async Task Hostile_values_in_the_summary_are_shown_as_text()
    {
        await using var path = await LocalPathHarness.StartAsync(
            new LocalPathOptions { ForwardedForFromGateway = Hostile });

        var page = await path.BrowseAsync("/", ("X-Forwarded-Client-Cert", Hostile));

        AssertNoInjectedElements(page.Received);
        Assert.Equal(Hostile, page.ReceivedText("x-forwarded-client-cert"));
        Assert.Equal(Hostile, Assert.Single(page.Hops).Address);
    }

    private static void AssertNoInjectedElements(IHtmlDocument document) =>
        Assert.Empty(document.QuerySelectorAll("script, img"));
}
