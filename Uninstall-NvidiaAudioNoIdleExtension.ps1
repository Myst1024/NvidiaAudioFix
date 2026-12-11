<#
.SYNOPSIS
    Removes the NVIDIA HDMI Audio No-Idle PnP Extension INF and optionally
    removes the local self-signed signing certificate and package folder.
#>
[CmdletBinding()]
param(
    [string]$PackageDir = 'C:\ProgramData\NvidiaAudioNoIdleExtension',
    [string]$CertSubject = 'CN=Local NVIDIA HDMI Audio Extension',
    [switch]$RemoveCertificate
)

$ErrorActionPreference = 'Stop'

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator
)
if (-not $isAdmin) {
    throw 'This script must be run from an elevated (Administrator) PowerShell session.'
}

$infFileName = 'nvhda_no_idle.inf'
$enumOut = pnputil /enum-drivers 2>&1
$currentPub = $null
$removedAny = $false

foreach ($line in $enumOut) {
    if ($line -match 'Published Name\s*:\s*(oem\d+\.inf)') {
        $currentPub = $Matches[1]
    } elseif ($line -match 'Original Name\s*:\s*(.+)$') {
        if ($Matches[1].Trim() -ieq $infFileName -and $currentPub) {
            Write-Host "Deleting staged Extension INF: $currentPub"
            pnputil /delete-driver $currentPub /uninstall /force | Out-Host
            $removedAny = $true
        }
    }
}

if (-not $removedAny) {
    Write-Host 'No staged nvhda_no_idle.inf package found in Driver Store.'
}

if ($RemoveCertificate) {
    foreach ($store in @('Cert:\LocalMachine\My', 'Cert:\LocalMachine\Root', 'Cert:\LocalMachine\TrustedPublisher')) {
        Get-ChildItem $store | Where-Object { $_.Subject -eq $CertSubject } | ForEach-Object {
            Write-Host "Removing certificate $($_.Thumbprint) from $store"
            Remove-Item $_.PSPath -Force
        }
    }
}

if (Test-Path $PackageDir) {
    Write-Host "Removing package directory: $PackageDir"
    Remove-Item $PackageDir -Recurse -Force
}

Write-Host 'Uninstall complete. Re-installing or updating the NVIDIA HD Audio driver will restore default PowerSettings.'
