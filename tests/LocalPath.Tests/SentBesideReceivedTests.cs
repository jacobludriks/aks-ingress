namespace LocalPath.Tests;

public class SentBesideReceivedTests
{
    [Fact]
    public async Task External_service_shows_what_it_sent_beside_what_container_service_received()
    {
        await using var path = await LocalPathHarness.StartAsync();

        var page = await path.BrowseAsync("/", ("x-anything-else", "kept as sent"));

        var sent = page.SentHeaders;
        Assert.Contains(("host", LocalPathHarness.Hostname), sent);
        Assert.Contains(("x-forwarded-for", LocalPathHarness.BrowserAddress), sent);
        Assert.Contains(("true-client-ip", LocalPathHarness.BrowserAddress), sent);
        Assert.Contains(("x-anything-else", "kept as sent"), sent);
        // Added by AGC after external-service sent the request.
        Assert.DoesNotContain(sent, header => header.Name == "x-request-id");
        Assert.Contains(("x-request-id", FakeOriginGateway.RequestId), page.ReceivedHeaders);
        // Apart from the headers AGC sets, nothing arrives that is not listed as sent.
        string[] setByAgc = ["x-forwarded-for", "x-forwarded-proto", "x-request-id", "x-azure-ja4-fingerprint", "x-ingress-pattern"];
        Assert.Equal(
            sent.Where(header => !setByAgc.Contains(header.Name)).Order(),
            page.ReceivedHeaders.Where(header => !setByAgc.Contains(header.Name)).Order());
    }

    [Fact]
    public async Task The_page_names_the_target_that_was_called()
    {
        await using var path = await LocalPathHarness.StartAsync();

        var page = await path.BrowseAsync("/some/path?q=1");

        Assert.Equal(
            $"GET https://127.0.0.1:{path.AgcPort}/some/path?q=1",
            page.External.GetElementById("sent-request")?.TextContent);
    }
}
