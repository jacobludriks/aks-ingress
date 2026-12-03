namespace LocalPath.Tests;

/// <summary>On App Service, a front end has already added the browser's address to X-Forwarded-For.</summary>
public class FrontEndTests
{
    private static readonly LocalPathOptions BehindFrontEnd = new() { FrontEndSuppliesClientAddress = true };

    [Theory]
    [InlineData("203.0.113.9", "203.0.113.9")]
    [InlineData("203.0.113.9:51234", "203.0.113.9")]
    [InlineData("2001:db8::9", "2001:db8::9")]
    [InlineData("[2001:db8::9]:51234", "2001:db8::9")]
    public async Task The_hop_supplied_by_the_front_end_is_not_added_twice(string supplied, string endUser)
    {
        await using var path = await LocalPathHarness.StartAsync(BehindFrontEnd);

        var page = await path.BrowseAsync("/", ("X-Forwarded-For", $"192.0.2.1, {supplied}"));

        Assert.Equal(
            [
                ("192.0.2.1", Labels.Untrusted),
                (endUser, Labels.EndUser),
                (LocalPathHarness.OutboundAddress, Labels.Outbound),
            ],
            page.Hops);
    }

    [Theory]
    [InlineData(null)]
    [InlineData("not-an-address")]
    public async Task Without_a_usable_front_end_hop_the_connection_address_is_added(string? supplied)
    {
        await using var path = await LocalPathHarness.StartAsync(BehindFrontEnd);

        var page = await path.BrowseAsync(
            "/", supplied is null ? [] : [("X-Forwarded-For", supplied)]);

        Assert.Equal(
            [(LocalPathHarness.BrowserAddress, Labels.EndUser), (LocalPathHarness.OutboundAddress, Labels.Outbound)],
            page.Hops.TakeLast(2));
    }
}
