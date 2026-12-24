# PIM Role Activator installer
#   irm https://raw.githubusercontent.com/cloudwithusamah/entra-pim-role-activator/main/install.ps1 | iex
#
# Installs for the current user only. No admin rights needed. Run it again to update.
# To install from a folder instead of GitHub, set $env:PIM_SOURCE to that folder first.
& {
    $ErrorActionPreference = "Stop"
    $ProgressPreference = "SilentlyContinue"

    $zipUrl     = "https://github.com/cloudwithusamah/entra-pim-role-activator/archive/refs/heads/main.zip"
    $installDir = Join-Path $env:LOCALAPPDATA "Programs\PIMRoleActivator"
    $files      = "PIMRoleActivator.ps1", "uninstall.ps1", "LICENSE", "lib\Engine.ps1", "lib\Demo.ps1", "lib\MainWindow.xaml", "assets\app.ico"

    if ($env:OS -ne "Windows_NT") { throw "PIM Role Activator runs on Windows only." }

    $temp = Join-Path ([IO.Path]::GetTempPath()) ("pim-" + [guid]::NewGuid().ToString("N"))
    New-Item -Path $temp -ItemType Directory | Out-Null
    try {
        if ($env:PIM_SOURCE) { $source = $env:PIM_SOURCE }
        else {
            Write-Host "Downloading PIM Role Activator..."
            [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
            $zip = Join-Path $temp "app.zip"
            Invoke-WebRequest -Uri $zipUrl -OutFile $zip -UseBasicParsing
            Expand-Archive -Path $zip -DestinationPath $temp
            $source = (Get-ChildItem $temp -Directory | Select-Object -First 1).FullName
        }

        # Check the download is complete before touching an existing install
        foreach ($f in $files) { if (-not (Test-Path (Join-Path $source $f))) { throw "The download is missing $f. Nothing was changed." } }

        foreach ($f in $files) {
            $target = Join-Path $installDir $f
            New-Item -Path (Split-Path $target) -ItemType Directory -Force | Out-Null
            Copy-Item -Path (Join-Path $source $f) -Destination $target -Force
            Unblock-File -Path $target
        }
    }
    finally { Remove-Item $temp -Recurse -Force -ErrorAction SilentlyContinue }

    # PowerShell 7 if it's there, otherwise the one built into Windows
    $shell = (Get-Command pwsh.exe -ErrorAction SilentlyContinue | Select-Object -First 1).Source
    if (-not $shell) { $shell = Join-Path $env:SystemRoot "System32\WindowsPowerShell\v1.0\powershell.exe" }
    $app = Join-Path $installDir "PIMRoleActivator.ps1"

    # The Microsoft sign-in window needs a classic console behind it, so start through conhost
    $wsh = New-Object -ComObject WScript.Shell
    foreach ($folder in "Programs", "Desktop") {
        $link = $wsh.CreateShortcut((Join-Path ([Environment]::GetFolderPath($folder)) "PIM Role Activator.lnk"))
        $link.TargetPath       = Join-Path $env:SystemRoot "System32\conhost.exe"
        $link.Arguments        = "`"$shell`" -NoProfile -ExecutionPolicy Bypass -STA -File `"$app`""
        $link.WorkingDirectory = $installDir
        $link.IconLocation     = Join-Path $installDir "assets\app.ico"
        $link.Description      = "Activate your eligible Entra ID and Azure roles together"
        $link.WindowStyle      = 7
        $link.Save()
    }

    # Show up in Windows' list of installed apps
    $version = [regex]::Match((Get-Content $app -Raw), '\$ToolVersion = "([^"]+)"').Groups[1].Value
    $key = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\PIMRoleActivator"
    New-Item -Path $key -Force | Out-Null
    $entry = @{
        DisplayName = "PIM Role Activator"; DisplayVersion = $version; Publisher = "Usamah Ali"
        DisplayIcon = (Join-Path $installDir "assets\app.ico"); InstallLocation = $installDir
        UninstallString = "powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$(Join-Path $installDir 'uninstall.ps1')`""
    }
    foreach ($e in $entry.GetEnumerator()) { Set-ItemProperty -Path $key -Name $e.Key -Value $e.Value }
    Set-ItemProperty -Path $key -Name NoModify -Value 1 -Type DWord
    Set-ItemProperty -Path $key -Name NoRepair -Value 1 -Type DWord

    Write-Host "PIM Role Activator $version is installed. Open it from the Start menu or your desktop." -ForegroundColor Green
}
