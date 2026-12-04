namespace LocalPath.Tests;

public class ConnectionDetailTests
{
    [Fact]
    public async Task The_page_shows_the_headers_added_along_the_path()
    {
        await using var path = await LocalPathHarness.StartAsync();
        const string meshCertificate =
            "By=spiffe://cluster.local/ns/poc/sa/container-service;URI=spiffe://cluster.local/ns/alb/sa/agc";

        var page = await path.BrowseAsync("/", ("X-Forwarded-Client-Cert", meshCertificate));

        Assert.Equal("https", page.ReceivedText("x-forwarded-proto"));
        Assert.Equal(FakeOriginGateway.RequestId, page.ReceivedText("x-request-id"));
        Assert.Equal(meshCertificate, page.ReceivedText("x-forwarded-client-cert"));
    }

    [Fact]
    public async Task A_header_that_did_not_arrive_is_reported_as_not_received()
    {
        await using var path = await LocalPathHarness.StartAsync();

        var page = await path.BrowseAsync();

        Assert.Equal("(not received)", page.ReceivedText("x-forwarded-client-cert"));
    }

    [Fact]
    public async Task The_page_lists_every_raw_request_header()
    {
        await using var path = await LocalPathHarness.StartAsync();

        var page = await path.BrowseAsync("/", ("x-anything-else", "kept as sent"));

        var received = page.ReceivedHeaders;
        Assert.Contains(("x-anything-else", "kept as sent"), received);
        Assert.Contains(("host", LocalPathHarness.Hostname), received);
    }

    [Fact]
    public async Task The_page_says_the_pod_sees_the_mesh_identity_of_AGC_not_the_edge_certificate()
    {
        await using var path = await LocalPathHarness.StartAsync();

        var page = await path.BrowseAsync();

        Assert.Equal(
            "The pod sees AGC's mesh identity, not external-service's client certificate. "
            + "That certificate is verified by AGC and terminates there.",
            page.ReceivedText("identity-note"));
    }
}
