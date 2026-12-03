using System.Net;

namespace LocalPath.Tests;

public class ConnectionPageTests
{
    [Fact]
    public async Task Browsing_external_service_shows_the_page_from_container_service()
    {
        await using var path = await LocalPathHarness.StartAsync();

        var page = await path.BrowseAsync();

        Assert.Equal(HttpStatusCode.OK, page.Status);
        Assert.Equal(LocalPathHarness.PodName, page.ReceivedText("pod-name"));
        Assert.StartsWith("127.0.0.1:", page.ReceivedText("tcp-peer"));
    }
}
