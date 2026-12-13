# AZ-104 gap session: backup alerts and backup reports

[Back to the README](../../README.md)

12-11/12-2026 · Status: completed and verified; VMs deleted 12-12-2026; the vault `rsv-gaps` waits out soft delete · Resource group: `rg-az104-gaps` · Evidence files `gaps-*` are in [evidence](../evidence/)

## Why I did it

Lab 8 backed up and restored a VM, but two AZ-104 skills were still missing:

- **Getting notified by Azure Backup's built-in alerts.** Lab 8 didn't route them anywhere.
- **Backup reports.** They need the vault's diagnostic data in Log Analytics, which no lab had set up.

The easiest built-in alert to trigger on purpose is the security alert for **Delete Backup Data**, which fires when someone stops protection and deletes the backups.

## What I built

[`infra/az104-gaps/backup.bicep`](../../infra/az104-gaps/backup.bicep), based on Lab 8's `recovery-vault.bicep`:

| Piece | Detail |
|---|---|
| `rsv-gaps` | Recovery Services vault, LRS, soft delete **AlwaysOn** for 14 days. Soft delete has to be on for the Delete Backup Data alert to fire |
| `pol-vm-gaps` | Enhanced (V2) policy, daily at 10 PM Eastern, 7 days' retention, 1 day of instant restore |
| `diag-rsv-gaps-to-law` | Diagnostic setting to `law-monitoring-lab` (the workspace from my monitoring repo), **resource-specific** tables (`Dedicated`): CoreAzureBackup, AddonAzureBackupJobs, AddonAzureBackupPolicy, AddonAzureBackupStorage, AddonAzureBackupProtectedInstance, AzureBackupOperations. I left out the old Azure Backup alerts category on purpose |
| `apr-gaps-backup-to-email` | Alert processing rule (in the monitoring repo's `monitor.bicep`): any alert from monitor service "Azure Backup" in the resource group gets the action group `ag-lab-ops` |

Protection for `vm-ops` (B1s Ubuntu, from the gap session's shared build) was turned on with the CLI, as in Lab 8.

## Results

| Check | Result | Evidence |
|---|---|---|
| Configure backup | Completed (61 s) | `gaps-01` |
| On-demand backup | **27 min 17 s**: snapshot 8:10, transfer to vault 18:02, validate 0:31. 3,297 MB | `gaps-01`, `gaps-02` |
| Recovery point | File-system consistent, both tiers valid (instant snapshot and vault) | `gaps-01` |
| Scheduled backup that night | Ran at 10:26 PM, 7,099 s (about 2 hours), 2,493 MB | `gaps-02` |
| Report data in the workspace | 5 of the 6 tables had rows the next morning (CoreAzureBackup 26, Storage 10, Policy 8, ProtectedInstance 5, Jobs 3); all three jobs listed with duration and size | `gaps-02` |
| Stop protection and delete data | Completed at 10:21:53 AM on 12-12. Item `ProtectionStopped`, soft-deleted | `gaps-02` |
| Delete Backup Data alert | Fired **18 seconds later**: Sev0, target `rsv-gaps`, not suppressed | `gaps-02` |
| Email routed by the alert processing rule | "Fired:Sev0 Azure Monitor Alert Delete Backup Data on rsv-gaps" at 10:22:14 AM, in the action group's format | inbox |

A second email arrived 2 seconds before that one: "Important: A delete Azure Backup data alert has been activated for vm-ops". I didn't configure anything else to send email, so my guess is that it's Azure Backup's own default notification for this alert. I haven't confirmed where it comes from.

The empty table is AzureBackupOperations. My guess is that it records operations this test never did (like changing a policy), but I didn't confirm it.

The scheduled backup took four times as long as the on-demand one for less data. I don't know why; one night isn't enough to call it a pattern.

## Teardown and cost

`vm-ops` was deleted on 12-12-2026 with the other gap VMs. The vault can't be deleted while it holds soft-deleted data, so `rsv-gaps` stays until the 14 days run out (around 12-26). Soft-deleted VM backup data isn't charged. The instant restore snapshot collection Azure Backup created (`AzureBackup_vm-ops_...` in `AzureBackupRG_eastus_1`) is still there too; I'll check it and the session's real cost when I delete the vault.

The script's report line for the deleted item says "purge at 12/12/2026 10:21:57". That matches the delete time (4 seconds after it), not a purge date; with 14 days of soft delete I expect the data to go on about 12-26.

## Limitations

- One VM, one on-demand and one scheduled backup. I didn't restore from this vault (Lab 8 covered restores).
- I read the report tables with KQL, not in the Backup reports workbook in the portal.
- Only one built-in alert type was tested.
