# PIM Role Activator - engine
# Everything that talks to Microsoft lives here. It runs in its own runspace, so the
# window never freezes. It has no UI code: it reports back through $Sync.Queue.

$ErrorActionPreference = "Stop"

$GraphModules = @(
    "Microsoft.Graph.Authentication",
    "Microsoft.Graph.Users",
    "Microsoft.Graph.Identity.DirectoryManagement",
    "Microsoft.Graph.Identity.Governance"
)

$ArmApiVersion = "2020-10-01"

$script:RoleDescriptions = @{
    "Application Administrator"                   = "Can manage app registrations, enterprise apps, application proxy settings, and related application administration."
    "Azure AD Joined Device Local Administrator" = "Can manage local administrator rights for Microsoft Entra joined devices."
    "Intune Administrator"                       = "Can manage Microsoft Intune including device configuration, compliance, apps, and endpoint management settings."
    "Authentication Administrator"               = "Can manage authentication methods for users, including password resets for many non-admin users and MFA method administration."
    "User Administrator"                         = "Can create and manage users and groups, and reset passwords for many users."
    "Groups Administrator"                       = "Can create and manage groups, group membership, and selected group settings."
    "Cloud Device Administrator"                 = "Can enable, disable, and delete devices in Microsoft Entra ID."
    "Office Apps Administrator"                  = "Can manage Microsoft 365 Apps cloud policies and Office app configuration."
    "Conditional Access Administrator"           = "Can create and manage Conditional Access policies that control access and MFA requirements."
    "Privileged Authentication Administrator"    = "Can manage authentication methods for privileged accounts and administrators."
    "Privileged Role Administrator"              = "Can manage Microsoft Entra role assignments and Privileged Identity Management settings."
    "Global Reader"                              = "Read-only access across Microsoft 365 services and Microsoft Entra configuration."
    "Security Reader"                            = "Read-only access to security-related features, reports, and alerts."
    "Exchange Administrator"                     = "Can manage Exchange Online recipients, mail flow, mailbox settings, and service configuration."
    "SharePoint Administrator"                   = "Can manage SharePoint Online and OneDrive settings, sites, sharing, and service configuration."
    "Teams Administrator"                        = "Can manage Microsoft Teams workloads, policies, meetings, apps, and organisation-wide Teams settings."
    "Teams Devices Administrator"                = "Can manage Teams certified devices, phones, and meeting room devices."
    "Teams Communications Administrator"         = "Can manage Teams calling, meetings, and live events related configuration."
    "License Administrator"                      = "Can assign, remove, and manage product licenses for users and groups."
}

function Reset-EngineState {
    $script:IsConnected           = $false
    $script:IsAzureConnected      = $false
    $script:CurrentUserId         = $null
    $script:RoleDefinitionMap     = @{}
    $script:GraphRoleDescriptions = @{}
    $script:ActiveEntraRoleIds    = @{}
    $script:ActiveAzureKeys       = @{}
    $script:EntraPolicyCache      = @{}
    $script:AzurePolicyCache      = @{}
    $script:EligibleItems         = @()
    $script:ActiveItems           = @()
}
$script:PrereqsReady = $false
Reset-EngineState

# =========================
# Reporting back to the window
# =========================
function Write-UILog {
    param(
        [string]$Message,
        [ValidateSet("INFO","WARN","ERROR","OK")]
        [string]$Level = "INFO"
    )
    $Sync.Queue.Enqueue([pscustomobject]@{ Type = "Log"; Level = $Level; Message = $Message; Time = (Get-Date) })
}

function Set-Step {
    param([string]$Text)
    $Sync.Queue.Enqueue([pscustomobject]@{ Type = "Step"; Message = $Text })
}

function Set-SigningIn {
    # The Windows sign-in window needs a visible console behind it, so the window shows one while this is on
    param([bool]$On)
    $Sync.Queue.Enqueue([pscustomobject]@{ Type = "SignIn"; On = $On })
}

# =========================
# Prerequisites
# =========================
function Ensure-PackageProviderAndNuGet {
    try {
        Write-UILog "Checking NuGet package provider..." "INFO"
        $nugetProvider = Get-PackageProvider -Name NuGet -ListAvailable -ErrorAction SilentlyContinue

        if (-not $nugetProvider) {
            Write-UILog "NuGet provider not found. Attempting install..." "WARN"
            Install-PackageProvider -Name NuGet -Force | Out-Null
            Write-UILog "NuGet package provider ready." "OK"
        }
        else {
            Write-UILog "NuGet package provider already available." "INFO"
        }
    }
    catch {
        Write-UILog "NuGet package provider check/install failed: $($_.Exception.Message)" "WARN"
    }
}

