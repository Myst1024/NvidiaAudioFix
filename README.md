# NVIDIA HDMI Audio No-Idle Fix (Windows PnP Extension INF)

Permanently defeats aggressive idle power-saving states (`ConservationIdleTime`, `PerformanceIdleTime`, and `D3` sleep) on NVIDIA High Definition Audio (HDMI / DisplayPort) devices in Windows 10 and Windows 11—**without** re-applying registry edits after every NVIDIA driver update, **without** silent-audio keepalive hacks, **without** disabling Secure Boot, and **without** installing the Windows Driver Kit (WDK).

## The Problem

NVIDIA's `nvhda.inf` hardcodes aggressive 4-second AC/DC idle timeouts and `D3` sleep under the audio device's PortCls `PowerSettings` registry key:

```ini
HKR,PowerSettings,ConservationIdleTime,1,04,00,00,00
HKR,PowerSettings,PerformanceIdleTime,1,04,00,00,00
HKR,PowerSettings,IdlePowerState,1,03,00,00,00
```

When connected to an HDMI AV receiver, soundbar, or TV, letting the HDMI audio codec enter `D3` after brief silence forces a fresh HDMI audio handshake when playback resumes—resulting in a noticeable 3–6 second dropout or clipped audio at the start of playback.

Manual edits under `HKLM\SYSTEM\CurrentControlSet\Control\Class\{4d36e96c-e325-11ce-bfc1-08002be10318}\XXXX\PowerSettings` fix the issue, but every NVIDIA driver update overwrites them (and can also shift the `XXXX` subkey index).

## How This Fix Works

Windows 10/11 supports **PnP Extension INFs** (`Class = Extension`) specifically designed to layer configuration overrides on top of a vendor's base driver package.

[Install-NvidiaAudioNoIdleExtension.ps1](./Install-NvidiaAudioNoIdleExtension.ps1) builds and installs a codeless Extension INF (`nvhda_no_idle.inf`) with zero external dependencies:

1. **Detects NVIDIA HD Audio devices** (`HDAUDIO\FUNC_01*VEN_10DE*`) and targets their specific Hardware IDs plus the generic compatible ID `HDAUDIO\FUNC_01&VEN_10DE` (so it continues matching even if you upgrade or swap GPUs).
2. **Generates a SHA-256 Driver Catalog (`.cat`)** natively via Windows' built-in `wintrust.dll` (`CryptCATCDFOpen` / `CryptCATPersistStore`)—no WDK, `Inf2Cat.exe`, or `SignTool.exe` required.
3. **Self-signs the catalog** using a locally generated 20-year Code Signing certificate imported into `Cert:\LocalMachine\Root` and `Cert:\LocalMachine\TrustedPublisher`. Because the Extension INF is codeless (registry-only `AddReg`, no kernel `.sys` binary), it works with **Secure Boot enabled** and `testsigning` off.
4. **Stages and binds the package** via `pnputil /add-driver ... /install`.

Whenever you install or update NVIDIA drivers in the future, Windows PnP executes `nvhda.inf` first and immediately layers `nvhda_no_idle.inf` over it inside the same atomic PnP transaction—keeping `PowerSettings` permanently disabled both before and after reboot.

## Usage

### Install

Run from an **elevated (Administrator) PowerShell** prompt:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Install-NvidiaAudioNoIdleExtension.ps1
```

#### Options

- **`-IdleMode Zero`** *(default)* — Sets `ConservationIdleTime`, `PerformanceIdleTime`, and `IdlePowerState` all to `00 00 00 00`. Per Microsoft's `PortCls` / `PoRegisterDeviceForIdleDetection` specification, `0` explicitly disables the idle inactivity timer and `0` (`D0`) acts as a guardrail against `D3` transitions.
- **`-IdleMode MaxTimeout`** — Sets `ConservationIdleTime` and `PerformanceIdleTime` to `FF FF FF FF` and `IdlePowerState` to `00 00 00 00`.
- **`-PackageDir <path>`** — Directory for the generated `.inf`, `.cat`, and `.cer` files (defaults to `C:\ProgramData\NvidiaAudioNoIdleExtension`).

> **Note:** If audio is actively in use during installation, `pnputil` will note that a reboot is required to reload the live device instance (`CR_REMOVE_VETOED`). The registry values are already updated and take effect immediately on the next device restart or reboot.

### Verify

Run in PowerShell to confirm the Extension INF is bound and the live `PowerSettings` values are applied:

```powershell
$dev = Get-PnpDevice -Class MEDIA | Where-Object { $_.InstanceId -like 'HDAUDIO\FUNC_01*VEN_10DE*' }
Get-PnpDeviceProperty -InstanceId $dev.InstanceId -KeyName `
    'DEVPKEY_Device_DriverInfPath', 'DEVPKEY_Device_DriverExtendedInfs', 'DEVPKEY_Device_Driver'

$drvKey = (Get-PnpDeviceProperty -InstanceId $dev.InstanceId -KeyName 'DEVPKEY_Device_Driver').Data
Get-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Control\Class\$drvKey\PowerSettings"
```

You can also inspect `C:\Windows\INF\setupapi.dev.log` to see `nvhda.inf` run followed immediately by `nvhda_no_idle.inf` with `[Exit status: SUCCESS]`.

### Uninstall / Rollback

Run from an **elevated (Administrator) PowerShell** prompt:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Uninstall-NvidiaAudioNoIdleExtension.ps1 -RemoveCertificate
```

## Agent Skill

This repository also includes [SKILL.md](./SKILL.md), so it can be cloned directly into an agent skills directory (e.g., `~/.gemini/config/skills/nvidia-hdmi-no-idle`) to apply, audit, or uninstall the fix automatically on other Windows PCs.

## Notes on Power Consumption

- Keeping the GPU's HDA audio sub-function in `D0` on a desktop PC already driving an HDMI display draws negligible power (well under 1 W); the HDMI video transmitter is already active.
- On **hybrid/Optimus laptops**, keeping the dGPU audio function in `D0` can prevent the discrete GPU from entering RTD3 (`D3cold`) on battery. This fix is intended primarily for desktop PCs connected to HDMI AVRs, receivers, soundbars, or TVs.
- System-wide sleep and hibernate (`S3`/`S4`/Modern Standby) are unaffected.

## License

[MIT](./LICENSE)
