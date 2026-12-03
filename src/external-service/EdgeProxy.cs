namespace ExternalService;

/// <summary>Forwards a browser request to AGC the way an edge provider would.</summary>
internal static class EdgeProxy
{
    public static async Task<IResult> HandleAsync(HttpContext context, AgcClient agc, EdgeOptions options)
    {
        if (ClientCertificateChoice.From(context.Request.QueryString) is not { } choice)
        {
            // Guessing a mode would report an outcome for a test the caller did not ask for.
            return Results.Text(
                $"Give {ClientCertificateChoice.Parameter} once, as valid, none or rogue.",
                statusCode: StatusCodes.Status400BadRequest);
        }

        var path = context.Request.Path.ToUriComponent();
        var exchange = await agc.GetAsync(
            choice.Mode, path + choice.ForwardedQuery, EdgeHeaders.For(context, options), context.RequestAborted);

        return Results.Content(
            ResultPage.Render(exchange, choice.ForwardedQuery),
            "text/html; charset=utf-8",
            statusCode: (int?)exchange.Response?.Status ?? StatusCodes.Status502BadGateway);
    }
}
