# Reset USB Root Hub(s) on Windows (soft USB bus reset without reboot or replug).
# Uses only Windows built-in pnputil.exe — no Python, no extra PowerShell/Python modules.
#
# WARNING: All devices on the affected USB host controller will disconnect briefly
#          (keyboard, mouse, other USB devices).
#
# Usage:
#   .\reset-usb-root-hub.ps1 -ListOnly
#   .\reset-usb-root-hub.ps1
#   .\reset-usb-root-hub.ps1 -InstanceId "USB\ROOT_HUB30\4&C7355C0&1&0"
#   .\reset-usb-root-hub.ps1 -WaitSeconds 8 -ScanAfter
#   .\reset-usb-root-hub.ps1 -LogFile "$env:TEMP\usb-reset.log"

param(
    [switch]$ListOnly,
    [string[]]$InstanceId,
    [int]$WaitSeconds = 5,
    [switch]$ScanAfter,
    [string]$LogFile,
    [ValidateSet("Auto", "PnPUtil", "DisableEnable")]
    [string]$Method = "Auto"
)

$ErrorActionPreference = "Stop"
$script:PnPUtil = Join-Path $env:SystemRoot "System32\pnputil.exe"

function Write-Log
{
    param([string]$Message)
    Write-Host $Message
    if ($LogFile)
    {
        Add-Content -Path $LogFile -Value $Message -Encoding UTF8
    }
}

