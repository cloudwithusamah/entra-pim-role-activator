#Requires -Version 5.1
<#
.SYNOPSIS
    Activate your eligible Microsoft Entra ID and Azure PIM roles together, from one window.
.PARAMETER Demo
    Open with sample roles. Nothing is sent to Microsoft.
.PARAMETER Screenshots
    Save pictures of the window (sample roles) to this folder, then close. Used by the build check.
#>
param(
    [switch]$Demo,
    [string]$Screenshots
)

$ErrorActionPreference = "Stop"
$ToolVersion = "4.0.0"

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase

if (-not ("PimNative" -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;

public class PimNotify : INotifyPropertyChanged {
    public event PropertyChangedEventHandler PropertyChanged;
    protected void Raise(string name) {
        PropertyChangedEventHandler h = PropertyChanged;
        if (h != null) h(this, new PropertyChangedEventArgs(name));
    }
}
public class PimRole : PimNotify {
    public string Key { get; set; }
    public string Kind { get; set; }
    public string Name { get; set; }
    public string Scope { get; set; }
    public string Description { get; set; }
    public string ScopeNote { get { return Kind == "Azure" ? "   " + Scope : ""; } }
    public string FullName { get { return Name + ", " + Scope; } }
    private bool isChecked;
    public bool IsChecked { get { return isChecked; } set { if (isChecked != value) { isChecked = value; Raise("IsChecked"); } } }
    private string activeText = "";
    public string ActiveText { get { return activeText; } set { if (activeText != value) { activeText = value; Raise("ActiveText"); } } }
}
public class PimActive : PimNotify {
    public string Key { get; set; }
    public string Name { get; set; }
    public string Scope { get; set; }
    public bool Permanent { get; set; }
    public DateTime? StartUtc { get; set; }
    public DateTime? EndUtc { get; set; }
    public string Left { get; private set; }
    public string Note { get; private set; }
    public string State { get; private set; }
    public double Fraction { get; private set; }

    // Returns false once the role has ended
    public bool Tick(DateTime nowUtc) {
        if (EndUtc == null) {
            Left = Permanent ? "Permanent" : "No end time"; Note = Scope; State = "Permanent"; Fraction = 0;
        } else {
            TimeSpan left = EndUtc.Value - nowUtc;
            if (left <= TimeSpan.Zero) return false;
            Left = Format(left) + " left";
            Note = Scope + ", until " + EndUtc.Value.ToLocalTime().ToString(EndUtc.Value.ToLocalTime().Date == nowUtc.ToLocalTime().Date ? "HH:mm" : "ddd d MMM HH:mm");
            State = left.TotalMinutes <= 15 ? "Soon" : "Active";
            double total = StartUtc == null ? 0 : (EndUtc.Value - StartUtc.Value).TotalSeconds;
            Fraction = total <= 0 ? 1 : Math.Max(0, Math.Min(1, left.TotalSeconds / total));
        }
        Raise("Left"); Raise("Note"); Raise("State"); Raise("Fraction");
        return true;
    }
    public static string Format(TimeSpan t) {
        if (t.TotalDays >= 2) return (int)t.TotalDays + " days";
        int minutes = Math.Max(1, (int)Math.Ceiling(t.TotalMinutes));
        if (minutes < 60) return minutes + "m";
        return (minutes / 60) + "h" + (minutes % 60 == 0 ? "" : " " + (minutes % 60) + "m");
    }
}
public class PimLine {
    public string Title { get; set; }
    public string Detail { get; set; }
    public string State { get; set; }
}
public static class PimNative {
    [DllImport("kernel32.dll")] public static extern IntPtr GetConsoleWindow();
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
    [DllImport("dwmapi.dll")] public static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int value, int size);
    [DllImport("shell32.dll")] public static extern int SetCurrentProcessExplicitAppUserModelID([MarshalAs(UnmanagedType.LPWStr)] string id);
}
'@
}

# =========================
# Files and settings
# =========================
$DataFolder   = Join-Path $env:LOCALAPPDATA "PIMRoleActivator"
$LogFolder    = Join-Path $DataFolder "Logs"
$SettingsPath = Join-Path $DataFolder "settings.json"
$LogFile      = Join-Path $LogFolder ("PIMActivation_{0}.log" -f (Get-Date -Format "yyyyMMdd_HHmmss"))
New-Item -Path $LogFolder -ItemType Directory -Force | Out-Null

