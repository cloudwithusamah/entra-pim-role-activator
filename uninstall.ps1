# Removes PIM Role Activator for the current user. Your logs and saved sets are kept.
$ErrorActionPreference = "Stop"
Set-Location $env:TEMP

$installDir = Join-Path $env:LOCALAPPDATA "Programs\PIMRoleActivator"
foreach ($folder in "Programs", "Desktop") {
    Remove-Item (Join-Path ([Environment]::GetFolderPath($folder)) "PIM Role Activator.lnk") -ErrorAction SilentlyContinue
}
Remove-Item "HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\PIMRoleActivator" -Recurse -ErrorAction SilentlyContinue
if (Test-Path $installDir) { Remove-Item $installDir -Recurse -Force }

Write-Host "PIM Role Activator has been removed."
Write-Host "Logs and saved sets are still in $(Join-Path $env:LOCALAPPDATA 'PIMRoleActivator'). Delete that folder if you don't need them."
