# Runs the engine against stand-in Microsoft commands. No tenant or modules needed.
# Usage: pwsh -File tests/Engine.Tests.ps1
$ErrorActionPreference = "Stop"
$root = Split-Path $PSScriptRoot -Parent
$script:failures = 0
function Assert { param([bool]$Ok, [string]$What) if ($Ok) { "  ok    $What" } else { $script:failures++; "  FAIL  $What" } }

$Sync = @{ Queue = New-Object System.Collections.Concurrent.ConcurrentQueue[object] }
. ([scriptblock]::Create((Get-Content (Join-Path $root "lib/Engine.ps1") -Raw)))

# --- Stand-ins ---
$script:posted = New-Object System.Collections.Generic.List[object]
$script:graphStatus = "Provisioned"
$script:PrereqsReady = $true
$now = (Get-Date).ToUniversalTime()
function Ensure-AzPrereqs { $true }
function Connect-MgGraph { param($Scopes, [switch]$NoWelcome) }
function Disconnect-MgGraph { param($ErrorAction) }
function Get-MgContext { [pscustomobject]@{ Account = "alex@contoso.example"; TenantId = "t1"; Scopes = @("User.Read") } }
function Get-MgUser { param($UserId, $ErrorAction) [pscustomobject]@{ Id = "user-1" } }
function Get-MgOrganization { param($ErrorAction) [pscustomobject]@{ DisplayName = "Contoso" } }
function Get-MgRoleManagementDirectoryRoleEligibilitySchedule { param($Filter, $ExpandProperty, [switch]$All, $ErrorAction)
    foreach ($n in "User Administrator", "Global Reader", "Security Reader") { [pscustomobject]@{ RoleDefinitionId = "ID-$n"; RoleDefinition = [pscustomobject]@{ DisplayName = $n; Description = "From Graph" } } }
}
function Get-MgRoleManagementDirectoryRoleAssignmentScheduleInstance { param($Filter, $ExpandProperty, [switch]$All, $ErrorAction)
    [pscustomobject]@{ RoleDefinitionId = "ID-Global Reader"; RoleDefinition = [pscustomobject]@{ DisplayName = "Global Reader" }; AssignmentType = "Activated"; StartDateTime = $now; EndDateTime = $now.AddHours(2) }
}
function Invoke-MgGraphRequest { param($Method, $Uri, $OutputType, $ErrorAction)
    [pscustomobject]@{ value = @([pscustomobject]@{ policy = [pscustomobject]@{ rules = @([pscustomobject]@{ id = "Expiration_EndUser_Assignment"; maximumDuration = "PT2H" }) } }) }
}
function New-MgRoleManagementDirectoryRoleAssignmentScheduleRequest { param($BodyParameter, $ErrorAction)
    if ($BodyParameter.roleDefinitionId -eq "ID-Security Reader") { throw "RoleAssignmentRequestPolicyValidationFailed" }
    $script:posted.Add($BodyParameter); [pscustomobject]@{ Status = $script:graphStatus }
}
function Disable-AzContextAutosave { param($Scope, $ErrorAction) }
function Update-AzConfig { param($LoginExperienceV2, $EnableLoginByWam, $Scope, $ErrorAction) }
function Connect-AzAccount { param($TenantId, $ErrorAction, $WarningAction) }
function Disconnect-AzAccount { param($ErrorAction) }
function Get-AzContext { [pscustomobject]@{ Account = [pscustomobject]@{ Id = "alex@contoso.example" } } }
function Invoke-AzRestMethod { param($Method, $Path, $Uri, $Payload, $ErrorAction)
    if ($Method -eq "PUT") { $script:posted.Add(($Payload | ConvertFrom-Json)); return [pscustomobject]@{ StatusCode = 201; Content = '{"properties":{"status":"Provisioned"}}' } }
    $c = '{"value":[]}'
    if ($Path -match "roleEligibilityScheduleInstances") {
        $c = '{"value":[{"properties":{"scope":"/subscriptions/s1","roleDefinitionId":"/rd/owner","memberType":"Direct","roleEligibilityScheduleId":"e1","expandedProperties":{"roleDefinition":{"displayName":"Owner"},"scope":{"displayName":"Sandbox","type":"subscription"}}}}]}'
    }
    elseif ($Path -match "roleManagementPolicyAssignments") { $c = '{"value":[{"properties":{"effectiveRules":[{"id":"Expiration_EndUser_Assignment","maximumDuration":"PT8H"}]}}]}' }
    [pscustomobject]@{ StatusCode = 200; Content = $c }
}

# --- Checks ---
"Connect"
$s = Invoke-EngineConnect -IncludeAzure $true
Assert ($s.Eligible.Count -eq 4) "three Entra roles and one Azure role are listed"
Assert ($s.Account -eq "alex@contoso.example" -and $s.TenantName -eq "Contoso") "account and tenant are shown"
Assert ($s.AzureConnected) "Azure is connected"
Assert ($s.Active.Count -eq 1 -and $s.Active[0].Key -eq "entra|id-global reader") "the active role is matched to its eligible role"
Assert ([math]::Abs(($s.Active[0].EndUtc - $now.AddHours(2)).TotalSeconds) -lt 2) "end time is right"

"Activate"
$four = [pscustomobject]@{ Display = "4 hours"; Hours = 4; UseMaximum = $false }
$r = Invoke-EngineActivate -Keys ([string[]]$s.Eligible.Key) -Reason "Test" -DurationOption $four
$by = @{}; foreach ($x in $r.Results) { $by[$x.Name] = $x }
Assert ($by["User Administrator"].State -eq "Active") "an Entra role activates"
Assert ($script:posted[0].scheduleInfo.expiration.duration -eq "PT2H") "duration is capped at the policy maximum"
Assert ($script:posted[0].justification -eq "Test") "the reason is sent"
Assert ($by["Global Reader"].State -eq "Skipped") "a role that is already active is skipped"
Assert ($by["Security Reader"].State -eq "Failed") "one failure does not stop the others"
Assert ($by["Owner"].State -eq "Active" -and $script:posted[1].properties.linkedRoleEligibilityScheduleId -eq "e1") "an Azure role activates"
Assert ($script:posted[1].properties.scheduleInfo.expiration.duration -eq "PT4H") "a duration under the maximum is kept"

$script:graphStatus = "PendingApproval"
$r = Invoke-EngineActivate -Keys @("entra|id-user administrator") -Reason "Test" -DurationOption $four
Assert ($r.Results[0].State -eq "Pending") "waiting for approval is not reported as active"
Assert ((Get-FriendlyStatus "PendingProvisioning") -eq "Submitted") "provisioning is reported as submitted"
Assert ((Get-FriendlyStatus "AdminDenied") -eq "Failed") "a denied request is reported as failed"

"Disconnect"
Invoke-EngineDisconnect
$threw = $false; try { Invoke-EngineRefresh } catch { $threw = $true }
Assert $threw "refresh needs a sign-in"

if ($script:failures) { "$script:failures check(s) failed"; exit 1 }
"All checks passed"
