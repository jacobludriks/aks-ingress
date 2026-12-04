namespace ExternalService;

/// <summary>Forwards a browser request to an origin gateway the way an edge provider would.</summary>
internal static class EdgeProxy
{
    public static async Task<IResult> HandleAsync(
        HttpContext context, OriginClient origin, OriginTargets configured, EdgeOptions options)
    {
        if (IngressPatternChoice.From(context.Request.QueryString) is not { } pattern)
        {
            return Refused(IngressPatternChoice.Usage);
        }

        if (ClientCertificateChoice.From(pattern.RemainingQuery) is not { } choice)
        {
            // Guessing a mode would report an outcome for a test the caller did not ask for.
            return Refused(ClientCertificateChoice.Usage);
        }

        if (!configured.Targets.TryGetValue(pattern.Pattern, out var target))
        {
            var others = configured.Targets.Keys.Order().Select(IngressPatternChoice.NumberOf);
            return Refused(
                $"Ingress pattern {IngressPatternChoice.NumberOf(pattern.Pattern)} has no configured target. "
                + $"Configured: {string.Join(", ", others)}.");
        }

        var path = context.Request.Path.ToUriComponent();
        var exchange = await origin.GetAsync(
            target,
            choice.Mode,
            path + choice.ForwardedQuery,
            EdgeHeaders.For(context, options),
            context.RequestAborted);

        return Results.Content(
            ResultPage.Render(exchange, pattern.Pattern, configured.Targets.ContainsKey, choice.ForwardedQuery),
            "text/html; charset=utf-8",
            statusCode: (int?)exchange.Response?.Status ?? StatusCodes.Status502BadGateway);
    }

    private static IResult Refused(string why) => Results.Text(why, statusCode: StatusCodes.Status400BadRequest);
}