$BuiltInSets = [ordered]@{
    "Daily Work" = @("Application Administrator","Azure AD Joined Device Local Administrator","Microsoft Entra Joined Device Local Administrator",
        "Intune Administrator","Authentication Administrator","User Administrator","Groups Administrator")
    "Intune / Endpoint Only" = @("Azure AD Joined Device Local Administrator","Microsoft Entra Joined Device Local Administrator","Intune Administrator",
        "Groups Administrator","Cloud Device Administrator","Office Apps Administrator")
    "Identity / Authentication" = @("Authentication Administrator","User Administrator","Groups Administrator","Conditional Access Administrator",
        "Privileged Authentication Administrator","Privileged Role Administrator","Global Reader","Security Reader")
    "Collaboration / M365" = @("Exchange Administrator","SharePoint Administrator","Teams Administrator","Teams Devices Administrator",
        "Teams Communications Administrator","Office Apps Administrator","License Administrator")
    "Read Only / Audit" = @("Global Reader","Security Reader")
}
$AllSet    = "All Eligible Roles"
$CustomSet = "Custom Selection"

$script:Settings = @{ Theme = ""; IncludeAzure = $true; LastSet = "Daily Work"; Sets = [ordered]@{} }

function Read-Settings {
    if (-not (Test-Path $SettingsPath)) { return }
    try {
        $saved = Get-Content $SettingsPath -Raw | ConvertFrom-Json
        if ($saved.Theme) { $script:Settings.Theme = [string]$saved.Theme }
        if ($null -ne $saved.IncludeAzure) { $script:Settings.IncludeAzure = [bool]$saved.IncludeAzure }
        if ($saved.LastSet) { $script:Settings.LastSet = [string]$saved.LastSet }
        if ($saved.Sets) { foreach ($p in $saved.Sets.PSObject.Properties) { $script:Settings.Sets[$p.Name] = @($p.Value) } }
    }
    catch { Write-Log "Could not read settings, using defaults: $($_.Exception.Message)" "WARN" }
}

function Save-Settings {
    if ($script:IsDemo) { return }
    try { $script:Settings | ConvertTo-Json -Depth 5 | Set-Content -Path $SettingsPath -Encoding UTF8 }
    catch { Write-Log "Could not save settings: $($_.Exception.Message)" "WARN" }
}

function Write-Log {
    param([string]$Message, [string]$Level = "INFO", [datetime]$Time = (Get-Date))
    $line = "[{0:yyyy-MM-dd HH:mm:ss}] [{1}] {2}" -f $Time, $Level, $Message
    try { Add-Content -Path $LogFile -Value $line } catch {}
    if ($ui) { $ui.TxtLog.AppendText($line + "`r`n"); $ui.TxtLog.ScrollToEnd() }
}

# =========================
# Window
# =========================
$xaml = [xml](Get-Content (Join-Path $PSScriptRoot "lib\MainWindow.xaml") -Raw)
$window = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $xaml))
$ui = @{}
foreach ($n in $xaml.SelectNodes("//*[@*[local-name()='Name']]")) {
    $name = $n.GetAttribute("Name", "http://schemas.microsoft.com/winfx/2006/xaml")
    if ($name) { $found = $window.FindName($name); if ($found) { $ui[$name] = $found } }
}

$Palettes = @{
    Light = @{ Bg="#F3F5F6"; Surface="#FFFFFF"; Hover="#EBEFF1"; Ink="#182026"; Muted="#56636D"; Line="#D5DCE0"; Control="#7C8A94"; Accent="#0A6A70"
               AccentHover="#085A5F"; OnAccent="#FFFFFF"; Selected="#E2F0F0"; Good="#1B7340"; Warn="#8F5400"; Bad="#B3261E"; Scrim="#80101518" }
    Dark  = @{ Bg="#14181B"; Surface="#1D2327"; Hover="#283036"; Ink="#E9EEF1"; Muted="#9DABB5"; Line="#343E45"; Control="#71808A"; Accent="#5CC4C4"
               AccentHover="#7AD3D3"; OnAccent="#0B2223"; Selected="#1F3A3C"; Good="#6CCB8E"; Warn="#F0B35A"; Bad="#FF9A90"; Scrim="#B3000000" }
}

function Set-TitleBar {
    try {
        $handle = (New-Object System.Windows.Interop.WindowInteropHelper $window).Handle
        if ($handle -ne [IntPtr]::Zero) {
            $dark = [int]($script:Settings.Theme -eq "Dark")
            [void][PimNative]::DwmSetWindowAttribute($handle, 20, [ref]$dark, 4)
        }
    } catch {}
}

function Set-Theme {
    param([string]$Theme)
    $script:Settings.Theme = $Theme
    foreach ($entry in $Palettes[$Theme].GetEnumerator()) {
        $brush = New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.ColorConverter]::ConvertFromString($entry.Value))
        $brush.Freeze()
        $window.Resources[$entry.Key] = $brush.PSObject.BaseObject   # WPF rejects PowerShell's wrapped object
    }
    $ui.BtnTheme.Content = if ($Theme -eq "Dark") { "Light theme" } else { "Dark theme" }
    Set-TitleBar
}

