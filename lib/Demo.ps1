# PIM Role Activator - sample data
# Loaded after Engine.ps1 when the app is run with sample roles. Nothing here contacts Microsoft.

function New-DemoSnapshot {
    [pscustomobject]@{
        Account = "alex@contoso.example"; TenantId = "00000000-0000-0000-0000-000000000000"; TenantName = "Contoso (sample)"
        Scopes = "None, this is sample data"; AzureConnected = $true
        Eligible = @($script:EligibleItems); Active = @($script:ActiveItems)
    }
}

function Invoke-EngineConnect {
    param([bool]$IncludeAzure)
    Reset-EngineState
    Set-Step "Loading sample roles"
    Start-Sleep -Milliseconds 300
    $names = @("Application Administrator","Authentication Administrator","Conditional Access Administrator","Exchange Administrator",
        "Global Reader","Groups Administrator","Intune Administrator","Security Reader","SharePoint Administrator","Teams Administrator","User Administrator")
    $entra = foreach ($n in $names) {
        [pscustomobject]@{ Key = "entra|$n".ToLowerInvariant(); Kind = "Entra"; Name = $n; Scope = "Entra ID"; Description = (Get-RoleDescription $n); Azure = $null }
    }
    $azure = foreach ($r in @(@("Contributor","rg-web-prod","Resource group"),@("Key Vault Administrator","kv-shared","Resource"),@("Owner","Sandbox","Subscription"))) {
        [pscustomobject]@{ Key = "azure|$($r[1])|$($r[0])".ToLowerInvariant(); Kind = "Azure"; Name = $r[0]; Scope = $r[1]; Description = "$($r[2]), direct membership."; Azure = $null }
    }
    $script:EligibleItems = @($entra) + @($azure)
    $now = (Get-Date).ToUniversalTime()
    $script:ActiveItems = @(
        New-ActiveItem -Key "entra|global reader" -Kind "Entra" -Name "Global Reader" -Scope "Entra ID" -AssignmentType "Activated" -Start $now.AddMinutes(-70) -End $now.AddMinutes(170)
        New-ActiveItem -Key "azure|sandbox|owner" -Kind "Azure" -Name "Owner" -Scope "Sandbox" -AssignmentType "Activated" -Start $now.AddMinutes(-108) -End $now.AddMinutes(12)
    )
    Write-UILog "Loaded sample roles. Nothing you do here is sent to Microsoft." "OK"
    New-DemoSnapshot
}

function Invoke-EngineRefresh { Set-Step "Refreshing"; Start-Sleep -Milliseconds 300; New-DemoSnapshot }

function Invoke-EngineActivate {
    param([string[]]$Keys, [string]$Reason, [pscustomobject]$DurationOption)
    $hours = if ($DurationOption.UseMaximum) { 8 } else { $DurationOption.Hours }
    $now = (Get-Date).ToUniversalTime()
    $results = foreach ($key in $Keys) {
        $item = $script:EligibleItems | Where-Object { $_.Key -eq $key } | Select-Object -First 1
        Set-Step "Activating $($item.Name)"
        Start-Sleep -Milliseconds 300
        if ($script:ActiveItems | Where-Object { $_.Key -eq $key }) { $state = "Skipped"; $detail = "Already active" }
        elseif ($item.Name -eq "Conditional Access Administrator") { $state = "Pending"; $detail = "Waiting for approval (${hours}h requested)" }
        elseif ($item.Name -eq "Exchange Administrator") { $state = "Failed"; $detail = "Sample failure: this role needs a ticket number" }
        else {
            $state = "Active"; $detail = "Active for ${hours}h"
            $script:ActiveItems += New-ActiveItem -Key $key -Kind $item.Kind -Name $item.Name -Scope $item.Scope -AssignmentType "Activated" -Start $now -End $now.AddHours($hours)
        }
        [pscustomobject]@{ Key = $key; Name = $item.Name; Scope = $item.Scope; State = $state; Detail = $detail }
    }
    [pscustomobject]@{ Results = @($results); Snapshot = (New-DemoSnapshot) }
}

function Invoke-EngineDisconnect { Reset-EngineState; Write-UILog "Left sample mode." "INFO" }