function Test-Administrator
{
    $current = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
    return $current.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Ensure-Administrator
{
    if (Test-Administrator) { return }

    $argList = @(
        "-NoProfile"
        "-ExecutionPolicy", "Bypass"
        "-File", ('"' + $PSCommandPath + '"')
    )

    if ($ListOnly) { $argList += "-ListOnly" }
    if ($InstanceId) { foreach ($id in $InstanceId) { $argList += "-InstanceId"; $argList += ('"' + $id + '"') } }
    if ($WaitSeconds -ne 5) { $argList += "-WaitSeconds"; $argList += $WaitSeconds }
    if ($ScanAfter) { $argList += "-ScanAfter" }
    if ($LogFile) { $argList += "-LogFile"; $argList += ('"' + $LogFile + '"') }
    if ($Method -ne "Auto") { $argList += "-Method"; $argList += $Method }

    Start-Process powershell.exe -Verb RunAs -Wait -ArgumentList ($argList -join " ")
    exit
}

function Invoke-PnPUtil
{
    param([Parameter(Mandatory = $true)][string[]]$Arguments)

    if (-not (Test-Path -LiteralPath $script:PnPUtil))
    {
        throw "pnputil.exe not found. This script requires Windows 10 or later (no Python/module install)."
    }

    & $script:PnPUtil @Arguments 2>&1
}

function ConvertFrom-PnPUtilEnum
{
    param([string]$RawOutput)

    $devices = @()
    $current = $null

    foreach ($line in ($RawOutput -split "`r?`n"))
    {
        if ($line -match '^\s*Instance ID:\s*(.+?)\s*$')
        {
            if ($current) { $devices += $current }
            $current = [PSCustomObject]@{
                InstanceId   = $Matches[1].Trim()
                FriendlyName = ""
                Status       = ""
            }
        }
        elseif ($current -and $line -match '^\s*Device Description:\s*(.+?)\s*$')
        {
            $current.FriendlyName = $Matches[1].Trim()
        }
        elseif ($current -and $line -match '^\s*Status:\s*(.+?)\s*$')
        {
            $current.Status = $Matches[1].Trim()
        }
    }

    if ($current) { $devices += $current }
    return $devices
}

function Test-UsbRootHubInstanceId
{
    param([string]$DeviceInstanceId)
    return (
        $DeviceInstanceId -like "USB\ROOT_HUB30\*" -or
        $DeviceInstanceId -like "USB\ROOT_HUB20\*" -or
        $DeviceInstanceId -like "USB\ROOT_HUB\*"
    )
}

function Get-UsbRootHubsFromCim
{
    Get-CimInstance -ClassName Win32_PnPEntity -ErrorAction Stop | Where-Object {
        (Test-UsbRootHubInstanceId -DeviceInstanceId $_.PNPDeviceID) -and
        ($null -eq $_.Present -or $_.Present -eq $true)
    } | ForEach-Object {
        [PSCustomObject]@{
            InstanceId   = $_.PNPDeviceID
            FriendlyName = $_.Name
            Status       = $_.Status
        }
    } | Sort-Object InstanceId
}

function Get-UsbRootHubs
{
    $raw = Invoke-PnPUtil -Arguments @("/enum-devices", "/connected", "/class", "USB") | Out-String
    $hubs = @(ConvertFrom-PnPUtilEnum -RawOutput $raw | Where-Object {
        Test-UsbRootHubInstanceId -DeviceInstanceId $_.InstanceId
    } | Sort-Object InstanceId)

    if ($hubs.Count -gt 0) { return $hubs }

    try
    {
        $hubs = @(Get-UsbRootHubsFromCim)
        if ($hubs.Count -gt 0) { return $hubs }
    }
    catch
    {
    }

    return @()
}

function Get-PnPUtilDevice
{
    param([string]$DeviceInstanceId)

    $raw = Invoke-PnPUtil -Arguments @("/enum-devices", "/instanceid", $DeviceInstanceId) | Out-String
    $match = @(ConvertFrom-PnPUtilEnum -RawOutput $raw | Where-Object {
        $_.InstanceId -eq $DeviceInstanceId
    })
    if ($match.Count -gt 0) { return $match[0] }
    return $null
}

function Get-HubLocationInfo
{
    param([string]$HubInstanceId)

    $regPath = "HKLM:\SYSTEM\CurrentControlSet\Enum\$HubInstanceId"
    try
    {
        $val = (Get-ItemProperty -LiteralPath $regPath -ErrorAction Stop).LocationInformation
        if ($val) { return [string]$val }
    }
    catch
    {
    }

    return ""
}

function Reset-UsbRootHubWithPnPUtil
{
    param([string]$HubInstanceId)

    $output = Invoke-PnPUtil -Arguments @("/restart-device", $HubInstanceId) | Out-String
    Write-Log $output.TrimEnd()

    if ($output -match "Restarting device:")
    {
        if ($output -match "System reboot is needed|pending system reboot")
        {
            Write-Log "WARNING: Windows reports a reboot may be needed to complete the operation."
        }
        return
    }

    if ($output -match "Failed to restart device")
    {
        if ($output -match "pending system reboot")
        {
            throw "Root Hub restart is pending a system reboot. Reboot Windows and retry."
        }
        throw "pnputil /restart-device failed for: $HubInstanceId"
    }

    if ($LASTEXITCODE -ne 0)
    {
        throw "pnputil /restart-device failed for: $HubInstanceId"
    }
}

function Reset-UsbRootHubWithDisableEnable
{
    param(
        [string]$HubInstanceId,
        [int]$DelaySeconds
    )

    Write-Log "Disabling Root Hub..."
    $disableOut = Invoke-PnPUtil -Arguments @("/disable-device", $HubInstanceId) | Out-String
    Write-Log $disableOut.TrimEnd()
    if ($LASTEXITCODE -ne 0)
    {
        throw "pnputil /disable-device failed for: $HubInstanceId"
    }

    Write-Log "Waiting ${DelaySeconds}s..."
    Start-Sleep -Seconds $DelaySeconds

    Write-Log "Enabling Root Hub..."
    $enableOut = Invoke-PnPUtil -Arguments @("/enable-device", $HubInstanceId) | Out-String
    Write-Log $enableOut.TrimEnd()
    if ($LASTEXITCODE -ne 0)
    {
        throw "pnputil /enable-device failed for: $HubInstanceId"
    }
}

function Reset-UsbRootHub
{
    param(
        [Parameter(Mandatory = $true)][string]$HubInstanceId,
        [int]$DelaySeconds,
        [string]$ResetMethod
    )

    $hub = Get-PnPUtilDevice -DeviceInstanceId $HubInstanceId
    if (-not $hub)
    {
        throw "Root Hub not found: $HubInstanceId"
    }

    $location = Get-HubLocationInfo -HubInstanceId $HubInstanceId
    $label = if ($location) { "$($hub.FriendlyName) [$location]" } else { $hub.FriendlyName }

    Write-Log "Resetting: $label"
    Write-Log "  InstanceId: $HubInstanceId"
    Write-Log "  Method    : $ResetMethod"

    switch ($ResetMethod)
    {
        "PnPUtil"
        {
            Reset-UsbRootHubWithPnPUtil -HubInstanceId $HubInstanceId
            if ($DelaySeconds -gt 0)
            {
                Write-Log "Waiting ${DelaySeconds}s..."
                Start-Sleep -Seconds $DelaySeconds
            }
        }
        "DisableEnable"
        {
            Reset-UsbRootHubWithDisableEnable -HubInstanceId $HubInstanceId -DelaySeconds $DelaySeconds
        }
        default { throw "Unknown reset method: $ResetMethod" }
    }

    Write-Log "Done: $label`n"
}

$rootHubs = @(Get-UsbRootHubs)
if ($rootHubs.Count -eq 0)
{
    Write-Host "No USB Root Hub devices found."
    exit 1
}

Write-Host "Found $($rootHubs.Count) USB Root Hub(s):`n"
$index = 0
foreach ($hub in $rootHubs)
{
    $index++
    $location = Get-HubLocationInfo -HubInstanceId $hub.InstanceId
    Write-Host "[$index] $($hub.FriendlyName)"
    Write-Host "    Status    : $($hub.Status)"
    if ($location) { Write-Host "    Location  : $location" }
    Write-Host "    InstanceId: $($hub.InstanceId)"
    Write-Host ""
}

if ($ListOnly)
{
    Write-Host "ListOnly specified. No reset performed."
    exit 0
}

$targets = @()
if ($InstanceId -and $InstanceId.Count -gt 0)
{
    foreach ($id in $InstanceId)
    {
        $match = $rootHubs | Where-Object { $_.InstanceId -eq $id }
        if (-not $match)
        {
            throw "Specified Root Hub not found or not present: $id"
        }
        $targets += $match
    }
}
else
{
    $targets = $rootHubs
}

Ensure-Administrator

Write-Log "=== USB Root Hub Reset ==="
Write-Log "This will briefly disconnect USB devices on the selected hub(s).`n"
Write-Log "Resetting $($targets.Count) Root Hub(s)...`n"

foreach ($hub in $targets)
{
    if ($Method -eq "Auto" -or $Method -eq "PnPUtil")
    {
        try
        {
            Write-Log "Resetting: $($hub.FriendlyName)"
            Write-Log "  InstanceId: $($hub.InstanceId)"
            Write-Log "  Method    : PnPUtil"
            Reset-UsbRootHubWithPnPUtil -HubInstanceId $hub.InstanceId
            if ($WaitSeconds -gt 0)
            {
                Write-Log "Waiting ${WaitSeconds}s..."
                Start-Sleep -Seconds $WaitSeconds
            }
            Write-Log "Done: $($hub.FriendlyName)`n"
        }
        catch
        {
            if ($Method -eq "DisableEnable")
            {
                throw
            }
            Write-Log "ERROR: $($_.Exception.Message)"
            Write-Log "Disable/Enable fallback is often unsupported for Root Hub on Windows."
            throw
        }
    }
    else
    {
        Reset-UsbRootHub -HubInstanceId $hub.InstanceId -DelaySeconds $WaitSeconds -ResetMethod "DisableEnable"
    }
}

if ($ScanAfter)
{
    Write-Log "Scanning for hardware changes..."
    $scanOutput = Invoke-PnPUtil -Arguments @("/scan-devices") | Out-String
    Write-Log $scanOutput.TrimEnd()
}

Write-Log "Root Hub reset completed."
