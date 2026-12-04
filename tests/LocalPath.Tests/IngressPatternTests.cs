using System.Net;

namespace LocalPath.Tests;

/// <summary>Choosing which ingress pattern a request takes.</summary>
public class IngressPatternTests
{
    [Theory]
    [InlineData(1, "Pattern 1: Application Gateway for Containers")]
    [InlineData(2, "Pattern 2: Application Gateway and Istio ingress gateway")]
    [InlineData(3, "Pattern 3: Application Gateway, API Management and Istio ingress gateway")]
    public async Task The_chosen_pattern_is_called_and_the_returned_page_names_it(int pattern, string name)
    {
        await using var path = await LocalPathHarness.StartAsync();

        var page = await path.BrowseAsync($"/some/path?q=1&ingress-pattern={pattern}");

        Assert.Equal(HttpStatusCode.OK, page.Status);
        Assert.Equal($"GET https://127.0.0.1:{path.GatewayPort(pattern)}/some/path?q=1", page.ExternalText("sent-request"));
        Assert.Contains(("host", LocalPathHarness.HostnameOf(pattern)), page.SentHeaders);
        Assert.Equal($"{pattern}", page.ExternalText("chosen-pattern"));
        Assert.Equal(name, page.ReceivedText("ingress-pattern"));
    }
}
