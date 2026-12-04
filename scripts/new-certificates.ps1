<#
.SYNOPSIS
Generates the PoC certificates: a private CA, the server certificates of the origin gateways and of
the Istio ingress gateway for made-up hostnames, the client certificates of external-service and of
API Management, and a rogue CA with its own client certificate. Needs only Windows PowerShell 5.1. A
complete set for the same hostnames is kept as it is; an incomplete one, such as one made before a
file was added to the list, is replaced as a whole.

.DESCRIPTION
Files written to the output directory (never commit them; certs/ and these extensions are ignored by git):

  ca.crt            private CA certificate
  server.crt        server certificate for the hostname, signed by the CA
  server.key        its private key
  client.pem        client certificate and private key, signed by the CA
  rogue-ca.crt      a second CA that nothing trusts
  rogue-client.pem  client certificate and private key, signed by the rogue CA
  pattern-2-origin.crt           server certificate of pattern 2's Application Gateway listener
  pattern-2-origin.pfx           the same with its private key and the CA certificate
  pattern-2-origin.pfx.password  the password of that file
  pattern-2-ingress.crt          server certificate of the Istio ingress gateway's entry for pattern 2
  pattern-2-ingress.key          its private key
  pattern-3-origin.crt, .pfx, .pfx.password
                                 as pattern 2's, for pattern 3's listener
  pattern-3-ingress.crt          server certificate of the ingress gateway's entry for pattern 3,
                                 followed by the CA certificate
  pattern-3-ingress.key          its private key
  apim-client.pfx                API Management's client certificate and private key, signed by the CA,
                                 carrying the name the ingress gateway requires of it
  apim-client.pfx.password       the password of that file
  apim-client.pem                the same certificate and key as PEM, for verify.ps1

The private keys of both CAs are discarded: to issue anything, generate the whole set again.

.PARAMETER Force
Replaces a complete set.
#>
[CmdletBinding()]
param(
    [string]$OutputDirectory,
    [string]$Hostname,
    [string]$Pattern2Hostname,
    [string]$Pattern2IngressHostname,
    [string]$Pattern3Hostname,
    [string]$Pattern3IngressHostname,
    [string]$ApimClientName,
    [switch]$Force
)

. (Join-Path $PSScriptRoot 'common.ps1')

if (-not $OutputDirectory) { $OutputDirectory = $script:CertificateDirectory }
if (-not $Hostname) { $Hostname = $script:PocHostname }
if (-not $Pattern2Hostname) { $Pattern2Hostname = $script:PocPattern2Hostname }
if (-not $Pattern2IngressHostname) { $Pattern2IngressHostname = $script:PocPattern2IngressHostname }
if (-not $Pattern3Hostname) { $Pattern3Hostname = $script:PocPattern3Hostname }
if (-not $Pattern3IngressHostname) { $Pattern3IngressHostname = $script:PocPattern3IngressHostname }
if (-not $ApimClientName) { $ApimClientName = $script:PocApimClientName }
# The certificates that carry a name, and the name each carries.
$namedCertificates = @{
    'server.crt'            = $Hostname
    'pattern-2-origin.crt'  = $Pattern2Hostname
    'pattern-2-ingress.crt' = $Pattern2IngressHostname
    'pattern-3-origin.crt'  = $Pattern3Hostname
    'pattern-3-ingress.crt' = $Pattern3IngressHostname
    'apim-client.pem'       = $ApimClientName
}
# .NET resolves relative paths against the process directory, not the PowerShell location.
$OutputDirectory = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputDirectory)

$crypto = 'System.Security.Cryptography'
$x509 = "$crypto.X509Certificates"
$serverAuthentication = '1.3.6.1.5.5.7.3.1'
$clientAuthentication = '1.3.6.1.5.5.7.3.2'

# An in-memory (unnamed) key, so that nothing is left in the Windows key store.
function New-Key {
    $parameters = New-Object "$crypto.CngKeyCreationParameters"
    $parameters.ExportPolicy = [System.Security.Cryptography.CngExportPolicies]::AllowPlaintextExport
    $parameters.Parameters.Add((New-Object "$crypto.CngProperty" 'Length', ([BitConverter]::GetBytes(2048)), ([System.Security.Cryptography.CngPropertyOptions]::None)))
    # [NullString]::Value, because $null would become "" and fail with "Object already exists".
    $key = [System.Security.Cryptography.CngKey]::Create([System.Security.Cryptography.CngAlgorithm]::Rsa, [NullString]::Value, $parameters)
    return (New-Object "$crypto.RSACng" $key)
}

