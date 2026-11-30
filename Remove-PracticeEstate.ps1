<#
.SYNOPSIS
    Removes everything created by New-PracticeEstate.ps1.

.DESCRIPTION
    Deletes the practice role assignments, Entra ID groups and resource
    groups - and waits for the deletions to finish before reporting.
    Only touches things carrying the practice prefix.

    Run this when you have finished the module so you stop paying for it.

.PARAMETER Prefix
    Must match the prefix used when the estate was created.

.PARAMETER Force
    Skips the typed confirmation. Intended for automation only.

.PARAMETER WhatIf
    Shows what would be deleted without deleting anything. Run this first.

.EXAMPLE
    ./Remove-PracticeEstate.ps1 -WhatIf

.EXAMPLE
    ./Remove-PracticeEstate.ps1
#>

[CmdletBinding(SupportsShouldProcess)]
param(
    [string]$Prefix = "ksps",
    [switch]$Force
)

$ErrorActionPreference = "Stop"

$context = Get-AzContext

if (-not $context) {
    Write-Host "You are not signed in. Run Connect-AzAccount first." -ForegroundColor Yellow
    return
}

$subScope = "/subscriptions/$($context.Subscription.Id)"

Write-Host ""
Write-Host "Removing practice estate from:" -ForegroundColor Cyan
Write-Host "  Subscription : $($context.Subscription.Name)"
Write-Host "  Id           : $($context.Subscription.Id)"
Write-Host ""

# ---------------------------------------------------------------------
# Discover what we are about to remove
# ---------------------------------------------------------------------

$groups = @(Get-AzResourceGroup |
            Where-Object { $_.ResourceGroupName -like "rg-$Prefix-*" })

$adGroups = @()
try {
    $adGroups = @(Get-AzADGroup -DisplayNameStartsWith "grp-$Prefix-" -ErrorAction Stop)
}
catch {
    Write-Host "Could not read Entra ID groups: $($_.Exception.Message)" -ForegroundColor Yellow
    Write-Host "Carrying on with the Azure resources." -ForegroundColor Yellow
    Write-Host ""
}

$assignments = @()
try {
    $assignments = @(Get-AzRoleAssignment -Scope $subScope -ErrorAction Stop |
                     Where-Object {
                         $_.Scope -like "*rg-$Prefix-*" -or
                         $_.DisplayName -like "grp-$Prefix-*"
                     })
}
catch {
    Write-Host "Could not read role assignments: $($_.Exception.Message)" -ForegroundColor Yellow
    Write-Host ""
}

if (-not $groups -and -not $adGroups -and -not $assignments) {
    Write-Host "Nothing found with the prefix '$Prefix'. Nothing to do." -ForegroundColor Green
    Write-Host ""
    return
}

# ---------------------------------------------------------------------
# Show the plan
# ---------------------------------------------------------------------

if ($groups) {
    Write-Host "Resource groups to delete (and everything inside them):" -ForegroundColor Cyan
    foreach ($g in $groups) {
        $count = @(Get-AzResource -ResourceGroupName $g.ResourceGroupName).Count
        Write-Host ("  {0,-22} {1,-10} {2} resource(s)" -f $g.ResourceGroupName, $g.Location, $count)
    }
    Write-Host ""
}

if ($assignments) {
    Write-Host "Role assignments to remove:" -ForegroundColor Cyan
    foreach ($a in $assignments) {
        $who = if ($a.DisplayName) { $a.DisplayName } else { "(deleted principal)" }
        Write-Host ("  {0,-30} {1}" -f $who, $a.RoleDefinitionName)
    }
    Write-Host ""
}

if ($adGroups) {
    Write-Host "Entra ID groups to delete:" -ForegroundColor Cyan
    foreach ($a in $adGroups) { Write-Host "  $($a.DisplayName)" }
    Write-Host ""
}

# ---------------------------------------------------------------------
# Check for resource locks, which would block deletion
# ---------------------------------------------------------------------

foreach ($g in $groups) {
    $locks = @(Get-AzResourceLock -ResourceGroupName $g.ResourceGroupName -ErrorAction SilentlyContinue)
    if ($locks) {
        Write-Host "  WARNING: $($g.ResourceGroupName) has $($locks.Count) lock(s)." -ForegroundColor Yellow
        Write-Host "  Deletion will fail until they are removed:" -ForegroundColor Yellow
        Write-Host "    Get-AzResourceLock -ResourceGroupName '$($g.ResourceGroupName)' | Remove-AzResourceLock -Force"
        Write-Host ""
    }
}

# ---------------------------------------------------------------------
# Confirm
# ---------------------------------------------------------------------

if (-not $WhatIfPreference -and -not $Force) {
    Write-Host "This cannot be undone." -ForegroundColor Yellow
    $answer = Read-Host "Type DELETE to confirm"

    if ($answer -ne "DELETE") {
        Write-Host "Cancelled. Nothing was deleted." -ForegroundColor Yellow
        return
    }
    Write-Host ""
}

# ---------------------------------------------------------------------
# 1. Role assignments - before the groups, while we can still see them
# ---------------------------------------------------------------------

Write-Host "[1/4] Role assignments" -ForegroundColor Green

