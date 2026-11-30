<#
.SYNOPSIS
    Deploys the KloudSkool PowerShell module practice estate.

.DESCRIPTION
    Creates a deliberately messy set of Azure resources so students have
    something real to find, report on and clean up during the PowerShell
    module. Everything created is prefixed so the student's own resources
    are never touched.

    No virtual machines are created. Running costs are small, but they are
    not zero - run Remove-PracticeEstate.ps1 when you have finished.

.PARAMETER Location
    Primary region. Everything lands here except the deliberately
    misplaced resource group.

.PARAMETER SecondaryLocation
    The "wrong" region, used to create a region-compliance finding. Any
    region that is not the primary one will do.

    Some regions are closed to new customers and will refuse resource
    creation with "RequestDisallowedByAzure". If that happens, just pass
    a different region here - nothing in the module depends on which
    one you use.

.PARAMETER Prefix
    Name prefix for everything created. Do not change this unless you
    also change it in the teardown script and in your lesson material.

.PARAMETER SkipIdentity
    Skips the Entra ID group and RBAC section. Use this if you do not
    have permission to create groups or role assignments in your tenant.

.EXAMPLE
    ./New-PracticeEstate.ps1

.EXAMPLE
    ./New-PracticeEstate.ps1 -Location westeurope -SecondaryLocation northeurope
#>

[CmdletBinding()]
param(
    [string]$Location          = "uksouth",
    [string]$SecondaryLocation = "ukwest",
    [string]$Prefix            = "ksps",
    [switch]$SkipIdentity
)

$ErrorActionPreference = "Stop"

# ---------------------------------------------------------------------
# Safety check - make sure we are pointed at the right subscription
# ---------------------------------------------------------------------

$context = Get-AzContext

if (-not $context) {
    Write-Host "You are not signed in. Run Connect-AzAccount first." -ForegroundColor Yellow
    return
}

Write-Host ""
Write-Host "This will create practice resources in:" -ForegroundColor Cyan
Write-Host "  Subscription : $($context.Subscription.Name)"
Write-Host "  Id           : $($context.Subscription.Id)"
Write-Host "  Account      : $($context.Account.Id)"
Write-Host ""
Write-Host "Everything created will be named with the prefix '$Prefix'."
Write-Host ""

$answer = Read-Host "Type YES to continue"

if ($answer -ne "YES") {
    Write-Host "Cancelled. Nothing was created." -ForegroundColor Yellow
    return
}

# ---------------------------------------------------------------------
# Storage account names must be globally unique, 3-24 chars, lowercase.
# Derive a short stable suffix from the subscription id so that re-runs
# produce the same names.
# ---------------------------------------------------------------------

$hash   = [System.Security.Cryptography.SHA256]::Create().ComputeHash(
              [System.Text.Encoding]::UTF8.GetBytes($context.Subscription.Id))
$suffix = (($hash | ForEach-Object { $_.ToString("x2") }) -join "").Substring(0, 6)

Write-Host ""
Write-Host "Using unique suffix: $suffix" -ForegroundColor Cyan
Write-Host ""

# Standard tag set used on the resources that are meant to be correct
$goodTags = @{
    Owner       = "faisal@example.com"
    Environment = "Practice"
    CostCentre  = "KS-TRAINING"
}

function New-EstateResourceGroup {
    param([string]$Name, [string]$Region, [hashtable]$Tags)

    $existing = Get-AzResourceGroup -Name $Name -ErrorAction SilentlyContinue

    if ($existing) {
        Write-Host "  Resource group $Name already exists - skipping"
        return $existing
    }

    Write-Host "  Creating resource group $Name ($Region)"

    if ($Tags) {
        return New-AzResourceGroup -Name $Name -Location $Region -Tag $Tags
    }
    return New-AzResourceGroup -Name $Name -Location $Region
}

# ---------------------------------------------------------------------
# 1. Resource groups
# ---------------------------------------------------------------------

Write-Host "[1/6] Resource groups" -ForegroundColor Green

$rgProd    = "rg-$Prefix-prod-01"
$rgDev     = "rg-$Prefix-dev-01"
$rgTest    = "rg-$Prefix-test-01"
$rgLegacy  = "rg-$Prefix-legacy-01"
$rgArchive = "rg-$Prefix-archive-01"

New-EstateResourceGroup -Name $rgProd    -Region $Location          -Tags $goodTags | Out-Null
New-EstateResourceGroup -Name $rgDev     -Region $Location                           | Out-Null
New-EstateResourceGroup -Name $rgTest    -Region $SecondaryLocation                   | Out-Null
New-EstateResourceGroup -Name $rgLegacy  -Region $Location                            | Out-Null
New-EstateResourceGroup -Name $rgArchive -Region $Location          -Tags $goodTags | Out-Null

