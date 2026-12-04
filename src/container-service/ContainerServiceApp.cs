namespace ContainerService;

public static class ContainerServiceApp
{
    public static WebApplication Build(string[] args)
    {
        var builder = WebApplication.CreateBuilder(args);
        var app = builder.Build();

        // In Kubernetes the machine name is the pod name; POD_NAME overrides it.
        var podName = app.Configuration["POD_NAME"] ?? Environment.MachineName;

        PayloadEndpoint.Map(app);
        app.MapGet("/{**path}", (HttpContext context) =>
            Results.Content(ConnectionPage.Render(context, podName), "text/html; charset=utf-8"));

        return app;
    }
}