if ($assignments) {
    foreach ($a in $assignments) {
        $who = if ($a.DisplayName) { $a.DisplayName } else { "(deleted principal)" }
        try {
            if ($PSCmdlet.ShouldProcess("$who / $($a.RoleDefinitionName)", "Remove role assignment")) {
                Write-Host "  Removing $who / $($a.RoleDefinitionName)"
                Remove-AzRoleAssignment -ObjectId $a.ObjectId `
                                        -RoleDefinitionName $a.RoleDefinitionName `
                                        -Scope $a.Scope `
                                        -ErrorAction Stop | Out-Null
            }
        }
        catch {
            Write-Host "  Could not remove: $($_.Exception.Message)" -ForegroundColor Yellow
        }
    }
} else {
    Write-Host "  None found."
}

# ---------------------------------------------------------------------
# 2. Entra ID groups
# ---------------------------------------------------------------------

Write-Host "[2/4] Entra ID groups" -ForegroundColor Green

if ($adGroups) {
    foreach ($a in $adGroups) {
        try {
            if ($PSCmdlet.ShouldProcess($a.DisplayName, "Remove Entra ID group")) {
                Write-Host "  Removing $($a.DisplayName)"
                Remove-AzADGroup -ObjectId $a.Id -Confirm:$false -ErrorAction Stop
            }
        }
        catch {
            Write-Host "  Could not remove $($a.DisplayName): $($_.Exception.Message)" -ForegroundColor Yellow
        }
    }
} else {
    Write-Host "  None found."
}

# ---------------------------------------------------------------------
# 3. Resource groups - started in parallel, then waited on
# ---------------------------------------------------------------------

Write-Host "[3/4] Resource groups" -ForegroundColor Green

$jobs = @()

foreach ($g in $groups) {
    if ($PSCmdlet.ShouldProcess($g.ResourceGroupName, "Delete resource group and all contents")) {
        Write-Host "  Starting deletion of $($g.ResourceGroupName)"
        $jobs += Remove-AzResourceGroup -Name $g.ResourceGroupName -Force -AsJob
    }
}

if ($jobs.Count -gt 0) {
    Write-Host ""
    Write-Host "  Waiting for $($jobs.Count) deletion(s) to finish. This usually takes" -ForegroundColor Cyan
    Write-Host "  two to five minutes - leave this window open." -ForegroundColor Cyan
    Write-Host ""

    $null = Wait-Job -Job $jobs

    foreach ($j in $jobs) {
        if ($j.State -eq "Completed") {
            Write-Host "  Finished: $($j.Name)" -ForegroundColor Green
        } else {
            Write-Host "  FAILED:   $($j.Name) - state $($j.State)" -ForegroundColor Yellow
            $j.ChildJobs | ForEach-Object {
                if ($_.Error) { Write-Host "    $($_.Error)" -ForegroundColor Yellow }
            }
        }
    }

    Remove-Job -Job $jobs -Force -ErrorAction SilentlyContinue
}
elseif (-not $WhatIfPreference) {
    Write-Host "  None found."
}

# ---------------------------------------------------------------------
# 4. Verify - do not take the jobs' word for it
# ---------------------------------------------------------------------

Write-Host "[4/4] Verifying" -ForegroundColor Green

if ($WhatIfPreference) {
    Write-Host "  Skipped - this was a -WhatIf run, nothing was deleted."
    Write-Host ""
    return
}

$remainingGroups = @(Get-AzResourceGroup |
                     Where-Object { $_.ResourceGroupName -like "rg-$Prefix-*" })

$remainingAd = @()
try {
    $remainingAd = @(Get-AzADGroup -DisplayNameStartsWith "grp-$Prefix-" -ErrorAction SilentlyContinue)
} catch { }

$remainingAssignments = @()
try {
    $remainingAssignments = @(Get-AzRoleAssignment -Scope $subScope -ErrorAction SilentlyContinue |
                              Where-Object { $_.Scope -like "*rg-$Prefix-*" })
} catch { }

Write-Host ""

if (-not $remainingGroups -and -not $remainingAd -and -not $remainingAssignments) {
    Write-Host "=====================================================" -ForegroundColor Green
    Write-Host " PRACTICE ESTATE REMOVED - nothing left behind"        -ForegroundColor Green
    Write-Host "=====================================================" -ForegroundColor Green
    Write-Host ""
    Write-Host "You are no longer being charged for it."
    Write-Host ""
}
else {
    Write-Host "=====================================================" -ForegroundColor Yellow
    Write-Host " SOME ITEMS REMAIN"                                    -ForegroundColor Yellow
    Write-Host "=====================================================" -ForegroundColor Yellow
    Write-Host ""

    foreach ($g in $remainingGroups) {
        Write-Host "  Resource group: $($g.ResourceGroupName)" -ForegroundColor Yellow
    }
    foreach ($a in $remainingAd) {
        Write-Host "  Entra ID group: $($a.DisplayName)" -ForegroundColor Yellow
    }
    foreach ($a in $remainingAssignments) {
        $who = if ($a.DisplayName) { $a.DisplayName } else { "(deleted principal)" }
        Write-Host "  Role assignment: $who / $($a.RoleDefinitionName)" -ForegroundColor Yellow
    }

    Write-Host ""
    Write-Host "  A resource group can take a few more minutes to disappear."
    Write-Host "  Run this script again to check, or look in the portal."
    Write-Host ""
}