# ---------------------------------------------------------------------
# 2. Storage accounts - the three tag failure modes, plus one control
# ---------------------------------------------------------------------

Write-Host "[2/6] Storage accounts" -ForegroundColor Green

function New-EstateStorage {
    param(
        [string]$Name,
        [string]$ResourceGroup,
        [string]$Region,
        [hashtable]$Tags
    )

    $existing = Get-AzStorageAccount -ResourceGroupName $ResourceGroup `
                                     -Name $Name -ErrorAction SilentlyContinue
    if ($existing) {
        Write-Host "  Storage account $Name already exists - skipping"
        return
    }

    Write-Host "  Creating storage account $Name"

    $params = @{
        ResourceGroupName = $ResourceGroup
        Name              = $Name
        Location          = $Region
        SkuName           = "Standard_LRS"
        Kind              = "StorageV2"
        AllowBlobPublicAccess = $false
    }

    if ($Tags) { $params["Tag"] = $Tags }

    try {
        New-AzStorageAccount @params -ErrorAction Stop | Out-Null
    }
    catch {
        $detail = $_.Exception.Response.Content

        if ($detail -match "not accepting new customers" -or
            $detail -match "RequestDisallowedByAzure" -or
            $detail -match "LocationNotAvailableForResourceType") {

            Write-Host ""
            Write-Host "  The region '$Region' will not accept new resources on this" -ForegroundColor Yellow
            Write-Host "  subscription. This is an Azure capacity restriction, not"    -ForegroundColor Yellow
            Write-Host "  something you have done wrong."                              -ForegroundColor Yellow
            Write-Host ""
            Write-Host "  Pick a different region and run the script again:"           -ForegroundColor Yellow
            Write-Host ""
            Write-Host "    Get-AzLocation | Select-Object Location, DisplayName"
            Write-Host "    ./New-PracticeEstate.ps1 -SecondaryLocation <region>"
            Write-Host ""
            Write-Host "  Delete the resource group in the bad region first:"          -ForegroundColor Yellow
            Write-Host "    Remove-AzResourceGroup -Name $ResourceGroup -Force"
            Write-Host ""
            throw "Region '$Region' is not available on this subscription."
        }

        throw
    }
}

# CONTROL - fully tagged, correct region. Should produce no findings.
New-EstateStorage -Name "st${Prefix}prod$suffix" -ResourceGroup $rgProd `
                  -Region $Location -Tags $goodTags

# FAULT 1 - no tags at all
New-EstateStorage -Name "st${Prefix}dev$suffix" -ResourceGroup $rgDev `
                  -Region $Location

# FAULT 2 - has tags, but no Owner key
New-EstateStorage -Name "st${Prefix}legacy$suffix" -ResourceGroup $rgLegacy `
                  -Region $Location `
                  -Tags @{ Environment = "Legacy"; CostCentre = "UNKNOWN" }

# FAULT 3 - Owner key exists but is empty, and it is in the wrong region
New-EstateStorage -Name "st${Prefix}test$suffix" -ResourceGroup $rgTest `
                  -Region $SecondaryLocation `
                  -Tags @{ Owner = ""; Environment = "Test" }

# ---------------------------------------------------------------------
# 3. Network - a vnet so the orphaned NIC has somewhere to live
# ---------------------------------------------------------------------

Write-Host "[3/6] Virtual network" -ForegroundColor Green

$vnetName = "vnet-$Prefix-01"
$vnet = Get-AzVirtualNetwork -ResourceGroupName $rgDev -Name $vnetName -ErrorAction SilentlyContinue

if (-not $vnet) {
    Write-Host "  Creating virtual network $vnetName"

    $subnet = New-AzVirtualNetworkSubnetConfig -Name "snet-default" `
                                               -AddressPrefix "10.42.1.0/24"

    $vnet = New-AzVirtualNetwork -ResourceGroupName $rgDev `
                                 -Name $vnetName `
                                 -Location $Location `
                                 -AddressPrefix "10.42.0.0/16" `
                                 -Subnet $subnet `
                                 -Tag $goodTags
} else {
    Write-Host "  Virtual network $vnetName already exists - skipping"
}

# ---------------------------------------------------------------------
# 4. Orphaned resources - the things nobody cleaned up
# ---------------------------------------------------------------------

Write-Host "[4/6] Orphaned resources" -ForegroundColor Green

function New-EstateDisk {
    param(
        [string]$Name,
        [string]$ResourceGroup,
        [string]$Region,
        [hashtable]$Tags
    )

    $existing = Get-AzDisk -ResourceGroupName $ResourceGroup -DiskName $Name -ErrorAction SilentlyContinue
    if ($existing) {
        Write-Host "  Disk $Name already exists - skipping"
        return
    }

    Write-Host "  Creating unattached disk $Name"

    $diskParams = @{
        Location     = $Region
        DiskSizeGB   = 32
        SkuName      = "Standard_LRS"
        CreateOption = "Empty"
    }

    # Only pass -Tag when there are tags; passing $null throws.
    if ($Tags) { $diskParams["Tag"] = $Tags }

    $config = New-AzDiskConfig @diskParams

    New-AzDisk -ResourceGroupName $ResourceGroup -DiskName $Name -Disk $config | Out-Null
}

# Untagged orphan
New-EstateDisk -Name "disk-$Prefix-orphan-01" -ResourceGroup $rgDev -Region $Location

# Tagged orphan - still a cost problem even though the tagging is fine
New-EstateDisk -Name "disk-$Prefix-orphan-02" -ResourceGroup $rgTest `
               -Region $SecondaryLocation -Tags $goodTags

# Unattached public IP
$pipName = "pip-$Prefix-orphan-01"
$pip = Get-AzPublicIpAddress -ResourceGroupName $rgTest -Name $pipName -ErrorAction SilentlyContinue

if (-not $pip) {
    Write-Host "  Creating unattached public IP $pipName"
    New-AzPublicIpAddress -ResourceGroupName $rgTest `
                          -Name $pipName `
                          -Location $SecondaryLocation `
                          -AllocationMethod Static `
                          -Sku Standard | Out-Null
} else {
    Write-Host "  Public IP $pipName already exists - skipping"
}

# NIC attached to no virtual machine
$nicName = "nic-$Prefix-orphan-01"
$nic = Get-AzNetworkInterface -ResourceGroupName $rgDev -Name $nicName -ErrorAction SilentlyContinue

if (-not $nic) {
    Write-Host "  Creating orphaned network interface $nicName"
    $vnet = Get-AzVirtualNetwork -ResourceGroupName $rgDev -Name $vnetName
    New-AzNetworkInterface -ResourceGroupName $rgDev `
                           -Name $nicName `
                           -Location $Location `
                           -SubnetId $vnet.Subnets[0].Id | Out-Null
} else {
    Write-Host "  Network interface $nicName already exists - skipping"
}

# ---------------------------------------------------------------------
# 5. Entra ID and RBAC
# ---------------------------------------------------------------------

$identityCreated = $false

if ($SkipIdentity) {
    Write-Host "[5/6] Identity section skipped (-SkipIdentity)" -ForegroundColor Yellow
}
else {
    Write-Host "[5/6] Entra ID groups and role assignments" -ForegroundColor Green

    try {
        $subScope  = "/subscriptions/$($context.Subscription.Id)"
        $prodScope = "$subScope/resourceGroups/$rgProd"

        # --- An over-permissive assignment: a group with Owner on prod ---

        $appGroupName = "grp-$Prefix-app-team"
        $appGroup = Get-AzADGroup -DisplayName $appGroupName -ErrorAction SilentlyContinue

        if (-not $appGroup) {
            Write-Host "  Creating group $appGroupName"
            $appGroup = New-AzADGroup -DisplayName $appGroupName `
                                      -MailNickname "grp$Prefix-appteam"
            Start-Sleep -Seconds 20   # allow directory replication
        } else {
            Write-Host "  Group $appGroupName already exists - skipping"
        }

        $existingAssignment = Get-AzRoleAssignment -ObjectId $appGroup.Id `
                                                   -Scope $prodScope `
                                                   -RoleDefinitionName "Owner" `
                                                   -ErrorAction SilentlyContinue

        if (-not $existingAssignment) {
            Write-Host "  Granting Owner on $rgProd to $appGroupName (deliberately too much)"

            # Role assignment can fail immediately after group creation while
            # the directory replicates, so retry a few times.
            $attempt = 1
            while ($attempt -le 5) {
                try {
                    New-AzRoleAssignment -ObjectId $appGroup.Id `
                                         -RoleDefinitionName "Owner" `
                                         -Scope $prodScope `
                                         -ErrorAction Stop | Out-Null
                    break
                }
                catch {
                    if ($attempt -eq 5) { throw }
                    Write-Host "    Not ready yet, retrying ($attempt of 5)..."
                    Start-Sleep -Seconds 15
                    $attempt++
                }
            }
        } else {
            Write-Host "  Owner assignment already exists - skipping"
        }

        # --- An orphaned assignment: assign a role, then delete the group ---

        $tempGroupName = "grp-$Prefix-temp-contractors"
        $tempGroup = Get-AzADGroup -DisplayName $tempGroupName -ErrorAction SilentlyContinue

        if (-not $tempGroup) {
            Write-Host "  Creating temporary group $tempGroupName"
            $tempGroup = New-AzADGroup -DisplayName $tempGroupName `
                                       -MailNickname "grp$Prefix-tempcontractors"
            Start-Sleep -Seconds 20

            Write-Host "  Granting Reader on $rgDev to $tempGroupName"

            $attempt = 1
            while ($attempt -le 5) {
                try {
                    New-AzRoleAssignment -ObjectId $tempGroup.Id `
                                         -RoleDefinitionName "Reader" `
                                         -Scope "$subScope/resourceGroups/$rgDev" `
                                         -ErrorAction Stop | Out-Null
                    break
                }
                catch {
                    if ($attempt -eq 5) { throw }
                    Write-Host "    Not ready yet, retrying ($attempt of 5)..."
                    Start-Sleep -Seconds 15
                    $attempt++
                }
            }

            Write-Host "  Deleting $tempGroupName - this leaves the role assignment orphaned"
            Remove-AzADGroup -ObjectId $tempGroup.Id -Confirm:$false
        } else {
            Write-Host "  Temporary group still exists - deleting it to orphan its assignment"
            Remove-AzADGroup -ObjectId $tempGroup.Id -Confirm:$false
        }

        $identityCreated = $true
    }
    catch {
        Write-Host ""
        Write-Host "  Could not complete the identity section." -ForegroundColor Yellow
        Write-Host "  Reason: $($_.Exception.Message)" -ForegroundColor Yellow
        Write-Host ""
        Write-Host "  This usually means your account cannot create groups in the" -ForegroundColor Yellow
        Write-Host "  directory, or cannot create role assignments on this subscription." -ForegroundColor Yellow
        Write-Host "  The resource part of the estate was still created, so lessons 10-17" -ForegroundColor Yellow
        Write-Host "  and 21-25 will work. Lessons 18-20 will need a different tenant." -ForegroundColor Yellow
        Write-Host ""
    }
}