function Get-WindowsTheme {
    try {
        $v = Get-ItemPropertyValue "HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize" -Name AppsUseLightTheme
        if ($v -eq 0) { return "Dark" }
    } catch {}
    return "Light"
}

function Show-Element { param($Element, [bool]$Visible) $Element.Visibility = if ($Visible) { "Visible" } else { "Collapsed" } }

# =========================
# Engine runspace: all Microsoft calls happen there, one at a time
# =========================
$Sync = [hashtable]::Synchronized(@{ Queue = New-Object System.Collections.Concurrent.ConcurrentQueue[object] })
$script:Worker = $null
$script:Job = $null
$script:IsDemo = $false

function Start-Worker {
    param([bool]$SampleData)
    if ($script:Worker) { $script:Worker.Dispose() }
    $script:Worker = [runspacefactory]::CreateRunspace()
    $script:Worker.ApartmentState = "STA"
    $script:Worker.ThreadOptions = "ReuseThread"
    $script:Worker.Open()
    $script:Worker.SessionStateProxy.SetVariable("Sync", $Sync)
    # Windows PowerShell's default function limit is too low for the Graph modules
    $script:Worker.SessionStateProxy.SetVariable("MaximumFunctionCount", 32768)

    $files = @("Engine.ps1"); if ($SampleData) { $files += "Demo.ps1" }
    foreach ($file in $files) {
        $ps = [powershell]::Create()
        $ps.Runspace = $script:Worker
        [void]$ps.AddScript((Get-Content (Join-Path $PSScriptRoot "lib\$file") -Raw))
        [void]$ps.Invoke()
        if ($ps.HadErrors) { throw $ps.Streams.Error[0] }
        $ps.Dispose()
    }
    $script:IsDemo = $SampleData
}

function Start-EngineJob {
    param([string]$Command, [hashtable]$Arguments = @{}, [string]$Status, [scriptblock]$OnDone, [scriptblock]$OnError)
    if ($script:Job) { return }
    $ps = [powershell]::Create()
    $ps.Runspace = $script:Worker
    [void]$ps.AddCommand($Command)
    # Not $Arguments.Keys: one of the arguments is itself called Keys
    foreach ($entry in $Arguments.GetEnumerator()) { [void]$ps.AddParameter($entry.Key, $entry.Value) }
    $script:Job = @{ PS = $ps; Handle = $ps.BeginInvoke(); OnDone = $OnDone; OnError = $OnError }
    Set-Busy $true
    Set-StatusText $Status
}

function Set-StatusText {
    param([string]$Text, [string]$Colour = "Muted")
    $ui.TxtStatus.Text = $Text
    $ui.TxtStatus.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, $Colour)
}

function Set-Busy {
    param([bool]$On)
    Show-Element $ui.Busy $On
    foreach ($b in "BtnConnect","BtnDemo","BtnRefresh","BtnDisconnect","ChkAzure","LstRoles","CmbSet","BtnSaveSet","BtnSelectAll","BtnClear","TxtReason") { $ui[$b].IsEnabled = -not $On }
    Update-ActivateButton
}

function Set-ConsoleVisible {
    param([bool]$On)
    try {
        $console = [PimNative]::GetConsoleWindow()
        if ($console -eq [IntPtr]::Zero) { return }
        if ($On) {
            Write-Host "`nPIM Role Activator is waiting for you to sign in."
            Write-Host "The Microsoft sign-in window opens separately. This window hides again afterwards."
        }
        [void][PimNative]::ShowWindow($console, $(if ($On) { 5 } else { 0 }))
        if (-not $On) { [void]$window.Activate() }
    } catch {}
}

function Receive-WorkerMessages {
    $m = $null
    while ($Sync.Queue.TryDequeue([ref]$m)) {
        switch ($m.Type) {
            "Log"    { Write-Log $m.Message $m.Level $m.Time }
            "Step"   { Set-StatusText $m.Message }
            "SignIn" { if (-not $Screenshots) { Set-ConsoleVisible $m.On } }
        }
    }
}

function Step-Job {
    Receive-WorkerMessages
    if (-not $script:Job -or -not $script:Job.Handle.IsCompleted) { return }

    $job = $script:Job
    $script:Job = $null
    $result = $null; $problem = $null
    try { $result = @($job.PS.EndInvoke($job.Handle)) | Select-Object -Last 1 }
    catch {
        $problem = $_.Exception
        while ($problem.InnerException) { $problem = $problem.InnerException }
    }
    finally { $job.PS.Dispose() }
    Receive-WorkerMessages
    Set-Busy $false

    if ($problem) {
        Write-Log $problem.Message "ERROR"
        Set-StatusText "Something went wrong" "Bad"
        if ($job.OnError) { & $job.OnError $problem.Message }
    }
    elseif ($job.OnDone) { & $job.OnDone $result }
}

