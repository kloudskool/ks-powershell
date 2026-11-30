# KloudSkool PowerShell practice estate

Scripts for the KloudSkool **PowerShell Fundamentals** module.

`New-PracticeEstate.ps1` builds a small, deliberately messy Azure estate in your own subscription: missing and broken tags, a resource in the wrong region, an empty resource group, orphaned disks, a public IP and a network interface, an over-permissive role assignment and one pointing at a deleted group. Through the module you write PowerShell that finds, reports on and cleans up these problems.

`Remove-PracticeEstate.ps1` deletes all of it when you've finished.

Everything is named with the prefix `ksps`, so nothing of yours is touched. No virtual machines are created.

## Before you start

- An Azure subscription you're allowed to create resources in.
- **Cost:** roughly £5 to £6 a month while it exists (two small unattached disks and a static public IP; the rest is near free). Run the remove script when you finish the module.

## Set it up (Azure Cloud Shell, PowerShell)

Cloud Shell already has the Az module and is already signed in, so it's the easiest place to run this.

1. In the Azure portal, open **Cloud Shell** (the `>_` icon at the top) and choose **PowerShell**.
2. Download the scripts:

   ```powershell
   git clone https://github.com/kloudskool/ks-powershell.git
   cd ks-powershell
   ```

3. Check which subscription you're pointed at:

   ```powershell
   Get-AzContext
   ```

   If it's the wrong one: `Set-AzContext -Subscription "<subscription name or id>"`

4. Build the estate. Type `YES` when asked:

   ```powershell
   ./New-PracticeEstate.ps1
   ```

   It takes about 3 to 5 minutes and ends with a summary of everything your scripts should find.

Already cloned it before? Run `cd ~/ks-powershell; git pull` to get the latest version.

## If something goes wrong

| What you see | What to do |
|---|---|
| `You are not signed in` | Run `Connect-AzAccount`, then run the script again. |
| `Region '...' is not available on this subscription` | Delete the resource group it names, then pick another region: `./New-PracticeEstate.ps1 -SecondaryLocation northeurope` |
| `Could not complete the identity section` | Your account can't create Entra ID groups or role assignments (common on work or university tenants). Everything else was created. Run with `-SkipIdentity` next time. The role-assignment lessons need a tenant you own. |
| It stopped halfway | Run it again. It skips anything that already exists. |

## Running it on your own computer instead

You need PowerShell 7 and the Az module:

```powershell
Install-Module Az -Scope CurrentUser
Connect-AzAccount
```

On Windows, if scripts are blocked, run once: `Set-ExecutionPolicy -Scope CurrentUser RemoteSigned`

Then download the scripts with `git clone` as above and follow steps 3 and 4.

## Clean up when you finish the module

```powershell
cd ~/ks-powershell
./Remove-PracticeEstate.ps1 -WhatIf     # shows what would be deleted, deletes nothing
./Remove-PracticeEstate.ps1             # type DELETE to confirm
```

It waits for every deletion to finish and then checks that nothing is left. If it reports items remaining, wait a few minutes and run it again.