function Ensure-PowerShellGet {
    try {
        if (-not (Get-Module -ListAvailable -Name PowerShellGet)) {
            Write-UILog "PowerShellGet not found. Installing..." "WARN"
            Install-Module -Name PowerShellGet -Scope CurrentUser -Force -AllowClobber
            Write-UILog "PowerShellGet installed." "OK"
        }
        else {
            Write-UILog "PowerShellGet already installed." "INFO"
        }
    }
    catch {
        Write-UILog "PowerShellGet check/install failed: $($_.Exception.Message)" "WARN"
    }
}

function Ensure-Module {
    param(
        [Parameter(Mandatory = $true)]
        [string]$ModuleName,

        [version]$RequiredVersion
    )

    try {
        if ($RequiredVersion) {
            if (-not (Get-Module -ListAvailable -Name $ModuleName | Where-Object { $_.Version -eq $RequiredVersion })) {
                Write-UILog "Installing missing module [$ModuleName] $RequiredVersion..." "WARN"
                Install-Module -Name $ModuleName -RequiredVersion $RequiredVersion -Scope CurrentUser -Force -AllowClobber -ErrorAction Stop
                Write-UILog "Module [$ModuleName] $RequiredVersion installed successfully." "OK"
            }
        }
        elseif (-not (Get-Module -ListAvailable -Name $ModuleName -ErrorAction SilentlyContinue)) {
            Write-UILog "Installing missing module [$ModuleName]..." "WARN"
            Install-Module -Name $ModuleName -Scope CurrentUser -Force -AllowClobber -ErrorAction Stop
            Write-UILog "Module [$ModuleName] installed successfully." "OK"
        }
    }
    catch {
        throw "Failed installing module [$ModuleName]. $($_.Exception.Message)"
    }
}

function Test-RequiredCommands {
    $requiredCommands = @(
        "Connect-MgGraph",
        "Disconnect-MgGraph",
        "Get-MgContext",
        "Invoke-MgGraphRequest",
        "Get-MgUser",
        "Get-MgOrganization",
        "Get-MgRoleManagementDirectoryRoleEligibilitySchedule",
        "Get-MgRoleManagementDirectoryRoleDefinition",
        "Get-MgRoleManagementDirectoryRoleAssignmentScheduleInstance",
        "New-MgRoleManagementDirectoryRoleAssignmentScheduleRequest"
    )

    $missing = @()

    foreach ($cmd in $requiredCommands) {
        if (-not (Get-Command $cmd -ErrorAction SilentlyContinue)) {
            $missing += $cmd
        }
    }

    if ($missing.Count -gt 0) {
        throw "The following required command(s) are unavailable: $($missing -join ', ')"
    }

    Write-UILog "All required Microsoft Graph commands are available." "OK"
}

function Get-CommonGraphVersion {
    param([string[]]$ModuleNames)

    $versionSets = foreach ($m in $ModuleNames) {
        ,@(Get-Module -ListAvailable -Name $m | Select-Object -ExpandProperty Version -Unique)
    }

    $common = $versionSets[0]
    foreach ($set in $versionSets[1..($versionSets.Count - 1)]) {
        $common = @($common | Where-Object { $set -contains $_ })
    }

    return ($common | Sort-Object -Descending | Select-Object -First 1)
}

function Import-RequiredModules {
    $loadedAuth = Get-Module -Name "Microsoft.Graph.Authentication"

    if ($loadedAuth) {
        # The Authentication assembly is already in this process - everything must match it
        $targetVersion = $loadedAuth.Version
        foreach ($m in $GraphModules) {
            if (-not (Get-Module -ListAvailable -Name $m | Where-Object { $_.Version -eq $targetVersion })) {
                throw "Microsoft.Graph.Authentication $targetVersion is already loaded, but [$m] $targetVersion is not installed. Close and relaunch the tool, or install matching Graph module versions."
            }
        }
    }
    else {
        $targetVersion = Get-CommonGraphVersion -ModuleNames $GraphModules
    }

    if (-not $targetVersion) {
        throw "No single Microsoft Graph version is installed for all required modules. Install matching versions, e.g. Install-Module <name> -RequiredVersion <same version> for each."
    }

    Write-UILog "Using Microsoft Graph module version [$targetVersion]." "INFO"

    foreach ($module in $GraphModules) {
        try {
            $loaded = Get-Module -Name $module
            if ($loaded -and $loaded.Version -eq $targetVersion) {
                Write-UILog "Module [$module] $targetVersion already loaded." "INFO"
                continue
            }
            Write-UILog "Importing [$module] $targetVersion..." "INFO"
            Import-Module $module -RequiredVersion $targetVersion -ErrorAction Stop
            Write-UILog "Imported [$module] $targetVersion." "OK"
        }
        catch {
            throw "Could not import module [$module] $targetVersion. $($_.Exception.Message)"
        }
    }

    Test-RequiredCommands
    Write-UILog "Required modules are ready." "OK"
}

