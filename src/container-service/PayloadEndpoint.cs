namespace ContainerService;

/// <summary>
/// Responses of a fixed size for the load generator, so that its figures do not depend on the
/// connection page.
/// </summary>
internal static class PayloadEndpoint
{
    private static readonly Dictionary<string, byte[]> Payloads = new()
    {
        ["1kb"] = Filled(1024),
        ["100kb"] = Filled(100 * 1024),
    };

    public static void Map(IEndpointRouteBuilder app) =>
        app.MapGet("/payload/{size}", (string size) => Payloads.TryGetValue(size, out var payload)
            ? Results.Bytes(payload, "text/plain")
            : Results.NotFound());

    private static byte[] Filled(int length)
    {
        var bytes = new byte[length];
        Array.Fill(bytes, (byte)'x');
        return bytes;
    }
}
