namespace LocalPath.Tests;

/// <summary>What the routes through Application Gateway do to the headers, as the pod receives them.</summary>
public class PatternHeaderTests
{
    /// <summary>
    /// The last component before the ingress gateway calls it by the pattern's own name; Application
    /// Gateway keeps the name it was called by aside.
    /// </summary>
    [Theory]
    [InlineData(2, "ingress-2.aks-ingress-poc.internal")]
    [InlineData(3, "ingress-3.aks-ingress-poc.internal")]
    public async Task The_pod_sees_the_name_the_ingress_gateway_was_called_by(int pattern, string ingressHostname)
    {
        await using var path = await LocalPathHarness.StartAsync();

        var page = await path.BrowseAsync($"/?ingress-pattern={pattern}");

        Assert.Equal([ingressHostname], Values(page, "host"));
        Assert.Equal([LocalPathHarness.HostnameOf(pattern)], Values(page, "x-original-host"));
    }

    private static string[] Values(ProxiedPage page, string name) =>
        page.ReceivedHeaders.Where(header => header.Name == name).Select(header => header.Value).ToArray();
}
