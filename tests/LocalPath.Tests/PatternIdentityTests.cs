namespace LocalPath.Tests;

/// <summary>What the pod says about its own end of each pattern.</summary>
public class PatternIdentityTests
{
    [Theory]
    [InlineData(
        2,
        "The pod sees the Istio ingress gateway's mesh identity, not external-service's client certificate. "
        + "That certificate is verified by Application Gateway and terminates there. Application Gateway "
        + "presents no client certificate to the Istio ingress gateway, which admits it by its source address.")]
    [InlineData(
        3,
        "The pod sees the Istio ingress gateway's mesh identity, not external-service's client certificate. "
        + "That certificate is verified by Application Gateway and terminates there. API Management presents "
        + "a client certificate of its own to the Istio ingress gateway.")]
    public async Task The_note_says_where_the_edge_certificate_ended(int pattern, string note)
    {
        await using var path = await LocalPathHarness.StartAsync();

        var page = await path.BrowseAsync($"/?ingress-pattern={pattern}");

        Assert.Equal(note, page.ReceivedText("identity-note"));
    }

    /// <summary>As pattern 1 runs where the cluster has not been given the pattern header yet.</summary>
    [Fact]
    public async Task Without_the_pattern_header_the_page_is_that_of_pattern_1()
    {
        await using var path = await LocalPathHarness.StartAsync(new() { PatternHeaderFromGateway = "" });

        var page = await path.BrowseAsync();

        Assert.Equal("Pattern 1: Application Gateway for Containers", page.ReceivedText("ingress-pattern"));
        Assert.Equal([Labels.EndUser, Labels.Outbound], page.Hops.Select(hop => hop.Label));
        Assert.StartsWith("The pod sees AGC's mesh identity", page.ReceivedText("identity-note"));
    }

    [Theory]
    [InlineData("4")]
    [InlineData("2, 3")]
    public async Task A_pattern_header_that_names_no_pattern_gets_no_hop_labels(string header)
    {
        await using var path = await LocalPathHarness.StartAsync(new() { PatternHeaderFromGateway = header });

        var page = await path.BrowseAsync();

        Assert.Equal("Not identified", page.ReceivedText("ingress-pattern"));
        Assert.All(page.Hops, hop => Assert.Equal("Unlabelled: ingress pattern not identified", hop.Label));
        Assert.Equal(
            "The ingress pattern was not identified, so what connected to the pod is not known. It was not "
            + "external-service's client certificate, which terminates before the pod.",
            page.ReceivedText("identity-note"));
    }
}
