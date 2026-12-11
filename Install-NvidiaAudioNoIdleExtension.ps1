<#
.SYNOPSIS
    Installs a permanent Windows PnP Extension INF that disables aggressive idle
    power states on NVIDIA High Definition Audio (HDMI/DP) devices.

.DESCRIPTION
    NVIDIA's nvhda.inf hardcodes 4-second AC/DC idle timeouts and D3 sleep under
    HKR\PowerSettings, which resets on every NVIDIA driver update.

    This script creates, catalogs (via native wintrust.dll), self-signs, and
    installs a codeless Windows PnP Extension INF (Class = Extension) targeting
    NVIDIA HD Audio devices. Windows PnP automatically applies matching Extension
    INFs after the base driver INF on every future driver install or update.

    Zero external dependencies (no WDK, Inf2Cat, or SignTool required).

.PARAMETER PackageDir
    Directory where the generated .inf, .cat, and .cer files are stored.
    Defaults to C:\ProgramData\NvidiaAudioNoIdleExtension.

.PARAMETER IdleMode
    Zero (default): sets ConservationIdleTime, PerformanceIdleTime, and
    IdlePowerState all to 00,00,00,00 (spec-canonical PortCls idle-timer
    disable + D0).
    MaxTimeout: sets ConservationIdleTime and PerformanceIdleTime to
    FF,FF,FF,FF and IdlePowerState to 00,00,00,00 (D0).

.PARAMETER CertSubject
    Subject name for the local self-signed code-signing certificate.

.PARAMETER LogPath
    Optional log file path (useful when launched via elevated Start-Process).

.EXAMPLE
    .\Install-NvidiaAudioNoIdleExtension.ps1

.EXAMPLE
    .\Install-NvidiaAudioNoIdleExtension.ps1 -IdleMode MaxTimeout
#>
[CmdletBinding()]
param(
    [string]$PackageDir = 'C:\ProgramData\NvidiaAudioNoIdleExtension',
    [ValidateSet('Zero', 'MaxTimeout')]
    [string]$IdleMode = 'Zero',
    [string]$CertSubject = 'CN=Local NVIDIA HDMI Audio Extension',
    [string]$LogPath = ''
)

$ErrorActionPreference = 'Stop'

if ($LogPath) {
    $logDir = Split-Path -Parent $LogPath
    if ($logDir -and -not (Test-Path $logDir)) {
        New-Item -ItemType Directory -Path $logDir -Force | Out-Null
    }
    Start-Transcript -Path $LogPath -Force | Out-Null
}