# =========================
# Roles on screen
# =========================
$Roles  = New-Object System.Collections.ObjectModel.ObservableCollection[PimRole]
$Active = New-Object System.Collections.ObjectModel.ObservableCollection[PimActive]
$ui.LstRoles.ItemsSource  = $Roles
$ui.LstActive.ItemsSource = $Active
$RoleView = [System.Windows.Data.CollectionViewSource]::GetDefaultView($Roles)
$script:ApplyingSet = $false

function Test-RoleShown {
    param($Role)
    if ($ui.FilterEntra.IsChecked -and $Role.Kind -ne "Entra") { return $false }
    if ($ui.FilterAzure.IsChecked -and $Role.Kind -ne "Azure") { return $false }
    $text = $ui.TxtSearch.Text.Trim()
    if (-not $text) { return $true }
    return ("$($Role.Name) $($Role.Scope) $($Role.Description)".IndexOf($text, [StringComparison]::OrdinalIgnoreCase) -ge 0)
}
$RoleView.Filter = [Predicate[object]]{ param($role) Test-RoleShown $role }

function Update-RoleView {
    $RoleView.Refresh()
    $empty = $RoleView.IsEmpty
    Show-Element $ui.TxtEmpty $empty
    if ($empty) {
        $ui.TxtEmpty.Text = if ($Roles.Count -eq 0) { "No eligible roles were found for this account." }
            elseif ($ui.TxtSearch.Text.Trim()) { "No roles match your search." }
            else { "You have no eligible roles of this type." }
    }
}

function Get-TickedRoles { @($Roles | Where-Object { $_.IsChecked }) }

function Update-ActivateButton {
    $count = @(Get-TickedRoles).Count
    $ui.BtnActivate.Content = if ($count -eq 0) { "Tick a role to activate" } elseif ($count -eq 1) { "Activate 1 role" } else { "Activate $count roles" }
    $ui.BtnActivate.IsEnabled = ($count -gt 0 -and $ui.TxtReason.Text.Trim() -and -not $script:Job)
}

function Update-SetList {
    param([string]$Select)
    $script:ApplyingSet = $true
    try {
        $ui.CmbSet.Items.Clear()
        foreach ($n in @($script:Settings.Sets.GetEnumerator() | ForEach-Object { $_.Key }) + @($BuiltInSets.Keys) + @($AllSet, $CustomSet)) { [void]$ui.CmbSet.Items.Add($n) }
        $ui.CmbSet.SelectedItem = if ($ui.CmbSet.Items.Contains($Select)) { $Select } else { "Daily Work" }
    }
    finally { $script:ApplyingSet = $false }
}

function Invoke-RoleSet {
    param([string]$Name)
    if ($Name -eq $CustomSet) { return }
    $script:ApplyingSet = $true
    try {
        foreach ($role in $Roles) {
            $role.IsChecked = if ($script:Settings.Sets.Contains($Name)) { $script:Settings.Sets[$Name] -contains $role.Key }
                elseif ($Name -eq $AllSet) { $role.Kind -eq "Entra" }
                else { $role.Kind -eq "Entra" -and $BuiltInSets[$Name] -contains $role.Name }
        }
    }
    finally { $script:ApplyingSet = $false }
    $script:Settings.LastSet = $Name
    Save-Settings
    Update-ActivateButton
}

function Update-Countdowns {
    $now = (Get-Date).ToUniversalTime()
    foreach ($a in @($Active)) {
        if (-not $a.Tick($now)) {
            [void]$Active.Remove($a)
            Write-Log "[$($a.Name) @ $($a.Scope)] has ended." "INFO"
        }
    }
    foreach ($role in $Roles) {
        $match = $Active | Where-Object { $_.Key -eq $role.Key } | Select-Object -First 1
        $role.ActiveText = if (-not $match) { "" } elseif ($match.State -eq "Permanent") { "Always on" } else { $match.Left }
    }
    Show-Element $ui.TxtNoActive ($Active.Count -eq 0)
}

function Show-Snapshot {
    param($Snapshot, [string[]]$Tick)
    $Roles.Clear()
    foreach ($e in $Snapshot.Eligible) {
        $Roles.Add([PimRole]@{ Key = $e.Key; Kind = $e.Kind; Name = $e.Name; Scope = $e.Scope; Description = $e.Description; IsChecked = ($Tick -contains $e.Key) })
    }
    $Active.Clear()
    foreach ($a in ($Snapshot.Active | Sort-Object @{ Expression = { if ($_.EndUtc) { $_.EndUtc } else { [datetime]::MaxValue } } }, Name)) {
        $Active.Add([PimActive]@{ Key = $a.Key; Name = $a.Name; Scope = $a.Scope; Permanent = $a.Permanent; StartUtc = $a.StartUtc; EndUtc = $a.EndUtc })
    }
    $ui.TxtAccount.Text = if ($Snapshot.TenantName) { "$($Snapshot.Account)  |  $($Snapshot.TenantName)" } else { $Snapshot.Account }
    Update-Countdowns
    Update-RoleView
    Update-ActivateButton
}