function Ensure-Prereqs {
    if ($script:PrereqsReady) { return }

    $missingModules = @($GraphModules | Where-Object {
        -not (Get-Module -ListAvailable -Name $_ -ErrorAction SilentlyContinue)
    })

    if ($missingModules.Count -gt 0) {
        Set-Step "Installing Microsoft Graph modules (first run only, this can take a few minutes)"
        Write-UILog "Missing modules detected: $($missingModules -join ', ')" "WARN"
        Ensure-PackageProviderAndNuGet
        Ensure-PowerShellGet

        foreach ($module in $missingModules) {
            # Graph modules must all be the same version, so match whatever is already there
            $installedAuth = Get-Module -ListAvailable -Name "Microsoft.Graph.Authentication" |
                Sort-Object Version -Descending | Select-Object -First 1

            if ($installedAuth -and $module -ne "Microsoft.Graph.Authentication") {
                try {
                    Ensure-Module -ModuleName $module -RequiredVersion $installedAuth.Version
                }
                catch {
                    Write-UILog "Could not install [$module] at $($installedAuth.Version); trying latest. $($_.Exception.Message)" "WARN"
                    Ensure-Module -ModuleName $module
                }
            }
            else {
                Ensure-Module -ModuleName $module
            }
        }
    }

    Set-Step "Loading Microsoft Graph modules"
    Import-RequiredModules
    $script:PrereqsReady = $true
}

function Ensure-AzPrereqs {
    try {
        if (Get-Module -Name "Az.Accounts") { return $true }

        if (-not (Get-Module -ListAvailable -Name "Az.Accounts")) {
            Write-UILog "Az.Accounts not found. Installing (needed for Azure resource roles)..." "WARN"
            Ensure-PackageProviderAndNuGet
            Ensure-Module -ModuleName "Az.Accounts"
        }

        Write-UILog "Importing [Az.Accounts]..." "INFO"
        Import-Module "Az.Accounts" -ErrorAction Stop
        Write-UILog "Imported [Az.Accounts] $((Get-Module Az.Accounts).Version)." "OK"
        return $true
    }
    catch {
        Write-UILog "Could not prepare Az.Accounts: $($_.Exception.Message). Azure resource roles will be unavailable." "WARN"
        return $false
    }
}

# =========================
# Durations / dates
# =========================
function ConvertFrom-IsoDuration {
    param([string]$Iso)
    if ([string]::IsNullOrWhiteSpace($Iso)) { return $null }
    try { return [System.Xml.XmlConvert]::ToTimeSpan($Iso) } catch { return $null }
}

function ConvertTo-IsoDuration {
    param([TimeSpan]$TimeSpan)
    if ($TimeSpan.TotalMinutes -le 0) { throw "Duration must be greater than zero." }
    return [System.Xml.XmlConvert]::ToString($TimeSpan)
}

function Format-Duration {
    param([TimeSpan]$TimeSpan)
    $h = [int][Math]::Floor($TimeSpan.TotalHours)
    $m = $TimeSpan.Minutes
    if ($m -eq 0) { return "{0}h" -f $h }
    return "{0}h {1}m" -f $h, $m
}

function Resolve-ActivationDuration {
    param(
        [pscustomobject]$DurationOption,
        $MaxDuration,
        [string]$RoleLabel
    )

    if ($DurationOption.UseMaximum) {
        if (-not $MaxDuration) {
            throw "Could not determine the maximum activation duration from the PIM policy. Select a fixed duration instead."
        }
        Write-UILog "[$RoleLabel] Using policy maximum of $(Format-Duration $MaxDuration)." "INFO"
        return $MaxDuration
    }

    $requested = [TimeSpan]::FromHours([double]$DurationOption.Hours)
    if ($MaxDuration -and $requested -gt $MaxDuration) {
        Write-UILog "[$RoleLabel] Requested $(Format-Duration $requested) exceeds policy maximum; capping to $(Format-Duration $MaxDuration)." "WARN"
        return $MaxDuration
    }

    return $requested
}

function ConvertTo-UtcDate {
    param($Value)
    if (-not $Value) { return $null }
    try {
        if ($Value -is [datetime]) {
            if ($Value.Kind -eq [DateTimeKind]::Unspecified) { return [datetime]::SpecifyKind($Value, [DateTimeKind]::Utc) }
            return $Value.ToUniversalTime()
        }
        if ($Value -is [datetimeoffset]) { return $Value.UtcDateTime }
        return [datetimeoffset]::Parse([string]$Value, [cultureinfo]::InvariantCulture, [Globalization.DateTimeStyles]::AssumeUniversal).UtcDateTime
    }
    catch { return $null }
}