try {
    # 1. Require Administrator privileges
    $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
        [Security.Principal.WindowsBuiltInRole]::Administrator
    )
    if (-not $isAdmin) {
        throw 'This script must be run from an elevated (Administrator) PowerShell session.'
    }

    $infFileName = 'nvhda_no_idle.inf'
    $catFileName = 'nvhda_no_idle.cat'
    $extensionId = '{8D7C4A2B-6F19-4E3A-9C51-7B2E4F1D8A90}'

    Write-Host '=== NVIDIA HDMI Audio No-Idle Extension INF Installer ===' -ForegroundColor Cyan
    Write-Host "PackageDir : $PackageDir"
    Write-Host "IdleMode   : $IdleMode"

    # 2. Discover NVIDIA HD Audio PnP devices and Hardware IDs
    $nvDevices = @(Get-PnpDevice -Class MEDIA -ErrorAction SilentlyContinue | Where-Object {
        $_.InstanceId -like 'HDAUDIO\FUNC_01*VEN_10DE*' -or $_.FriendlyName -eq 'NVIDIA High Definition Audio'
    })

    $targetIds = [System.Collections.Generic.List[string]]::new()
    foreach ($dev in $nvDevices) {
        Write-Host "Detected device: $($dev.FriendlyName) [$($dev.InstanceId)]"
        $hwids = (Get-PnpDeviceProperty -InstanceId $dev.InstanceId -KeyName 'DEVPKEY_Device_HardwareIds' -ErrorAction SilentlyContinue).Data
        foreach ($id in $hwids) {
            if ($id -and $id -like 'HDAUDIO\FUNC_01*VEN_10DE*' -and -not $targetIds.Contains($id)) {
                $targetIds.Add($id)
            }
        }
        $compatIds = (Get-PnpDeviceProperty -InstanceId $dev.InstanceId -KeyName 'DEVPKEY_Device_CompatibleIds' -ErrorAction SilentlyContinue).Data
        foreach ($id in $compatIds) {
            if ($id -and $id -match '^HDAUDIO\\FUNC_01&VEN_10DE&DEV_[0-9A-Fa-f]{4}$' -and -not $targetIds.Contains($id)) {
                $targetIds.Add($id)
            }
        }
    }

    # Always include the generic NVIDIA HDAUDIO compatible ID so it survives GPU swaps or works pre-driver-install
    $genericId = 'HDAUDIO\FUNC_01&VEN_10DE'
    if (-not $targetIds.Contains($genericId)) {
        $targetIds.Add($genericId)
    }

    Write-Host 'Target Hardware/Compatible IDs:'
    foreach ($id in $targetIds) { Write-Host "  - $id" }

    # 3. Clean up any previously staged copies of nvhda_no_idle.inf in Driver Store
    Write-Host 'Checking Driver Store for existing nvhda_no_idle.inf packages...'
    $enumOut = pnputil /enum-drivers 2>&1
    $currentPub = $null
    $oldPublished = [System.Collections.Generic.List[string]]::new()
    foreach ($line in $enumOut) {
        if ($line -match 'Published Name\s*:\s*(oem\d+\.inf)') {
            $currentPub = $Matches[1]
        } elseif ($line -match 'Original Name\s*:\s*(.+)$') {
            $orig = $Matches[1].Trim()
            if ($orig -ieq $infFileName -and $currentPub) {
                $oldPublished.Add($currentPub)
            }
        }
    }
    foreach ($pub in $oldPublished) {
        Write-Host "Removing previous staged Extension INF: $pub"
        pnputil /delete-driver $pub /uninstall /force | Out-Host
    }

    # 4. Ensure local self-signed Code Signing Certificate exists and is trusted
    Write-Host "Checking local Code Signing Certificate ($CertSubject)..."
    $cert = Get-ChildItem 'Cert:\LocalMachine\My' | Where-Object {
        $_.Subject -eq $CertSubject -and $_.HasPrivateKey -and $_.NotAfter -gt (Get-Date).AddYears(1)
    } | Sort-Object NotAfter -Descending | Select-Object -First 1

    if (-not $cert) {
        Write-Host 'Creating new 20-year self-signed Code Signing Certificate...'
        $cert = New-SelfSignedCertificate `
            -Type CodeSigningCert `
            -Subject $CertSubject `
            -FriendlyName 'Local NVIDIA HDMI Audio Extension Signing Cert' `
            -KeyExportPolicy Exportable `
            -KeyLength 2048 `
            -HashAlgorithm SHA256 `
            -NotAfter (Get-Date).AddYears(20) `
            -CertStoreLocation 'Cert:\LocalMachine\My'
    }
    Write-Host "Using certificate thumbprint: $($cert.Thumbprint)"

    if (-not (Test-Path $PackageDir)) {
        New-Item -ItemType Directory -Path $PackageDir -Force | Out-Null
    }
    $cerPath = Join-Path $PackageDir 'nvhda_no_idle_cert.cer'
    Export-Certificate -Cert $cert -FilePath $cerPath -Force | Out-Null

    foreach ($storePath in @('Cert:\LocalMachine\Root', 'Cert:\LocalMachine\TrustedPublisher')) {
        $existing = Get-ChildItem $storePath | Where-Object { $_.Thumbprint -eq $cert.Thumbprint }
        if (-not $existing) {
            Write-Host "Importing certificate into $storePath..."
            Import-Certificate -FilePath $cerPath -CertStoreLocation $storePath | Out-Null
        }
    }

    # 5. Write Extension INF
    $idleBytes = if ($IdleMode -eq 'Zero') { '00,00,00,00' } else { 'ff,ff,ff,ff' }
    $dateStr = (Get-Date).ToString('MM/dd/yyyy')
    $modelLines = ($targetIds | ForEach-Object { "%Device.ExtensionDesc% = NVHDA_NoIdle_Install, $_" }) -join "`r`n"

    $infContent = @"
[Version]
Signature   = "`$WINDOWS NT`$"
Class       = Extension
ClassGuid   = {e2f84ce7-8efa-411c-aa69-97454ca4cb57}
Provider    = %ProviderName%
ExtensionId = $extensionId
CatalogFile = $catFileName
DriverVer   = $dateStr,1.0.0.1
PnpLockdown = 1

[Manufacturer]
%ProviderName% = DeviceExtensions, NTamd64.10.0

[DeviceExtensions.NTamd64.10.0]
$modelLines

[NVHDA_NoIdle_Install]
AddReg = NVHDA_NoIdle.AddReg

[NVHDA_NoIdle.AddReg]
HKR,PowerSettings,ConservationIdleTime,%REG_BINARY%,$idleBytes
HKR,PowerSettings,PerformanceIdleTime,%REG_BINARY%,$idleBytes
HKR,PowerSettings,IdlePowerState,%REG_BINARY%,00,00,00,00