function ConvertTo-Pem([string]$Label, [byte[]]$Bytes) {
    $lines = [Convert]::ToBase64String($Bytes) -replace '(.{64})', "`$1`n"
    return "-----BEGIN $Label-----`n$($lines.TrimEnd("`n"))`n-----END $Label-----`n"
}

function Get-CertificatePem($Certificate) { return (ConvertTo-Pem 'CERTIFICATE' $Certificate.RawData) }

function Get-KeyPem($Key) {
    return (ConvertTo-Pem 'PRIVATE KEY' $Key.Key.Export([System.Security.Cryptography.CngKeyBlobFormat]::Pkcs8PrivateBlob))
}

function New-Request([string]$CommonName, $Key) {
    return (New-Object "$x509.CertificateRequest" "CN=$CommonName", $Key,
        ([System.Security.Cryptography.HashAlgorithmName]::SHA256),
        ([System.Security.Cryptography.RSASignaturePadding]::Pkcs1))
}

function New-Authority([string]$CommonName) {
    $key = New-Key
    $request = New-Request $CommonName $key
    $request.CertificateExtensions.Add((New-Object "$x509.X509BasicConstraintsExtension" $true, $false, 0, $true))
    $usage = [System.Security.Cryptography.X509Certificates.X509KeyUsageFlags]'KeyCertSign, CrlSign'
    $request.CertificateExtensions.Add((New-Object "$x509.X509KeyUsageExtension" $usage, $true))
    $identifier = New-Object "$x509.X509SubjectKeyIdentifierExtension" $request.PublicKey, $false
    $request.CertificateExtensions.Add($identifier)
    $now = [DateTimeOffset]::UtcNow
    return @{
        Certificate = $request.CreateSelfSigned($now.AddMinutes(-10), $now.AddDays(365))
        Identifier  = $identifier.SubjectKeyIdentifier
    }
}

# The authority key identifier extension, which .NET Framework has no class for:
# SEQUENCE { [0] the 20 byte identifier of the issuer's key }.
function New-AuthorityKeyIdentifier([string]$Identifier) {
    [byte[]]$bytes = @(0x30, 0x16, 0x80, 0x14)
    for ($i = 0; $i -lt $Identifier.Length; $i += 2) { $bytes += [Convert]::ToByte($Identifier.Substring($i, 2), 16) }
    return (New-Object "$x509.X509Extension" '2.5.29.35', $bytes, $false)
}

function New-Leaf([string]$CommonName, $Authority, [string]$Usage, [string]$DnsName) {
    $key = New-Key
    $request = New-Request $CommonName $key
    $request.CertificateExtensions.Add((New-Object "$x509.X509BasicConstraintsExtension" $false, $false, 0, $true))
    $keyUsage = [System.Security.Cryptography.X509Certificates.X509KeyUsageFlags]'DigitalSignature, KeyEncipherment'
    $request.CertificateExtensions.Add((New-Object "$x509.X509KeyUsageExtension" $keyUsage, $true))
    $usages = New-Object "$crypto.OidCollection"
    [void]$usages.Add((New-Object "$crypto.Oid" $Usage))
    $request.CertificateExtensions.Add((New-Object "$x509.X509EnhancedKeyUsageExtension" $usages, $false))
    $request.CertificateExtensions.Add((New-AuthorityKeyIdentifier $Authority.Identifier))
    if ($DnsName) {
        $names = New-Object "$x509.SubjectAlternativeNameBuilder"
        $names.AddDnsName($DnsName)
        $request.CertificateExtensions.Add($names.Build())
    }
    $serial = New-Object byte[] 16
    [System.Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($serial)
    $serial[0] = ($serial[0] -band 0x7f) -bor 0x01
    # Inside the validity of the authority.
    $certificate = $request.Create($Authority.Certificate,
        [DateTimeOffset]::UtcNow.AddMinutes(-5), [DateTimeOffset]::UtcNow.AddDays(364), $serial)
    return @{ Certificate = $certificate; Key = $key }
}

function Test-CompleteSet {
    foreach ($name in $script:CertificateFiles) {
        if (-not (Test-Path -LiteralPath (Join-Path $OutputDirectory $name))) { return $false }
    }
    foreach ($name in $namedCertificates.Keys) {
        $certificate = New-Object "$x509.X509Certificate2" (Join-Path $OutputDirectory $name)
        $dnsName = $certificate.GetNameInfo([System.Security.Cryptography.X509Certificates.X509NameType]::DnsName, $false)
        if ($dnsName -ne $namedCertificates[$name]) { return $false }
    }
    return $true
}

# A certificate with its private key and, when given, the authority's certificate: Application Gateway
# takes its listener certificate with it, API Management its client certificate without.
function Get-Pfx($Leaf, $Authority, [string]$Password) {
    $contents = New-Object "$x509.X509Certificate2Collection"
    [void]$contents.Add([System.Security.Cryptography.X509Certificates.RSACertificateExtensions]::CopyWithPrivateKey($Leaf.Certificate, $Leaf.Key))
    # Read back from its bytes, so that only the public part of the authority goes in.
    if ($Authority) { [void]$contents.Add((New-Object "$x509.X509Certificate2" (, $Authority.Certificate.RawData))) }
    return , $contents.Export([System.Security.Cryptography.X509Certificates.X509ContentType]::Pkcs12, $Password)
}

function New-Password {
    $bytes = New-Object byte[] 24
    [System.Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($bytes)
    return [Convert]::ToBase64String($bytes)
}

function Save-File([string]$Name, [string]$Text) {
    [IO.File]::WriteAllText((Join-Path $OutputDirectory $Name), $Text)
}

if (-not $Force -and (Test-CompleteSet)) {
    Write-Host "Keeping the certificates for $($namedCertificates.Values -join ', ') in $OutputDirectory"
    return
}

New-Item -ItemType Directory -Force -Path $OutputDirectory | Out-Null
# So that a run that stops part way never leaves a mixture of two sets that looks complete.
foreach ($name in $script:CertificateFiles) { Remove-Item -LiteralPath (Join-Path $OutputDirectory $name) -ErrorAction SilentlyContinue }

$ca = New-Authority 'aks-ingress-poc CA'
$server = New-Leaf $Hostname $ca $serverAuthentication $Hostname
$client = New-Leaf 'aks-ingress-poc client' $ca $clientAuthentication
$rogueCa = New-Authority 'aks-ingress-poc rogue CA'
$rogueClient = New-Leaf 'aks-ingress-poc rogue client' $rogueCa $clientAuthentication
$origin2 = New-Leaf $Pattern2Hostname $ca $serverAuthentication $Pattern2Hostname
$ingress2 = New-Leaf $Pattern2IngressHostname $ca $serverAuthentication $Pattern2IngressHostname
$origin2Password = New-Password
$origin3 = New-Leaf $Pattern3Hostname $ca $serverAuthentication $Pattern3Hostname
$origin3Password = New-Password
$ingress3 = New-Leaf $Pattern3IngressHostname $ca $serverAuthentication $Pattern3IngressHostname
$apimClient = New-Leaf 'aks-ingress-poc API Management client' $ca $clientAuthentication $ApimClientName
$apimClientPassword = New-Password

Save-File 'ca.crt' (Get-CertificatePem $ca.Certificate)
Save-File 'server.crt' (Get-CertificatePem $server.Certificate)
Save-File 'server.key' (Get-KeyPem $server.Key)
Save-File 'client.pem' ((Get-CertificatePem $client.Certificate) + (Get-KeyPem $client.Key))
Save-File 'rogue-ca.crt' (Get-CertificatePem $rogueCa.Certificate)
Save-File 'rogue-client.pem' ((Get-CertificatePem $rogueClient.Certificate) + (Get-KeyPem $rogueClient.Key))
Save-File 'pattern-2-origin.crt' (Get-CertificatePem $origin2.Certificate)
[IO.File]::WriteAllBytes((Join-Path $OutputDirectory 'pattern-2-origin.pfx'), (Get-Pfx $origin2 $ca $origin2Password))
Save-File 'pattern-2-origin.pfx.password' $origin2Password
Save-File 'pattern-2-ingress.crt' (Get-CertificatePem $ingress2.Certificate)
Save-File 'pattern-2-ingress.key' (Get-KeyPem $ingress2.Key)
Save-File 'pattern-3-origin.crt' (Get-CertificatePem $origin3.Certificate)
[IO.File]::WriteAllBytes((Join-Path $OutputDirectory 'pattern-3-origin.pfx'), (Get-Pfx $origin3 $ca $origin3Password))
Save-File 'pattern-3-origin.pfx.password' $origin3Password
# With the CA certificate after it: API Management knows its issuer only by thumbprint.
Save-File 'pattern-3-ingress.crt' ((Get-CertificatePem $ingress3.Certificate) + (Get-CertificatePem $ca.Certificate))
Save-File 'pattern-3-ingress.key' (Get-KeyPem $ingress3.Key)
Save-File 'apim-client.pem' ((Get-CertificatePem $apimClient.Certificate) + (Get-KeyPem $apimClient.Key))
[IO.File]::WriteAllBytes((Join-Path $OutputDirectory 'apim-client.pfx'), (Get-Pfx $apimClient $null $apimClientPassword))
Save-File 'apim-client.pfx.password' $apimClientPassword

Write-Host "Wrote new certificates for $($namedCertificates.Values -join ', ') to $OutputDirectory"