# =========================
# Azure Resource Manager
# =========================
function Invoke-ArmRequest {
    param(
        [string]$Method = "GET",
        [string]$Path,
        [string]$Uri,
        [object]$Body
    )

    $params = @{ Method = $Method; ErrorAction = "Stop" }
    if ($Uri) { $params.Uri = $Uri } else { $params.Path = $Path }
    if ($Body) { $params.Payload = ($Body | ConvertTo-Json -Depth 10) }

    $resp = Invoke-AzRestMethod @params

    $content = $null
    if ($resp.Content) {
        try { $content = $resp.Content | ConvertFrom-Json } catch { $content = $null }
    }

    if ($resp.StatusCode -ge 400) {
        if ($content -and $content.error -and $content.error.message) {
            throw "$($content.error.code): $($content.error.message)"
        }
        throw "Azure Resource Manager returned HTTP $($resp.StatusCode)."
    }

    return $content
}

function Invoke-ArmGetAll {
    param([string]$Path)

    $results = New-Object System.Collections.Generic.List[object]
    $page = Invoke-ArmRequest -Path $Path

    while ($page) {
        foreach ($v in @($page.value)) {
            if ($v) { $results.Add($v) }
        }
        if (-not $page.nextLink) { break }
        $page = Invoke-ArmRequest -Uri $page.nextLink
    }

    return ,$results.ToArray()
}

function Format-AzureScopeType {
    param([string]$Type)
    switch -Regex ($Type) {
        "^managementgroup$" { return "Management group" }
        "^subscription$"    { return "Subscription" }
        "^resourcegroup$"   { return "Resource group" }
        "^resource$"        { return "Resource" }
        default             { return $Type }
    }
}

function Connect-AzureInteractive {
    try {
        if (-not (Ensure-AzPrereqs)) { return }

        $graphCtx = Get-MgContext

        try { Disable-AzContextAutosave -Scope Process -ErrorAction Stop | Out-Null } catch {}
        try { Update-AzConfig -LoginExperienceV2 Off -Scope Process -ErrorAction Stop | Out-Null } catch {}
        try { Update-AzConfig -EnableLoginByWam $false -Scope Process -ErrorAction Stop | Out-Null } catch {}

        Write-UILog "Connecting to Azure Resource Manager (a second sign-in may appear)..." "INFO"

        Connect-AzAccount -TenantId $graphCtx.TenantId -ErrorAction Stop -WarningAction SilentlyContinue | Out-Null

        $azCtx = Get-AzContext
        if (-not $azCtx) { throw "No Azure context was created." }

        $script:IsAzureConnected = $true
        Write-UILog "Connected to Azure as [$($azCtx.Account.Id)]." "OK"

        if ($azCtx.Account.Id -and $graphCtx.Account -and ($azCtx.Account.Id -ne $graphCtx.Account)) {
            Write-UILog "Azure sign-in [$($azCtx.Account.Id)] differs from Graph sign-in [$($graphCtx.Account)]. Azure activations will fail - disconnect and sign in with the same account." "WARN"
        }
    }
    catch {
        $script:IsAzureConnected = $false
        Write-UILog "Azure connection failed: $($_.Exception.Message). Continuing with Entra ID roles only." "WARN"
    }
}

# =========================
# PIM policies
# =========================
function Get-AzureRoleMaxDuration {
    param(
        [string]$Scope,
        [string]$RoleDefinitionId
    )

    $key = "$Scope|$RoleDefinitionId".ToLowerInvariant()
    if ($script:AzurePolicyCache.ContainsKey($key)) { return $script:AzurePolicyCache[$key] }

    $max = $null
    try {
        $filter = [uri]::EscapeDataString("roleDefinitionId eq '$RoleDefinitionId'")
        $assignments = Invoke-ArmGetAll -Path "$Scope/providers/Microsoft.Authorization/roleManagementPolicyAssignments?api-version=$ArmApiVersion&`$filter=$filter"
        $pa = $assignments | Select-Object -First 1

        $rules = $null
        if ($pa -and $pa.properties.effectiveRules) {
            $rules = $pa.properties.effectiveRules
        }
        elseif ($pa -and $pa.properties.policyId) {
            $policy = Invoke-ArmRequest -Path "$($pa.properties.policyId)?api-version=$ArmApiVersion"
            $rules = $policy.properties.rules
        }

        $rule = @($rules) | Where-Object { $_.id -eq "Expiration_EndUser_Assignment" } | Select-Object -First 1
        if ($rule -and $rule.maximumDuration) {
            $max = ConvertFrom-IsoDuration -Iso $rule.maximumDuration
        }
    }
    catch {
        Write-UILog "Could not read PIM policy for Azure role at [$Scope]: $($_.Exception.Message)" "WARN"
    }

    $script:AzurePolicyCache[$key] = $max
    return $max
}

