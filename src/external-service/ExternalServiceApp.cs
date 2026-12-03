namespace ExternalService;

public static class ExternalServiceApp
{
    public static WebApplication Build(string[] args)
    {
        var builder = WebApplication.CreateBuilder(args);
        var target = AgcTarget.From(builder.Configuration.GetSection("Agc"));
        builder.Services.AddSingleton(_ => new AgcClient(target));
        builder.Services.AddSingleton(
            new EdgeOptions(builder.Configuration.GetValue<bool>("Edge:FrontEndSuppliesClientAddress")));

        var app = builder.Build();
        app.MapGet("/{**path}", EdgeProxy.HandleAsync);
        return app;
    }
}