function Set-Connected {
    param([bool]$On)
    Show-Element $ui.Welcome (-not $On)
    Show-Element $ui.Main $On
    foreach ($n in "BtnRefresh","BtnDisconnect","TxtAccount") { Show-Element $ui[$n] $On }
    $ui.BtnConnect.IsDefault = -not $On
    if (-not $On) { $Roles.Clear(); $Active.Clear() }
}

# =========================
# Dialog
# =========================
$script:DialogAction = $null
$script:DialogRemove = $null

function Show-Dialog {
    param([string]$Title, [string]$Text, [object[]]$Lines, [string]$Ok, [scriptblock]$OnOk, [bool]$Cancel = $true, $InputText = $null, [scriptblock]$OnRemove)
    $ui.DlgTitle.Text = $Title
    $ui.DlgText.Text = $Text
    Show-Element $ui.DlgText ([bool]$Text)
    $ui.DlgList.ItemsSource = [PimLine[]]@($Lines | Where-Object { $_ })
    Show-Element $ui.DlgScroll ([bool]$Lines)
    $ui.DlgOk.Content = $Ok
    Show-Element $ui.DlgCancel $Cancel
    Show-Element $ui.DlgInput ($null -ne $InputText)
    Show-Element $ui.DlgRemove ($null -ne $OnRemove)
    $ui.DlgInput.Text = [string]$InputText
    $script:DialogAction = $OnOk
    $script:DialogRemove = $OnRemove
    $ui.Shell.IsEnabled = $false
    $ui.DlgOk.IsDefault = $true
    Show-Element $ui.Overlay $true
    $window.UpdateLayout()
    if ($null -ne $InputText) { [void]$ui.DlgInput.Focus(); $ui.DlgInput.SelectAll() } else { [void]$ui.DlgOk.Focus() }
}

function Close-Dialog {
    param([scriptblock]$Then)
    Show-Element $ui.Overlay $false
    $ui.DlgOk.IsDefault = $false
    $ui.Shell.IsEnabled = $true
    if ($Then) { & $Then }
}

function Show-Failure {
    param([string]$Title, [string]$Message)
    if ($Screenshots) { throw "$Title $Message" }
    Show-Dialog -Title $Title -Text $Message -Ok "Close" -Cancel $false
}

# =========================
# Actions
# =========================
function Connect-App {
    param([bool]$SampleData)
    try {
        if (-not $script:Worker -or $script:IsDemo -ne $SampleData) { Start-Worker $SampleData }
    }
    catch { Show-Failure "The app couldn't start." $_.Exception.Message; return }

    $azure = [bool]$ui.ChkAzure.IsChecked
    $script:Settings.IncludeAzure = $azure
    Save-Settings
    Start-EngineJob -Command "Invoke-EngineConnect" -Arguments @{ IncludeAzure = $azure } -Status "Connecting" -OnDone {
        param($snapshot)
        Set-Connected $true
        Write-Log "Tenant ID: $($snapshot.TenantId). Permissions: $($snapshot.Scopes)."
        Show-Snapshot $snapshot @()
        Update-SetList $script:Settings.LastSet
        Invoke-RoleSet ([string]$ui.CmbSet.SelectedItem)
        if ($script:Settings.IncludeAzure -and -not $snapshot.AzureConnected) {
            Set-StatusText "Signed in, but Azure couldn't be reached. Showing Entra ID roles only." "Warn"
        }
        else { Set-StatusText $(if ($script:IsDemo) { "Sample roles. Nothing you do here is sent to Microsoft." } else { "Signed in" }) }
    } -OnError {
        param($message)
        Set-Connected $false
        Show-Failure "Couldn't sign in" $message
    }
}

function Update-App {
    if ($ui.Main.Visibility -ne "Visible") { return }
    Start-EngineJob -Command "Invoke-EngineRefresh" -Status "Refreshing" -OnDone {
        param($snapshot)
        Show-Snapshot $snapshot @(Get-TickedRoles | ForEach-Object { $_.Key })
        Set-StatusText "Up to date at $(Get-Date -Format 'HH:mm')"
    } -OnError { param($message) Show-Failure "Couldn't refresh" $message }
}

function Disconnect-App {
    Start-EngineJob -Command "Invoke-EngineDisconnect" -Status "Disconnecting" -OnDone {
        Set-Connected $false
        Set-StatusText "Not signed in"
    }
}

