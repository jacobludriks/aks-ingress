// App settings of external-service: the target of each ingress pattern, and the certificates, which
// all targets share, as Key Vault references. This resource replaces all app settings of the app.
param appName string
param agcAddress string
param agcHostname string
param pattern2Address string
param pattern2Hostname string
param pattern3Address string
param pattern3Hostname string
param clientCertificateUri string
param rogueClientCertificateUri string
param caCertificateUri string

resource app 'Microsoft.Web/sites@2024-11-01' existing = {
  name: appName
}

resource settings 'Microsoft.Web/sites/config@2024-11-01' = {
  parent: app
  name: 'appsettings'
  properties: {
    Agc__Address: agcAddress
    Agc__Hostname: agcHostname
    Pattern2__Address: pattern2Address
    Pattern2__Hostname: pattern2Hostname
    Pattern3__Address: pattern3Address
    Pattern3__Hostname: pattern3Hostname
    Agc__ClientCertificatePem: '@Microsoft.KeyVault(SecretUri=${clientCertificateUri})'
    Agc__RogueClientCertificatePem: '@Microsoft.KeyVault(SecretUri=${rogueClientCertificateUri})'
    Agc__CaCertificatePem: '@Microsoft.KeyVault(SecretUri=${caCertificateUri})'
    // The App Service front end has already appended the browser's address to X-Forwarded-For.
    Edge__FrontEndSuppliesClientAddress: 'true'
    // ASP.NET must not consume that entry: external-service would then take the one the browser
    // supplied to the left of it for the end user.
    ASPNETCORE_FORWARDEDHEADERS_ENABLED: 'false'
    // The package is already published code.
    SCM_DO_BUILD_DURING_DEPLOYMENT: 'false'
  }
}
