namespace LocalPath.Tests;

/// <summary>The hop labels an evaluator reads on the page.</summary>
internal static class Labels
{
    public const string Outbound = "external-service outbound address (appended by AGC)";
    public const string EndUser = "End user (appended by external-service)";
    public const string Untrusted = "Untrusted: supplied by the client";

    // Patterns 2 and 3.
    public const string OutboundViaApplicationGateway =
        "external-service outbound address (appended by Application Gateway)";

    public const string ApplicationGatewayViaIstio = "Application Gateway address (appended by the Istio ingress gateway)";
    public const string ApplicationGatewayViaApiManagement = "Application Gateway address (appended by API Management)";
    public const string ApplicationGatewayRepeatedByApiManagement =
        "Application Gateway address (appended a second time by API Management)";
    public const string ApiManagementViaIstio = "API Management address (appended by the Istio ingress gateway)";
}