function Get-DurationOption {
    foreach ($h in 1, 2, 4, 8) {
        if ($ui["Dur$h"].IsChecked) { return [pscustomobject]@{ Display = $(if ($h -eq 1) { "1 hour" } else { "$h hours" }); Hours = $h; UseMaximum = $false } }
    }
    return [pscustomobject]@{ Display = "the longest allowed"; Hours = $null; UseMaximum = $true }
}

function Confirm-Activation {
    $ticked = @(Get-TickedRoles)
    if ($ticked.Count -eq 0) { return }
    $script:Pending = @{ Keys = [string[]]@($ticked | ForEach-Object { $_.Key }); Reason = $ui.TxtReason.Text.Trim(); DurationOption = Get-DurationOption }
    $lines = foreach ($r in $ticked) { [PimLine]@{ Title = $r.Name; Detail = $r.Scope; State = "" } }
    $what = if ($ticked.Count -eq 1) { "1 role" } else { "$($ticked.Count) roles" }
    Show-Dialog -Title "Activate $what for $($script:Pending.DurationOption.Display)?" -Text "Reason: $($script:Pending.Reason)" -Lines $lines -Ok "Activate" -OnOk { Start-Activation }
}

function Start-Activation {
    Start-EngineJob -Command "Invoke-EngineActivate" -Arguments $script:Pending -Status "Activating" -OnDone {
        param($outcome)
        $results = @($outcome.Results)
        # Keep anything that failed ticked, so it can be tried again
        $failed = @($results | Where-Object { $_.State -eq "Failed" } | ForEach-Object { $_.Key })
        if ($outcome.Snapshot) { Show-Snapshot $outcome.Snapshot $failed }
        else { foreach ($role in $Roles) { $role.IsChecked = $failed -contains $role.Key } }
        Select-CustomSet

        $count = { param($s) @($results | Where-Object { $_.State -eq $s }).Count }
        $parts = @()
        if ($n = & $count "Active")    { $parts += "$n active" }
        if ($n = & $count "Submitted") { $parts += "$n submitted" }
        if ($n = & $count "Pending")   { $parts += "$n waiting for approval" }
        if ($n = & $count "Skipped")   { $parts += "$n skipped" }
        if ($failed.Count)             { $parts += "$($failed.Count) failed" }
        $title = $parts -join ", "
        $order = @{ Failed = 0; Pending = 1; Submitted = 2; Active = 3; Skipped = 4 }
        $lines = foreach ($r in ($results | Sort-Object { $order[$_.State] }, Name)) { [PimLine]@{ Title = "$($r.Name)$(if ($r.Scope -ne 'Entra ID') { ', ' + $r.Scope })"; Detail = $r.Detail; State = $r.State } }
        $note = if (-not $outcome.Snapshot) { "Your role list couldn't be reloaded. Use Refresh to try again." }
            elseif ($failed.Count) { "The roles that failed are still ticked, so you can try them again." }
        Set-StatusText $title $(if ($failed.Count) { "Bad" } else { "Muted" })
        Show-Dialog -Title $title -Text $note -Lines $lines -Ok "Close" -Cancel $false
    } -OnError { param($message) Show-Failure "Couldn't activate" $message }
}

function Select-CustomSet {
    $script:ApplyingSet = $true
    try { $ui.CmbSet.SelectedItem = $CustomSet } finally { $script:ApplyingSet = $false }
}

