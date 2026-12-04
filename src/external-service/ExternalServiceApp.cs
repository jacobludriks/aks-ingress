namespace ExternalService;

public static class ExternalServiceApp
{
    public static WebApplication Build(string[] args)
    {
        var builder = WebApplication.CreateBuilder(args);
        var targets = OriginTargets.From(builder.Configuration);
        builder.Services.AddSingleton(targets);
        builder.Services.AddSingleton(_ => new OriginClient(targets));
        builder.Services.AddSingleton(
            new EdgeOptions(builder.Configuration.GetValue<bool>("Edge:FrontEndSuppliesClientAddress")));

        var app = builder.Build();
        app.MapGet("/{**path}", EdgeProxy.HandleAsync);
        return app;
    }
}
