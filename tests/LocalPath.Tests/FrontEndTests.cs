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

    [Fact]
    public async Task Headers_the_front_end_adds_do_not_reach_the_pod()
    {
        await using var path = await LocalPathHarness.StartAsync(BehindFrontEnd);
        // As App Service's front end was seen to add them.
        (string Name, string Value)[] added =
        [
            ("CLIENT-IP", "203.0.113.9:51234"),
            ("X-Client-IP", "203.0.113.9"),
            ("X-Client-Port", "51234"),
            ("DISGUISED-HOST", "app.azurewebsites.net"),
            ("WAS-DEFAULT-HOSTNAME", "app.azurewebsites.net"),
            ("X-SITE-DEPLOYMENT-ID", "app"),
            ("X-Original-URL", "/page"),
            ("X-WAWS-Unencoded-URL", "/page"),
            ("X-AppService-Proto", "https"),
            ("X-Forwarded-Proto", "from-the-front-end"),
            ("X-Forwarded-TlsVersion", "1.3"),
            ("X-ARR-LOG-ID", "00000000-0000-0000-0000-000000000000"),
            ("X-ARR-SSL", "2048|256|issuer|subject"),
            ("X-ARR-ClientCert", "certificate"),
            ("Max-Forwards", "10"),
        ];

        var page = await path.BrowseAsync(
            "/page", [.. added, ("X-Forwarded-For", "203.0.113.9:51234"), ("X-Anything-Else", "kept")]);

        var sent = page.SentHeaders.Select(header => header.Name).ToArray();
        Assert.All(added, header => Assert.DoesNotContain(header.Name.ToLowerInvariant(), sent));
        // The fake AGC sets X-Forwarded-Proto itself, as AGC does.
        Assert.All(
            added.Where(header => header.Name != "X-Forwarded-Proto"),
            header => Assert.DoesNotContain(page.ReceivedHeaders, received => received.Name == header.Name.ToLowerInvariant()));
        Assert.Contains(("x-anything-else", "kept"), page.ReceivedHeaders);
        Assert.Equal(
            [("203.0.113.9", Labels.EndUser), (LocalPathHarness.OutboundAddress, Labels.Outbound)],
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