function Get-EntraRoleMaxDuration {
    param([string]$RoleDefinitionId)

    if ($script:EntraPolicyCache.ContainsKey($RoleDefinitionId)) { return $script:EntraPolicyCache[$RoleDefinitionId] }

    $max = $null
    try {
        $filter = [uri]::EscapeDataString("scopeId eq '/' and scopeType eq 'DirectoryRole' and roleDefinitionId eq '$RoleDefinitionId'")
        $uri = "https://graph.microsoft.com/v1.0/policies/roleManagementPolicyAssignments?`$filter=$filter&`$expand=policy(`$expand=rules)"
        $resp = Invoke-MgGraphRequest -Method GET -Uri $uri -OutputType PSObject -ErrorAction Stop

        $assignment = @($resp.value) | Select-Object -First 1
        if ($assignment -and $assignment.policy) {
            $rule = @($assignment.policy.rules) | Where-Object { $_.id -eq "Expiration_EndUser_Assignment" } | Select-Object -First 1
            if ($rule -and $rule.maximumDuration) {
                $max = ConvertFrom-IsoDuration -Iso $rule.maximumDuration
            }
        }
    }
    catch {
        Write-UILog "Could not read PIM policy for Entra role [$RoleDefinitionId]: $($_.Exception.Message)" "WARN"
    }

    $script:EntraPolicyCache[$RoleDefinitionId] = $max
    return $max
}

function Get-RoleDescription {
    param([string]$RoleName)
    if ($script:RoleDescriptions.ContainsKey($RoleName)) { return $script:RoleDescriptions[$RoleName] }
    return [string]$script:GraphRoleDescriptions[$RoleName]
}

# =========================
# Loading roles
# =========================
function New-ActiveItem {
    param([string]$Key, [string]$Kind, [string]$Name, [string]$Scope, [string]$AssignmentType, $Start, $End)
    [pscustomobject]@{
        Key = $Key; Kind = $Kind; Name = $Name; Scope = $Scope
        Permanent = ($AssignmentType -eq "Assigned")
        StartUtc = (ConvertTo-UtcDate $Start); EndUtc = (ConvertTo-UtcDate $End)
    }
}

function Get-EntraEligibleItems {
    $script:RoleDefinitionMap = @{}

    $ctx = Get-MgContext
    if (-not $ctx -or -not $ctx.Account) { throw "No active Graph context found." }

    Write-UILog "Resolving signed-in user [$($ctx.Account)]..." "INFO"
    $user = Get-MgUser -UserId $ctx.Account -ErrorAction Stop
    $script:CurrentUserId = $user.Id

    Write-UILog "Querying eligible Entra ID PIM roles..." "INFO"
    $eligibilities = @(Get-MgRoleManagementDirectoryRoleEligibilitySchedule -Filter "principalId eq '$($script:CurrentUserId)'" -ExpandProperty "roleDefinition" -All -ErrorAction Stop)

    foreach ($elig in $eligibilities) {
        try {
            $roleDef = $elig.RoleDefinition
            if (-not $roleDef -or -not $roleDef.DisplayName) {
                $roleDef = Get-MgRoleManagementDirectoryRoleDefinition -UnifiedRoleDefinitionId $elig.RoleDefinitionId -ErrorAction Stop
            }
            if ($roleDef.DisplayName) {
                $script:RoleDefinitionMap[$roleDef.DisplayName] = $elig.RoleDefinitionId
                $script:GraphRoleDescriptions[$roleDef.DisplayName] = $roleDef.Description
            }
        }
        catch {
            Write-UILog "Failed to resolve role definition [$($elig.RoleDefinitionId)]: $($_.Exception.Message)" "WARN"
        }
    }

    $names = @($script:RoleDefinitionMap.Keys | Sort-Object)
    if ($names.Count -eq 0) { Write-UILog "No eligible Entra ID PIM roles were returned for this account." "WARN" }
    else { Write-UILog "Loaded $($names.Count) eligible Entra ID role(s)." "OK" }

    foreach ($name in $names) {
        [pscustomobject]@{
            Key = "entra|$($script:RoleDefinitionMap[$name])".ToLowerInvariant()
            Kind = "Entra"; Name = $name; Scope = "Entra ID"
            Description = (Get-RoleDescription $name); Azure = $null
        }
    }
}

