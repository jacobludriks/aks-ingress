using System.Net;
using System.Text;

namespace LocalPath.Tests;

/// <summary>The endpoint the load generator measures: responses of a fixed size, unlike the connection page.</summary>
public class PayloadTests
{
    [Theory]
    [InlineData("1kb", 1024)]
    [InlineData("100kb", 102400)]
    public async Task A_payload_has_exactly_the_size_it_is_named_for(string size, int bytes)
    {
        await using var path = await LocalPathHarness.StartAsync();

        var page = await path.BrowseAsync($"/payload/{size}");

        Assert.Equal(HttpStatusCode.OK, page.Status);
        Assert.Equal(bytes, Encoding.UTF8.GetByteCount(page.ReceivedHtml));
    }

    [Fact]
    public async Task A_size_that_is_not_offered_is_not_found()
    {
        await using var path = await LocalPathHarness.StartAsync();

        var page = await path.BrowseAsync("/payload/2kb");

        // Rather than another 200, which a load test would count as a success.
        Assert.Equal(HttpStatusCode.NotFound, page.Status);
    }
}