[Strings]
ProviderName         = "Local Audio Override"
Device.ExtensionDesc = "NVIDIA HDMI Audio Disable Idle Power States Extension"
REG_BINARY           = 0x00000001
"@

    $infPath = Join-Path $PackageDir $infFileName
    $catPath = Join-Path $PackageDir $catFileName
    $cdfPath = Join-Path $PackageDir 'nvhda_no_idle.cdf'

    [IO.File]::WriteAllText($infPath, $infContent, [Text.Encoding]::ASCII)
    Write-Host "Wrote Extension INF: $infPath"

    # 6. Build SHA-256 Driver Catalog (.cat) via native wintrust.dll (no WDK needed)
    $catAttrLines = [System.Collections.Generic.List[string]]::new()
    $catAttrLines.Add('CATATTR1=0x10010001:OSAttr:2:10.0')
    $catAttrLines.Add('CATATTR2=0x10010001:OS:10_X64')
    $idx = 3
    $hwidIdx = 1
    foreach ($id in $targetIds) {
        $catAttrLines.Add("CATATTR$idx=0x10010001:HWID$($hwidIdx):$($id.ToLowerInvariant())")
        $idx++
        $hwidIdx++
    }

    $cdfContent = @"
[CatalogHeader]
Name=$catFileName
ResultDir=$PackageDir
PublicVersion=0x0000001
EncodingType=0x00010001
CatalogVersion=2
HashAlgorithms=SHA256
$($catAttrLines -join "`r`n")