function Get-AzureEligibleItems {
    if (-not $script:IsAzureConnected) { return }
    try {
        Write-UILog "Querying eligible Azure resource roles..." "INFO"
        $instances = Invoke-ArmGetAll -Path "/providers/Microsoft.Authorization/roleEligibilityScheduleInstances?api-version=$ArmApiVersion&`$filter=asTarget()"

        $seen = @{}
        $list = foreach ($i in $instances) {
            $p = $i.properties
            $key = "$($p.scope)|$($p.roleDefinitionId)".ToLowerInvariant()
            if ($seen.ContainsKey($key)) { continue }
            $seen[$key] = $true

            $azure = [pscustomobject]@{
                Key                   = $key
                RoleName              = $p.expandedProperties.roleDefinition.displayName
                RoleDefinitionId      = $p.roleDefinitionId
                Scope                 = $p.scope
                ScopeName             = $p.expandedProperties.scope.displayName
                ScopeType             = $p.expandedProperties.scope.type
                MemberType            = $p.memberType
                EligibilityScheduleId = $p.roleEligibilityScheduleId
            }
            [pscustomobject]@{
                Key = "azure|$key"; Kind = "Azure"; Name = [string]$azure.RoleName; Scope = [string]$azure.ScopeName
                Description = "$(Format-AzureScopeType $azure.ScopeType), $(([string]$azure.MemberType).ToLowerInvariant()) membership. $($azure.Scope)"
                Azure = $azure
            }
        }
        $list = @($list | Sort-Object Scope, Name)
        if ($list.Count -eq 0) { Write-UILog "No eligible Azure resource roles were returned for this account." "WARN" }
        else { Write-UILog "Loaded $($list.Count) eligible Azure resource role(s)." "OK" }
        return $list
    }
    catch {
        Write-UILog "Failed loading eligible Azure resource roles: $($_.Exception.Message)" "WARN"
    }
}