# ---------------------------------------------------------------------
# 6. Summary
# ---------------------------------------------------------------------

Write-Host "[6/6] Done" -ForegroundColor Green
Write-Host ""
Write-Host "=====================================================" -ForegroundColor Cyan
Write-Host " PRACTICE ESTATE CREATED" -ForegroundColor Cyan
Write-Host "=====================================================" -ForegroundColor Cyan
Write-Host ""
Write-Host "Resource groups ............................ 5"
Write-Host "Resources .................................. 9"
Write-Host ""
Write-Host "Findings your tool should discover:"
Write-Host ""
Write-Host "  Ownership problems, by type:"
Write-Host "    Tags property is null .................. 2   (NIC, public IP)"
Write-Host "    Tags property is an empty hashtable .... 2   (storage, disk)"
Write-Host "    Tags present but no Owner key .......... 1"
Write-Host "    Owner key present but blank ............ 1"
Write-Host "    -> total with no usable owner .......... 6"
Write-Host ""
Write-Host "  Correctly tagged (should NOT appear) ..... 3"
Write-Host ""
Write-Host "  Resources outside the primary region ..... 3"
Write-Host "  Empty resource groups .................... 1"
Write-Host "  Orphaned resources ....................... 4"
Write-Host "      2 unattached disks, 1 public IP, 1 NIC"
Write-Host ""
Write-Host "  Note: a filter of '-not `$_.Tags' finds only 2 of the 6." -ForegroundColor Yellow
Write-Host "  An empty hashtable is truthy in PowerShell."              -ForegroundColor Yellow

if ($identityCreated) {
Write-Host ""
Write-Host "  Over-permissive role assignments ........ 1"
Write-Host "      grp-$Prefix-app-team has Owner on $rgProd"
Write-Host "  Orphaned role assignments ............... 1"
Write-Host "      assignment on $rgDev points at a deleted group"
}

Write-Host ""
Write-Host "-----------------------------------------------------" -ForegroundColor Yellow
Write-Host " This estate costs a small amount per day to run."     -ForegroundColor Yellow
Write-Host " Run ./Remove-PracticeEstate.ps1 when you have"        -ForegroundColor Yellow
Write-Host " finished the module."                                 -ForegroundColor Yellow
Write-Host "-----------------------------------------------------" -ForegroundColor Yellow
Write-Host ""
