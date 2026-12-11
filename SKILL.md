---
name: nvidia-hdmi-no-idle
description: >-
  Permanently disables NVIDIA High Definition Audio (HDMI/DP) aggressive idle
  power states (4s ConservationIdleTime/PerformanceIdleTime and D3 sleep) by
  building, self-signing, and installing a codeless Windows PnP Extension INF
  (Class = Extension) with zero external dependencies (no WDK/Inf2Cat/SignTool).
  Use this skill when setting up a new Windows 10/11 PC with an NVIDIA GPU
  connected to an HDMI AVR/receiver/TV, auditing whether the override is bound,
  or removing the Extension INF cleanly.
---

# NVIDIA HDMI Audio No-Idle Extension INF

NVIDIA's `nvhda.inf` writes 4-second idle timers (`04 00 00 00`) and `D3` sleep
(`03 00 00 00`) to `HKR\PowerSettings` on every driver install, causing 3-6 second
audio wake delays on HDMI AVRs and receivers.

This skill installs a codeless Windows PnP **Extension INF** (`nvhda_no_idle.inf`,
`Class = Extension`) signed with a local trusted code-signing certificate and
packaged with a SHA-256 `.cat` generated via native `wintrust.dll`. Windows PnP
automatically layers this Extension INF immediately after `nvhda.inf` on every
future NVIDIA driver update—working with Secure Boot enabled and requiring no
WDK tools.

## Scripts

- **Install / Update:** [Install-NvidiaAudioNoIdleExtension.ps1](./Install-NvidiaAudioNoIdleExtension.ps1)
- **Uninstall / Rollback:** [Uninstall-NvidiaAudioNoIdleExtension.ps1](./Uninstall-NvidiaAudioNoIdleExtension.ps1)

## Applying the Fix on a PC

1. Run the installer script from an **elevated (Administrator)** PowerShell
   session (or launch elevated via `Start-Process -Verb RunAs` with `-LogPath`
   to capture output):
   ```powershell
   powershell.exe -NoProfile -ExecutionPolicy Bypass -File ".\Install-NvidiaAudioNoIdleExtension.ps1"
   ```
   - Defaults to `-IdleMode Zero` (`ConservationIdleTime = 00 00 00 00`,
     `PerformanceIdleTime = 00 00 00 00`, `IdlePowerState = 00 00 00 00`),
     the spec-canonical PortCls idle-timer disable.
   - Pass `-IdleMode MaxTimeout` to use `FF FF FF FF` for the idle timers and
     `00 00 00 00` for `IdlePowerState`.
   - Generated artifacts (`.inf`, `.cat`, `.cer`) are saved to
     `C:\ProgramData\NvidiaAudioNoIdleExtension` by default (`-PackageDir`).

2. What the script does automatically:
   - Detects any installed NVIDIA HD Audio PnP devices (`HDAUDIO\FUNC_01*VEN_10DE*`)
     and targets their specific Hardware IDs **plus** the generic compatible ID
     `HDAUDIO\FUNC_01&VEN_10DE` (so it survives GPU swaps or pre-driver installs).
   - Removes any previously staged `nvhda_no_idle.inf` from the Driver Store so
     re-runs are idempotent.
   - Creates/reuses a 20-year local self-signed Code Signing certificate
     (`CN=Local NVIDIA HDMI Audio Extension`) and imports it into
     `Cert:\LocalMachine\Root` and `Cert:\LocalMachine\TrustedPublisher`.
   - Builds a Version 2 SHA-256 `.cat` catalog using native `wintrust.dll`
     (`CryptCATCDFOpen` / `CryptCATPersistStore`) and Authenticode-signs it.
   - Stages and binds the package via `pnputil /add-driver ... /install`.

## Verification Checklist

Confirm all three checks pass after installation:

1. **Extension INF is bound to the NVIDIA HD Audio device:**
   ```powershell
   $dev = Get-PnpDevice -Class MEDIA | Where-Object { $_.InstanceId -like 'HDAUDIO\FUNC_01*VEN_10DE*' }
   Get-PnpDeviceProperty -InstanceId $dev.InstanceId -KeyName 'DEVPKEY_Device_DriverInfPath','DEVPKEY_Device_DriverExtendedInfs','DEVPKEY_Device_Driver'
   ```
   `DEVPKEY_Device_DriverExtendedInfs` must list the published `oemXX.inf` for `nvhda_no_idle.inf`.

2. **Live `PowerSettings` registry values match:**
   ```powershell
   $drvKey = (Get-PnpDeviceProperty -InstanceId $dev.InstanceId -KeyName 'DEVPKEY_Device_Driver').Data
   Get-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Control\Class\$drvKey\PowerSettings"
   ```
   Expect `ConservationIdleTime` = `0 0 0 0` (`00 00 00 00`),
   `PerformanceIdleTime` = `0 0 0 0`, and `IdlePowerState` = `0 0 0 0`
   (or `255 255 255 255` for the idle times if `-IdleMode MaxTimeout` was used).

3. **PnP layering order in `C:\Windows\INF\setupapi.dev.log`:**
   Confirm `{Configure Driver Package: ...\nvhda.inf}` runs first, followed
   immediately by `{Configure Driver Package: ...\nvhda_no_idle.inf}` with
   `[Exit status: SUCCESS]`.

4. **Reboot if requested:** If audio was active during installation, PnPUtil
   returns exit code `3010` (`CR_REMOVE_VETOED`). The registry values are already
   written; a reboot (or restarting the device when idle) finishes the live
   driver reload.

## Uninstalling

Run from an elevated PowerShell session:
```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File ".\Uninstall-NvidiaAudioNoIdleExtension.ps1" -RemoveCertificate
```

## Notes & Guardrails

- **No kernel code / Secure Boot compatible:** Because this is a codeless
  Extension INF (`AddReg` only, no `.sys` binary), Windows PnP validates it via
  `LocalMachine\Root` + `LocalMachine\TrustedPublisher` without requiring
  `testsigning` or disabling Secure Boot.
- **Stable `ExtensionId`:** Keep `ExtensionId = {8D7C4A2B-6F19-4E3A-9C51-7B2E4F1D8A90}`
  unchanged when updating the INF so Windows PnP treats new versions as updates
  to the same extension rather than stacking separate extensions.
- **Portability:** Copying either this entire skill folder (for Antigravity) or
  just `Install-NvidiaAudioNoIdleExtension.ps1` alone is sufficient to apply the
  fix on any other Windows 10/11 x64 PC.