function Get-ActiveItems {
    $script:ActiveEntraRoleIds = @{}
    $script:ActiveAzureKeys = @{}
    if (-not $script:CurrentUserId) { return }

    try {
        Write-UILog "Querying active Entra ID roles..." "INFO"
        $instances = @(Get-MgRoleManagementDirectoryRoleAssignmentScheduleInstance -Filter "principalId eq '$($script:CurrentUserId)'" -ExpandProperty "roleDefinition" -All -ErrorAction Stop)
        foreach ($inst in $instances) {
            $roleName = $inst.RoleDefinitionId
            if ($inst.RoleDefinition -and $inst.RoleDefinition.DisplayName) { $roleName = $inst.RoleDefinition.DisplayName }
            $script:ActiveEntraRoleIds[$inst.RoleDefinitionId] = [string]$inst.AssignmentType
            New-ActiveItem -Key "entra|$($inst.RoleDefinitionId)".ToLowerInvariant() -Kind "Entra" -Name $roleName -Scope "Entra ID" `
                -AssignmentType $inst.AssignmentType -Start $inst.StartDateTime -End $inst.EndDateTime
        }
        Write-UILog "Loaded $($instances.Count) active Entra ID role assignment(s)." "OK"
    }
    catch {
        Write-UILog "Failed loading active Entra ID roles: $($_.Exception.Message)" "ERROR"
    }

    if ($script:IsAzureConnected) {
        try {
            Write-UILog "Querying active Azure resource roles..." "INFO"
            $azInstances = Invoke-ArmGetAll -Path "/providers/Microsoft.Authorization/roleAssignmentScheduleInstances?api-version=$ArmApiVersion&`$filter=asTarget()"
            foreach ($i in $azInstances) {
                $p = $i.properties
                $key = "$($p.scope)|$($p.roleDefinitionId)".ToLowerInvariant()
                $script:ActiveAzureKeys[$key] = [string]$p.assignmentType
                New-ActiveItem -Key "azure|$key" -Kind "Azure" -Name ([string]$p.expandedProperties.roleDefinition.displayName) `
                    -Scope ([string]$p.expandedProperties.scope.displayName) -AssignmentType $p.assignmentType -Start $p.startDateTime -End $p.endDateTime
            }
            Write-UILog "Loaded $(@($azInstances).Count) active Azure resource role assignment(s)." "OK"
        }
        catch {
            Write-UILog "Failed loading active Azure resource roles: $($_.Exception.Message)" "ERROR"
        }
    }
}

function Get-Snapshot {
    $ctx = Get-MgContext
    $tenantName = ""
    try {
        $org = Get-MgOrganization -ErrorAction Stop | Select-Object -First 1
        $tenantName = [string]$org.DisplayName
    }
    catch { Write-UILog "Could not resolve tenant display name: $($_.Exception.Message)" "WARN" }

    [pscustomobject]@{
        Account = [string]$ctx.Account; TenantId = [string]$ctx.TenantId; TenantName = $tenantName
        Scopes = (@($ctx.Scopes) -join ", "); AzureConnected = $script:IsAzureConnected
        Eligible = @($script:EligibleItems); Active = @($script:ActiveItems)
    }
}

function Update-RoleData {
    Set-Step "Loading your roles"
    $script:EligibleItems = @(Get-EntraEligibleItems) + @(Get-AzureEligibleItems)
    Set-Step "Checking what is already active"
    $script:ActiveItems = @(Get-ActiveItems)
}

# =========================
# Activation
# =========================
function Invoke-RoleActivationDirectGraph {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RoleName,

        [Parameter(Mandatory = $true)]
        [string]$Reason,

        [Parameter(Mandatory = $true)]
        [pscustomobject]$DurationOption
    )

    $ctx = Get-MgContext
    if (-not $ctx) {
        throw "No active Microsoft Graph session found."
    }

    if (-not $script:CurrentUserId) {
        throw "Current user could not be resolved."
    }

    if (-not $script:RoleDefinitionMap.ContainsKey($RoleName)) {
        throw "Role [$RoleName] was not found in the loaded eligible role map."
    }

    $roleDefinitionId = $script:RoleDefinitionMap[$RoleName]
    $maxDuration = Get-EntraRoleMaxDuration -RoleDefinitionId $roleDefinitionId
    $duration = Resolve-ActivationDuration -DurationOption $DurationOption -MaxDuration $maxDuration -RoleLabel $RoleName

    $params = @{
        action           = "SelfActivate"
        principalId      = $script:CurrentUserId
        roleDefinitionId = $roleDefinitionId
        directoryScopeId = "/"
        justification    = $Reason
        scheduleInfo     = @{
            startDateTime = (Get-Date).ToUniversalTime()
            expiration    = @{
                type     = "AfterDuration"
                duration = (ConvertTo-IsoDuration -TimeSpan $duration)
            }
        }
    }

    Write-UILog "Submitting Entra activation for [$RoleName] ($(Format-Duration $duration))..." "INFO"
    $result = New-MgRoleManagementDirectoryRoleAssignmentScheduleRequest -BodyParameter $params -ErrorAction Stop
    Write-UILog "Entra activation submitted for [$RoleName] with status [$($result.Status)]." "OK"

    return [pscustomobject]@{
        Status   = if ($result.Status) { [string]$result.Status } else { "Submitted" }
        Duration = $duration
    }
}

function Invoke-AzureRoleActivation {
    param(
        [Parameter(Mandatory = $true)]
        [pscustomobject]$Role,

        [Parameter(Mandatory = $true)]
        [string]$Reason,

        [Parameter(Mandatory = $true)]
        [pscustomobject]$DurationOption
    )

    if (-not $script:IsAzureConnected) {
        throw "Not connected to Azure."
    }

    if (-not $script:CurrentUserId) {
        throw "Current user could not be resolved."
    }

    $label = "$($Role.RoleName) @ $($Role.ScopeName)"
    $maxDuration = Get-AzureRoleMaxDuration -Scope $Role.Scope -RoleDefinitionId $Role.RoleDefinitionId
    $duration = Resolve-ActivationDuration -DurationOption $DurationOption -MaxDuration $maxDuration -RoleLabel $label

    $requestName = [guid]::NewGuid().ToString()
    $body = @{
        properties = @{
            principalId                     = $script:CurrentUserId
            roleDefinitionId                = $Role.RoleDefinitionId
            requestType                     = "SelfActivate"
            linkedRoleEligibilityScheduleId = $Role.EligibilityScheduleId
            justification                   = $Reason
            scheduleInfo                    = @{
                startDateTime = (Get-Date).ToUniversalTime().ToString("o")
                expiration    = @{
                    type     = "AfterDuration"
                    duration = (ConvertTo-IsoDuration -TimeSpan $duration)
                }
            }
        }
    }

    Write-UILog "Submitting Azure activation for [$label] ($(Format-Duration $duration))..." "INFO"
    $path = "$($Role.Scope)/providers/Microsoft.Authorization/roleAssignmentScheduleRequests/$($requestName)?api-version=$ArmApiVersion"
    $result = Invoke-ArmRequest -Method PUT -Path $path -Body $body

    $status = if ($result -and $result.properties -and $result.properties.status) { [string]$result.properties.status } else { "Submitted" }
    Write-UILog "Azure activation submitted for [$label] with status [$status]." "OK"

    return [pscustomobject]@{
        Status   = $status
        Duration = $duration
    }
}

# =========================
# Operations the window calls
# =========================
function Invoke-EngineConnect {
    param([bool]$IncludeAzure)

    Reset-EngineState
    Set-Step "Checking what's installed"
    Ensure-Prereqs

    try { Disconnect-MgGraph -ErrorAction SilentlyContinue | Out-Null } catch {}

    Set-SigningIn $true
    try {
        Set-Step "Waiting for you to sign in"
        Connect-MgGraph -Scopes @(
            "RoleManagement.ReadWrite.Directory",
            "RoleAssignmentSchedule.ReadWrite.Directory",
            "User.Read",
            "Organization.Read.All"
        ) -NoWelcome | Out-Null
        $ctx = Get-MgContext
        if (-not $ctx) { throw "Sign-in did not complete." }
        $script:IsConnected = $true
        Write-UILog "Connected to Microsoft Graph as [$($ctx.Account)]." "OK"

        if ($IncludeAzure) {
            Set-Step "Connecting to Azure (you may be asked to sign in again)"
            Connect-AzureInteractive
        }
    }
    finally { Set-SigningIn $false }

    Update-RoleData
    Get-Snapshot
}

function Invoke-EngineRefresh {
    if (-not $script:IsConnected) { throw "Please connect first." }
    Update-RoleData
    Get-Snapshot
}

function Get-FriendlyStatus {
    param([string]$Status)
    switch -Regex ($Status) {
        "^(Provisioned|Granted)$" { return "Active" }
        "Approval"                { return "Pending" }
        "^(Failed|Denied|AdminDenied|Canceled|Revoked|TimedOut|Invalid|ProvisioningFailed)" { return "Failed" }
        "Denied$"                 { return "Failed" }
        default                   { return "Submitted" }
    }
}

function Invoke-EngineActivate {
    param([string[]]$Keys, [string]$Reason, [pscustomobject]$DurationOption)

    if (-not $script:IsConnected) { throw "Please connect first." }
    Write-UILog "Activation reason: $Reason. Duration: $($DurationOption.Display)." "INFO"

    $results = foreach ($key in $Keys) {
        $item = $script:EligibleItems | Where-Object { $_.Key -eq $key } | Select-Object -First 1
        if (-not $item) { continue }
        $label = "$($item.Name) @ $($item.Scope)"
        Set-Step "Activating $($item.Name)"
        try {
            if ($item.Kind -eq "Entra") { $current = $script:ActiveEntraRoleIds[$script:RoleDefinitionMap[$item.Name]] }
            else { $current = $script:ActiveAzureKeys[$item.Azure.Key] }

            if ($current) {
                $kind = if ($current -eq "Assigned") { "Permanently assigned, nothing to do" } else { "Already active" }
                Write-UILog "Skipping $label - $kind." "INFO"
                [pscustomobject]@{ Key = $key; Name = $item.Name; Scope = $item.Scope; State = "Skipped"; Detail = $kind }
                continue
            }

            if ($item.Kind -eq "Entra") { $r = Invoke-RoleActivationDirectGraph -RoleName $item.Name -Reason $Reason -DurationOption $DurationOption }
            else { $r = Invoke-AzureRoleActivation -Role $item.Azure -Reason $Reason -DurationOption $DurationOption }

            $state = Get-FriendlyStatus $r.Status
            $detail = switch ($state) {
                "Active"  { "Active for $(Format-Duration $r.Duration)" }
                "Pending" { "Waiting for approval ($(Format-Duration $r.Duration) requested)" }
                "Failed"  { "Microsoft returned: $($r.Status)" }
                default   { "Submitted for $(Format-Duration $r.Duration), can take a minute to show" }
            }
            [pscustomobject]@{ Key = $key; Name = $item.Name; Scope = $item.Scope; State = $state; Detail = $detail }
        }
        catch {
            Write-UILog "Activation failed for $($label): $($_.Exception.Message)" "ERROR"
            [pscustomobject]@{ Key = $key; Name = $item.Name; Scope = $item.Scope; State = "Failed"; Detail = $_.Exception.Message }
        }
    }

    # The roles are already requested by now, so a failed reload must not hide the results
    $snapshot = $null
    try { Update-RoleData; $snapshot = Get-Snapshot }
    catch { Write-UILog "Could not reload roles after activating: $($_.Exception.Message)" "WARN" }

    [pscustomobject]@{ Results = @($results); Snapshot = $snapshot }
}

function Invoke-EngineDisconnect {
    try { Disconnect-MgGraph -ErrorAction SilentlyContinue | Out-Null } catch {}
    if ($script:IsAzureConnected) {
        try { Disconnect-AzAccount -ErrorAction SilentlyContinue | Out-Null }
        catch { Write-UILog "Failed to disconnect Azure cleanly: $($_.Exception.Message)" "WARN" }
    }
    Reset-EngineState
    Write-UILog "Disconnected." "INFO"
}
