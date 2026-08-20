[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$ServerIp = "192.168.20.36"
$ServerHost = "codexmanager.tools.home.arpa"
$CertPath = Join-Path $PSScriptRoot "CaddyLocalRootCA.crt"
$HostsPath = Join-Path $env:SystemRoot "System32\drivers\etc\hosts"

function Test-IsAdministrator {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

if (-not (Test-IsAdministrator)) {
    $arguments = @(
        "-NoLogo",
        "-NoProfile",
        "-ExecutionPolicy", "Bypass",
        "-File", ('"' + $PSCommandPath + '"')
    )
    Start-Process powershell.exe -Verb RunAs -ArgumentList $arguments
    exit 0
}

if (-not (Test-Path -LiteralPath $CertPath -PathType Leaf)) {
    throw "Missing root certificate: $CertPath"
}

$certificate = New-Object Security.Cryptography.X509Certificates.X509Certificate2($CertPath)
if ($certificate.NotAfter -le (Get-Date)) {
    throw "The bundled root certificate has expired."
}

$timestamp = Get-Date -Format "yyyyMMdd-HHmmss"
$hostsBackup = "$HostsPath.codexmanager-backup.$timestamp"
Copy-Item -LiteralPath $HostsPath -Destination $hostsBackup -Force

$lines = [System.IO.File]::ReadAllLines($HostsPath)
$filtered = New-Object System.Collections.Generic.List[string]
foreach ($line in $lines) {
    $trimmed = $line.TrimStart()
    if ($trimmed.StartsWith("#")) {
        $filtered.Add($line)
        continue
    }

    $content = ($line -split '#', 2)[0]
    $parts = @($content -split '\s+' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    if ($parts -contains $ServerHost) {
        continue
    }
    $filtered.Add($line)
}
$filtered.Add("$ServerIp $ServerHost")
[System.IO.File]::WriteAllLines($HostsPath, $filtered, (New-Object Text.UTF8Encoding($false)))

$store = New-Object Security.Cryptography.X509Certificates.X509Store("Root", "LocalMachine")
try {
    $store.Open([Security.Cryptography.X509Certificates.OpenFlags]::ReadWrite)
    $existing = @($store.Certificates | Where-Object { $_.Thumbprint -eq $certificate.Thumbprint })
    if ($existing.Count -eq 0) {
        $store.Add($certificate)
    }
}
finally {
    $store.Close()
}

Clear-DnsClientCache
$resolved = [Net.Dns]::GetHostAddresses($ServerHost) | ForEach-Object { $_.IPAddressToString }
if ($resolved -notcontains $ServerIp) {
    throw "Hosts verification failed. Resolved addresses: $($resolved -join ', ')"
}

$response = Invoke-WebRequest -UseBasicParsing -Uri "https://$ServerHost/__auth_status" -TimeoutSec 10
if ($response.StatusCode -ne 200) {
    throw "HTTPS verification failed with status $($response.StatusCode)."
}

Write-Host ""
Write-Host "CodexManager client environment installed." -ForegroundColor Green
Write-Host "Hosts: $ServerHost -> $ServerIp"
Write-Host "HTTPS: trusted certificate, service returned 200"
Write-Host "Hosts backup: $hostsBackup"
Write-Host ""
Write-Host "Next: run CodexKeyTool.cmd and enter this PC's Platform Key."
Read-Host "Press Enter to close"
