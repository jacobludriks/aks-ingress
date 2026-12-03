namespace ExternalService;

/// <summary>Forwards a browser request to AGC the way an edge provider would.</summary>
internal static class EdgeProxy
{
    public static async Task<IResult> HandleAsync(HttpContext context, AgcClient agc, EdgeOptions options)
    {
        var pathAndQuery = context.Request.Path.ToUriComponent() + context.Request.QueryString;
        var exchange = await agc.GetAsync(pathAndQuery, EdgeHeaders.For(context, options), context.RequestAborted);

        return Results.Content(
            ResultPage.Render(exchange),
            "text/html; charset=utf-8",
            statusCode: (int?)exchange.Response?.Status ?? StatusCodes.Status502BadGateway);
    }
}
