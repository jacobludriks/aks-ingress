namespace LocalPath.Tests;

/// <summary>The longer routes of patterns 2 and 3, and who decides which labels apply.</summary>
public class PatternForwardingChainTests
{
    [Fact]
    public async Task The_chain_of_pattern_2_names_each_hop()
    {
        await using var path = await LocalPathHarness.StartAsync();

        var page = await path.BrowseAsync("/?ingress-pattern=2", ("X-Forwarded-For", "192.0.2.1"));

        Assert.Equal(
            [Labels.Untrusted, Labels.EndUser, Labels.OutboundViaApplicationGateway, Labels.ApplicationGatewayViaIstio],
            page.Hops.Select(hop => hop.Label));
        Assert.Equal("192.0.2.1", page.Hops[0].Address);
        Assert.Equal(LocalPathHarness.BrowserAddress, page.Hops[1].Address);
        // Application Gateway appends the port too.
        Assert.StartsWith(LocalPathHarness.OutboundAddress + ":", page.Hops[2].Address);
        Assert.Equal(FakeOriginGateway.ApplicationGatewayAddress, page.Hops[3].Address);
    }

    [Fact]
    public async Task The_chain_of_pattern_3_names_each_hop()
    {
        await using var path = await LocalPathHarness.StartAsync();

        var page = await path.BrowseAsync("/?ingress-pattern=3", ("X-Forwarded-For", "192.0.2.1, 192.0.2.2"));

        Assert.Equal(
            [
                Labels.Untrusted, Labels.Untrusted, Labels.EndUser, Labels.OutboundViaApplicationGateway,
                Labels.ApplicationGatewayViaApiManagement, Labels.ApplicationGatewayRepeatedByApiManagement,
                Labels.ApiManagementViaIstio,
            ],
            page.Hops.Select(hop => hop.Label));
        Assert.Equal(LocalPathHarness.BrowserAddress, page.Hops[2].Address);
        Assert.StartsWith(LocalPathHarness.OutboundAddress + ":", page.Hops[3].Address);
        Assert.Equal(FakeOriginGateway.ApplicationGatewayAddress, page.Hops[4].Address);
        Assert.Equal(FakeOriginGateway.ApplicationGatewayAddress, page.Hops[5].Address);
        Assert.Equal(FakeOriginGateway.ApiManagementAddress, page.Hops[6].Address);
    }

    [Theory]
    [InlineData(2)]
    [InlineData(3)]
    public async Task A_chain_shorter_than_the_pattern_gets_no_invented_labels(int pattern)
    {
        await using var path = await LocalPathHarness.StartAsync(
            new LocalPathOptions { ForwardedForFromGateway = "198.51.100.7" });

        var page = await path.BrowseAsync($"/?ingress-pattern={pattern}");

        var rightmost = pattern == 2 ? Labels.ApplicationGatewayViaIstio : Labels.ApiManagementViaIstio;
        Assert.Equal([("198.51.100.7", rightmost)], page.Hops);
        Assert.DoesNotContain(Labels.EndUser, page.ReceivedHtml);
        Assert.DoesNotContain(Labels.OutboundViaApplicationGateway, page.ReceivedHtml);
    }

    [Theory]
    [InlineData(1, "3")]
    [InlineData(2, "1")]
    [InlineData(3, "2")]
    public async Task A_caller_cannot_override_which_patterns_labels_are_applied(int pattern, string claimed)
    {
        await using var path = await LocalPathHarness.StartAsync();

        var honest = await path.BrowseAsync($"/?ingress-pattern={pattern}");
        var page = await path.BrowseAsync($"/?ingress-pattern={pattern}", ("x-ingress-pattern", claimed));

        Assert.Equal(honest.ReceivedText("ingress-pattern"), page.ReceivedText("ingress-pattern"));
        Assert.Equal(honest.Hops.Select(hop => hop.Label), page.Hops.Select(hop => hop.Label));
        Assert.Equal([$"{pattern}"], page.ReceivedHeaders.Where(h => h.Name == "x-ingress-pattern").Select(h => h.Value));
    }

    [Theory]
    [InlineData(1)]
    [InlineData(2)]
    [InlineData(3)]
    public async Task The_pod_receives_True_Client_IP_through_every_pattern(int pattern)
    {
        await using var path = await LocalPathHarness.StartAsync();

        var page = await path.BrowseAsync($"/?ingress-pattern={pattern}", ("True-Client-IP", "192.0.2.66"));

        Assert.Equal(LocalPathHarness.BrowserAddress, page.ReceivedText("true-client-ip"));
    }
}
