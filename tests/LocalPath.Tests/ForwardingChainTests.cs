namespace LocalPath.Tests;

public class ForwardingChainTests
{
    [Fact]
    public async Task The_chain_names_the_end_user_and_the_external_service_outbound_address()
    {
        await using var path = await LocalPathHarness.StartAsync();

        var page = await path.BrowseAsync();

        Assert.Equal(
            [
                (LocalPathHarness.BrowserAddress, Labels.EndUser),
                (LocalPathHarness.OutboundAddress, Labels.Outbound),
            ],
            page.Hops);
    }

    [Fact]
    public async Task Entries_that_arrived_from_the_browser_are_marked_untrusted()
    {
        await using var path = await LocalPathHarness.StartAsync();

        var page = await path.BrowseAsync("/", ("X-Forwarded-For", "192.0.2.1, 192.0.2.2"));

        Assert.Equal(
            [
                ("192.0.2.1", Labels.Untrusted),
                ("192.0.2.2", Labels.Untrusted),
                (LocalPathHarness.BrowserAddress, Labels.EndUser),
                (LocalPathHarness.OutboundAddress, Labels.Outbound),
            ],
            page.Hops);
    }

    [Fact]
    public async Task A_chain_with_one_entry_gets_no_end_user_label()
    {
        await using var path = await LocalPathHarness.StartAsync(
            new LocalPathOptions { ForwardedForFromGateway = "198.51.100.7" });

        var page = await path.BrowseAsync();

        Assert.Equal([("198.51.100.7", Labels.Outbound)], page.Hops);
        Assert.DoesNotContain(Labels.EndUser, page.ReceivedHtml);
    }

    [Theory]
    [InlineData("")]
    [InlineData(" , ")]
    public async Task An_empty_chain_gets_no_hops_or_labels(string forwardedFor)
    {
        await using var path = await LocalPathHarness.StartAsync(
            new LocalPathOptions { ForwardedForFromGateway = forwardedFor });

        var page = await path.BrowseAsync();

        Assert.Empty(page.Hops);
        Assert.DoesNotContain(Labels.EndUser, page.ReceivedHtml);
        Assert.DoesNotContain(Labels.Outbound, page.ReceivedHtml);
        Assert.Equal("No X-Forwarded-For entries were received.", page.ReceivedText("forwarded-for-empty"));
    }
}