[CatalogFiles]
<hash>$infFileName=$infPath
<hash>$($infFileName)ATTR1=0x10010001:File:$infFileName
<hash>$($infFileName)ATTR2=0x10010001:OSAttr:2:10.0
"@

    [IO.File]::WriteAllText($cdfPath, $cdfContent, [Text.Encoding]::ASCII)

    if (-not ('NvAudioCatBuilder' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;

public static class NvAudioCatBuilder {
    public delegate void PFN_CDF_PARSE_ERROR_CALLBACK(
        uint dwErrorArea,
        uint dwLocalError,
        [MarshalAs(UnmanagedType.LPWStr)] string pwszLine
    );

    [StructLayout(LayoutKind.Sequential)]
    public struct CRYPTCATCDF {
        public uint cbStruct;
        public IntPtr hFile;
        public uint dwCurFilePos;
        public uint dwLastMemberOffset;
        public int fEOF;
        public IntPtr pwszResultDir;
        public IntPtr hCATStore;
    }

    [DllImport("wintrust.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    public static extern IntPtr CryptCATCDFOpen(string pwszFilePath, PFN_CDF_PARSE_ERROR_CALLBACK pfnParseError);

    [DllImport("wintrust.dll", SetLastError = true)]
    public static extern bool CryptCATCDFClose(IntPtr pCDF);

    [DllImport("wintrust.dll", SetLastError = true)]
    public static extern bool CryptCATPersistStore(IntPtr hCatalog);

    [DllImport("wintrust.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    public static extern IntPtr CryptCATCDFEnumCatAttributes(IntPtr pCDF, IntPtr pPrevAttr, PFN_CDF_PARSE_ERROR_CALLBACK pfnParseError);

    [DllImport("wintrust.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    public static extern IntPtr CryptCATCDFEnumMembersByCDFTagEx(
        IntPtr pCDF,
        IntPtr pwszPrevCDFTag,
        PFN_CDF_PARSE_ERROR_CALLBACK pfnParseError,
        ref IntPtr ppMember,
        bool fContinueOnError,
        IntPtr pvReserved
    );

    [DllImport("wintrust.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    public static extern IntPtr CryptCATCDFEnumAttributesWithCDFTag(
        IntPtr pCDF,
        IntPtr pwszMemberTag,
        IntPtr pMember,
        IntPtr pPrevAttr,
        PFN_CDF_PARSE_ERROR_CALLBACK pfnParseError
    );

    public static void BuildFromCdf(string cdfPath) {
        var errors = new List<string>();
        PFN_CDF_PARSE_ERROR_CALLBACK cb = (area, err, line) => {
            errors.Add(string.Format("CDF Error area=0x{0:X} err=0x{1:X} line={2}", area, err, line));
        };

        IntPtr pCdf = CryptCATCDFOpen(cdfPath, cb);
        if (pCdf == IntPtr.Zero) {
            throw new Exception("CryptCATCDFOpen failed with Win32 error " + Marshal.GetLastWin32Error());
        }
        try {
            IntPtr pAttr = IntPtr.Zero;
            while ((pAttr = CryptCATCDFEnumCatAttributes(pCdf, pAttr, cb)) != IntPtr.Zero) {}

            IntPtr pTag = IntPtr.Zero;
            IntPtr pMember = IntPtr.Zero;
            while ((pTag = CryptCATCDFEnumMembersByCDFTagEx(pCdf, pTag, cb, ref pMember, false, IntPtr.Zero)) != IntPtr.Zero) {
                IntPtr pMemAttr = IntPtr.Zero;
                while ((pMemAttr = CryptCATCDFEnumAttributesWithCDFTag(pCdf, pTag, pMember, pMemAttr, cb)) != IntPtr.Zero) {}
            }

            if (errors.Count > 0) {
                throw new Exception(string.Join(Environment.NewLine, errors));
            }

            var cdf = Marshal.PtrToStructure<CRYPTCATCDF>(pCdf);
            if (!CryptCATPersistStore(cdf.hCATStore)) {
                throw new Exception("CryptCATPersistStore failed with Win32 error " + Marshal.GetLastWin32Error());
            }
        } finally {
            CryptCATCDFClose(pCdf);
        }
    }
}
'@
    }

    if (Test-Path $catPath) { Remove-Item $catPath -Force }
    [NvAudioCatBuilder]::BuildFromCdf($cdfPath)
    Remove-Item $cdfPath -Force -ErrorAction SilentlyContinue

    if (-not (Test-Path $catPath)) {
        throw "Catalog file was not created at $catPath"
    }
    Write-Host "Built SHA-256 catalog: $catPath"

    # 7. Authenticode-sign the catalog file
    $sig = Set-AuthenticodeSignature -FilePath $catPath -Certificate $cert -HashAlgorithm SHA256
    if ($sig.Status -ne 'Valid') {
        throw "Catalog signature status is '$($sig.Status)': $($sig.StatusMessage)"
    }
    Write-Host "Signed catalog successfully (Status: $($sig.Status))."

    # 8. Stage and install the Extension INF via PnPUtil
    Write-Host 'Installing Extension INF via pnputil...'
    $pnpOutput = pnputil /add-driver $infPath /install 2>&1
    $pnpExit = $LASTEXITCODE
    $pnpOutput | Out-Host

    # 0 = Success, 259 = No more data / already installed, 3010 = Success (reboot required)
    if ($pnpExit -notin @(0, 259, 3010)) {
        throw "pnputil /add-driver /install failed with exit code $pnpExit"
    }

    # 9. Verify attachment and live registry PowerSettings
    Write-Host ''
    Write-Host '=== Verification ===' -ForegroundColor Green
    $nvDevices = @(Get-PnpDevice -Class MEDIA -ErrorAction SilentlyContinue | Where-Object {
        $_.InstanceId -like 'HDAUDIO\FUNC_01*VEN_10DE*' -or $_.FriendlyName -eq 'NVIDIA High Definition Audio'
    })

    foreach ($dev in $nvDevices) {
        $drvKey = (Get-PnpDeviceProperty -InstanceId $dev.InstanceId -KeyName 'DEVPKEY_Device_Driver' -ErrorAction SilentlyContinue).Data
        $baseInf = (Get-PnpDeviceProperty -InstanceId $dev.InstanceId -KeyName 'DEVPKEY_Device_DriverInfPath' -ErrorAction SilentlyContinue).Data
        $extInfs = (Get-PnpDeviceProperty -InstanceId $dev.InstanceId -KeyName 'DEVPKEY_Device_DriverExtendedInfs' -ErrorAction SilentlyContinue).Data

        Write-Host "Device        : $($dev.FriendlyName) ($($dev.Status))"
        Write-Host "InstanceId    : $($dev.InstanceId)"
        Write-Host "Base INF      : $baseInf"
        Write-Host "Extension INFs: $($extInfs -join ', ')"
        Write-Host "DriverKey     : $drvKey"

        if ($drvKey) {
            $psReg = "HKLM:\SYSTEM\CurrentControlSet\Control\Class\$drvKey\PowerSettings"
            if (Test-Path $psReg) {
                $ps = Get-ItemProperty $psReg
                foreach ($valName in @('ConservationIdleTime', 'PerformanceIdleTime', 'IdlePowerState')) {
                    $hex = if ($ps.$valName) { ($ps.$valName | ForEach-Object { '{0:X2}' -f $_ }) -join ' ' } else { '<missing>' }
                    Write-Host ("  {0,-22}: {1}" -f $valName, $hex)
                }
            } else {
                Write-Warning "PowerSettings key not found at $psReg"
            }
        }
    }

    if ($pnpExit -eq 3010) {
        Write-Warning 'PnPUtil reported a reboot is required to complete device restart.'
    }

    Write-Host ''
    Write-Host 'Done! Windows PnP will automatically re-apply this Extension INF after future NVIDIA driver updates.' -ForegroundColor Green
} finally {
    if ($LogPath) {
        Stop-Transcript | Out-Null
    }
}
