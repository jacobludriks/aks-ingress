namespace LocalPath.Tests;

public class TrueClientIpTests
{
    [Fact]
    public async Task The_pod_receives_the_browser_address_as_True_Client_IP()
    {
        await using var path = await LocalPathHarness.StartAsync();

        var page = await path.BrowseAsync();

        Assert.Equal(LocalPathHarness.BrowserAddress, page.ReceivedText("true-client-ip"));
    }

    [Fact]
    public async Task A_spoofed_incoming_True_Client_IP_is_replaced()
    {
        await using var path = await LocalPathHarness.StartAsync();

        var page = await path.BrowseAsync("/", ("true-client-ip", "192.0.2.66"));

        Assert.Equal(LocalPathHarness.BrowserAddress, page.ReceivedText("true-client-ip"));
        Assert.DoesNotContain("192.0.2.66", page.ReceivedHtml);
    }

    [Fact]
    public async Task Behind_a_front_end_True_Client_IP_is_the_address_it_supplied()
    {
        await using var path = await LocalPathHarness.StartAsync(
            new LocalPathOptions { FrontEndSuppliesClientAddress = true });

        var page = await path.BrowseAsync(
            "/", ("X-Forwarded-For", "203.0.113.9:51234"), ("True-Client-IP", "192.0.2.66"));

        Assert.Equal("203.0.113.9", page.ReceivedText("true-client-ip"));
    }
}
