namespace LocalPath.Tests;

/// <summary>The hop labels an evaluator reads on the page.</summary>
internal static class Labels
{
    public const string Outbound = "external-service outbound address (appended by AGC)";
    public const string EndUser = "End user (appended by external-service)";
    public const string Untrusted = "Untrusted: supplied by the client";
}