function Show-SaveSet {
    $current = [string]$ui.CmbSet.SelectedItem
    $own = $script:Settings.Sets.Contains($current)
    $count = @(Get-TickedRoles).Count
    if ($count -eq 0 -and -not $own) { Set-StatusText "Tick the roles you want in the set first" "Warn"; return }
    $remove = if ($own) { { $script:Settings.Sets.Remove([string]$ui.CmbSet.SelectedItem); Update-SetList $CustomSet; Save-Settings } } else { $null }
    Show-Dialog -Title "Save $count ticked $(if ($count -eq 1) { 'role' } else { 'roles' }) as a set" -Text "Pick it from the list next time to tick them all at once." `
        -Ok "Save" -InputText $(if ($own) { $current } else { "" }) -OnRemove $remove -OnOk {
            $name = $ui.DlgInput.Text.Trim()
            if (-not $name) { return }
            if ($BuiltInSets.Contains($name) -or $name -in $AllSet, $CustomSet) { Set-StatusText "That name is already used by a built-in set" "Warn"; return }
            $script:Settings.Sets[$name] = @(Get-TickedRoles | ForEach-Object { $_.Key })
            $script:Settings.LastSet = $name
            Update-SetList $name
            Save-Settings
            Set-StatusText "Saved the set '$name'"
        }
}

# =========================
# Events
# =========================
$ui.BtnConnect.Add_Click({ Connect-App $false })
$ui.BtnDemo.Add_Click({ Connect-App $true })
$ui.BtnRefresh.Add_Click({ Update-App })
$ui.BtnDisconnect.Add_Click({ Disconnect-App })
$ui.BtnActivate.Add_Click({ Confirm-Activation })
$ui.BtnSaveSet.Add_Click({ Show-SaveSet })
$ui.BtnTheme.Add_Click({ Set-Theme $(if ($script:Settings.Theme -eq "Dark") { "Light" } else { "Dark" }); Save-Settings })
$ui.TxtSearch.Add_TextChanged({ Update-RoleView })
$ui.TxtReason.Add_TextChanged({ Update-ActivateButton })
foreach ($f in "FilterAll","FilterEntra","FilterAzure") { $ui[$f].Add_Checked({ Update-RoleView }) }

$ui.CmbSet.Add_SelectionChanged({
    if (-not $script:ApplyingSet -and $ui.CmbSet.SelectedItem) { Invoke-RoleSet ([string]$ui.CmbSet.SelectedItem) }
})

# A tick changed by hand turns the set into a custom selection
$onTick = [System.Windows.RoutedEventHandler]{ if (-not $script:ApplyingSet) { Update-ActivateButton } }
$ui.LstRoles.AddHandler([System.Windows.Controls.Primitives.ToggleButton]::CheckedEvent, $onTick)
$ui.LstRoles.AddHandler([System.Windows.Controls.Primitives.ToggleButton]::UncheckedEvent, $onTick)
$ui.LstRoles.AddHandler([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent, [System.Windows.RoutedEventHandler]{
    if ($args[1].OriginalSource -is [System.Windows.Controls.CheckBox]) { Select-CustomSet; Update-ActivateButton }
})

$ui.BtnSelectAll.Add_Click({
    foreach ($role in @($Roles)) { if (Test-RoleShown $role) { $role.IsChecked = $true } }
    Select-CustomSet; Update-ActivateButton
})
$ui.BtnClear.Add_Click({ foreach ($role in $Roles) { $role.IsChecked = $false }; Select-CustomSet; Update-ActivateButton })

$ui.BtnLog.Add_Click({
    $show = $ui.LogPanel.Visibility -ne "Visible"
    Show-Element $ui.LogPanel $show
    Show-Element $ui.BtnLogFolder $show
    $ui.BtnLog.Content = if ($show) { "Hide activity" } else { "Show activity" }
})
$ui.BtnLogFolder.Add_Click({ Start-Process explorer.exe -ArgumentList "`"$LogFolder`"" })

$ui.DlgOk.Add_Click({ Close-Dialog $script:DialogAction })
$ui.DlgCancel.Add_Click({ Close-Dialog })
$ui.DlgRemove.Add_Click({ Close-Dialog $script:DialogRemove })

$window.Add_PreviewKeyDown({
    $e = $args[1]
    if ($ui.Overlay.Visibility -eq "Visible") {
        if ($e.Key -eq "Escape") { Close-Dialog; $e.Handled = $true }
        return
    }
    if ($e.Key -eq "F5") { Update-App; $e.Handled = $true }
    elseif ($e.Key -eq "F" -and [System.Windows.Input.Keyboard]::Modifiers -eq "Control") { [void]$ui.TxtSearch.Focus(); $e.Handled = $true }
})
$window.Add_SourceInitialized({ Set-TitleBar })

$pump = New-Object System.Windows.Threading.DispatcherTimer
$pump.Interval = [TimeSpan]::FromMilliseconds(100)
$pump.Add_Tick({ Step-Job })
$pump.Start()

$clock = New-Object System.Windows.Threading.DispatcherTimer
$clock.Interval = [TimeSpan]::FromSeconds(20)
$clock.Add_Tick({ if ($ui.Main.Visibility -eq "Visible") { Update-Countdowns } })
$clock.Start()

$window.Add_Closed({
    $pump.Stop(); $clock.Stop()
    # Sign out on the way out, but never hang on it
    if ($script:Worker -and -not $script:Job -and $ui.Main.Visibility -eq "Visible") {
        try {
            $ps = [powershell]::Create(); $ps.Runspace = $script:Worker
            [void]$ps.AddCommand("Invoke-EngineDisconnect")
            [void]$ps.BeginInvoke().AsyncWaitHandle.WaitOne(5000)
        } catch {}
    }
})

# =========================
# Screenshots for the build check
# =========================
function Wait-Ui {
    param([int]$Milliseconds = 400)
    $frame = New-Object System.Windows.Threading.DispatcherFrame
    $t = New-Object System.Windows.Threading.DispatcherTimer
    $t.Interval = [TimeSpan]::FromMilliseconds($Milliseconds)
    $t.Add_Tick({ $t.Stop(); $frame.Continue = $false }.GetNewClosure())
    $t.Start()
    [System.Windows.Threading.Dispatcher]::PushFrame($frame)
}

function Save-Screenshot {
    param([string]$Name)
    Wait-Ui
    $root = $window.Content
    $w = [int]$root.ActualWidth; $h = [int]$root.ActualHeight
    $visual = New-Object System.Windows.Media.DrawingVisual
    $dc = $visual.RenderOpen()
    $rect = New-Object System.Windows.Rect 0, 0, $w, $h
    $dc.DrawRectangle($window.Background, $null, $rect)
    $dc.DrawRectangle((New-Object System.Windows.Media.VisualBrush $root), $null, $rect)
    $dc.Close()
    $bmp = New-Object System.Windows.Media.Imaging.RenderTargetBitmap ($w * 2), ($h * 2), 192, 192, ([System.Windows.Media.PixelFormats]::Pbgra32)
    $bmp.Render($visual)
    $enc = New-Object System.Windows.Media.Imaging.PngBitmapEncoder
    $enc.Frames.Add([System.Windows.Media.Imaging.BitmapFrame]::Create($bmp))
    $stream = [IO.File]::Create((Join-Path $Screenshots "$Name.png"))
    try { $enc.Save($stream) } finally { $stream.Dispose() }
}

function Wait-EngineJob {
    $limit = (Get-Date).AddSeconds(60)
    while ($script:Job) { if ((Get-Date) -gt $limit) { throw "Timed out" }; Wait-Ui 100 }
}

function Invoke-ScreenshotRun {
    $click = { param($b) $b.RaiseEvent((New-Object System.Windows.RoutedEventArgs ([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent))) }
    $script:IsDemo = $true   # keeps the run from touching saved settings
    Set-Theme "Light"
    Save-Screenshot "welcome"
    & $click $ui.BtnDemo; Wait-EngineJob
    if ($Roles.Count -ne 14) { throw "Expected 14 sample roles, found $($Roles.Count)" }
    Save-Screenshot "main-light"
    Set-Theme "Dark"; Save-Screenshot "main-dark"
    $ui.CmbSet.IsDropDownOpen = $true; Wait-Ui 700; $ui.CmbSet.IsDropDownOpen = $false
    Set-Theme "Light"
    ($Roles | Where-Object { $_.Name -like "Conditional*" }).IsChecked = $true
    ($Roles | Where-Object { $_.Name -like "Exchange*" }).IsChecked = $true
    & $click $ui.BtnActivate; Save-Screenshot "confirm"
    & $click $ui.DlgOk; Wait-EngineJob; Save-Screenshot "results"
    if (@(Get-TickedRoles).Count -ne 1) { throw "Only the failed role should still be ticked" }
    & $click $ui.DlgOk
    $ui.TxtSearch.Text = "teams"; Wait-Ui 100
    if (@($RoleView).Count -ne 1) { throw "Search should find one role" }
    $ui.TxtSearch.Text = ""
    & $click $ui.BtnLog
    $window.Width = $window.MinWidth; $window.Height = $window.MinHeight
    $window.UpdateLayout(); Save-Screenshot "smallest"
    & $click $ui.BtnDisconnect; Wait-EngineJob
    if ($ui.Welcome.Visibility -ne "Visible") { throw "Disconnect should return to the start page" }
}

# =========================
# Start
# =========================
Read-Settings
$icon = Join-Path $PSScriptRoot "assets\app.ico"
if (Test-Path $icon) { try { $window.Icon = [System.Windows.Media.Imaging.BitmapFrame]::Create([Uri]$icon, "None", "OnLoad") } catch {} }
try { [void][PimNative]::SetCurrentProcessExplicitAppUserModelID("PIMRoleActivator") } catch {}
$ui.ChkAzure.IsChecked = $script:Settings.IncludeAzure
Set-Theme $(if ($script:Settings.Theme -in "Light", "Dark") { $script:Settings.Theme } else { Get-WindowsTheme })
Write-Log "PIM Role Activator $ToolVersion started on PowerShell $($PSVersionTable.PSVersion)."

# Tidy up logs older than 90 days
Get-ChildItem $LogFolder -Filter "PIMActivation_*.log" -ErrorAction SilentlyContinue |
    Where-Object { $_.LastWriteTime -lt (Get-Date).AddDays(-90) } | Remove-Item -ErrorAction SilentlyContinue

if ($Screenshots) {
    $Screenshots = (New-Item -Path $Screenshots -ItemType Directory -Force).FullName
    $window.Show()
    try { Invoke-ScreenshotRun } finally { $window.Close() }
    return
}

Set-ConsoleVisible $false
if ($Demo) { $window.Add_ContentRendered({ if (-not $script:Worker) { Connect-App $true } }) }
[void]$window.ShowDialog()
if ($script:Worker) { $script:Worker.Dispose() }
