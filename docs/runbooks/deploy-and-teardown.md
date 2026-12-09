# Deploy and tear down

[Back to the README](../../README.md)

How I built both labs and how I took them down. Teardown order matters for backups: locks, soft delete and snapshots all block a plain resource group delete.

## Prerequisites

- An Azure subscription where you can create resources and role assignments (Owner, or Contributor + User Access Administrator)
- Azure CLI with the `dataprotection` extension (tested with CLI 2.90.0 and extension 1.14.0), Bicep 0.48+, PowerShell 7
- An existing Linux VM to protect. This lab used Project 1's `vm-spoke-lab2`.

## Build the disk and blob lab

1. Resource groups and budget (M0)
   ```powershell
   az group create -n rg-backup-lab -l eastus
   az group create -n rg-backup-snapshots -l eastus
   az group create -n rg-backup-restore -l eastus
   Copy-Item infra\budget.example.bicepparam infra\budget.local.bicepparam   # then set your email
   az deployment sub what-if -l eastus -f infra\budget.bicep -p infra\budget.local.bicepparam
   az deployment sub create  -l eastus -f infra\budget.bicep -p infra\budget.local.bicepparam
   ```
2. Vault and policies (M1): `az deployment group create -g rg-backup-lab -f infra\vault.bicep`
3. Vault identity roles (M1): assign the three disk roles at the scopes in the architecture table, using `--assignee-object-id` with `--assignee-principal-type ServicePrincipal`. Result: [m1-03](../evidence/m1-03-vault-identity-roles.txt).
4. Disk backup (M2): write test data and record its hashes, deallocate the VM, configure backup with `pol-disk-daily` and snapshot RG `rg-backup-snapshots`, then Backup now ([m2-01](../evidence/m2-01-marker-baseline.txt), [m2-02](../evidence/m2-02-disk-backup.txt)).
5. Disk restore (M3): restore the recovery point to a new disk in `rg-backup-restore`, run `az vm update --os-disk <restored disk id>`, start the VM, and verify the hashes. Read [RCA-001](../rca/rca-001-run-command-replay.md) first.
6. Blob backup and restore (M4): create a storage account with hierarchical namespace off, assign the storage role to the vault and a data role to yourself, configure backup with `pol-blob-operational`, then run a point-in-time restore ([m4-01](../evidence/m4-01-storage-and-roles.txt) to [m4-04](../evidence/m4-04-incident-restore.txt)).

Lab 8 (VM backup and Site Recovery) was built in the portal for practice; only its vault is in code ([`infra/lab8/recovery-vault.bicep`](../../infra/lab8/recovery-vault.bicep)). The steps and their predictions are in the [Lab 8 page](../labs/vm-backup-and-site-recovery.md) and the `lab8-*` evidence.

## Tear down the disk and blob lab

Order matters. The backup lock blocks deleting the storage account, soft delete blocks deleting the vault, and snapshots aren't removed with the backup instance.

1. Delete the backup instances. Azure Backup removed its own storage delete lock when blob protection stopped.
2. Remove the storage roles, then delete the storage account.
3. Delete the snapshots explicitly (they survived the instance deletion) and the restored disks.
4. Remove the vault identity's disk roles before deleting the vault, so nothing is left as an "Unknown" principal.
5. Delete the empty snapshot and restore resource groups.
6. After the purge (done 11-15-2026, 05:07 PM–05:08 PM EST): with 0 active and 0 soft-deleted backup instances
   confirmed first, I deleted the two policies, the vault, and the now-empty `rg-backup-lab`, then recorded the
   budget's November spend ($0.16) and deleted the budget. Each deletion was confirmed by checking the resource was
   gone, not by the exit code ([m5-03](../evidence/m5-03-final-teardown.txt)).

The disk instance was soft-deleted for 14 days. The blob instance wasn't, because operational blob backup keeps no data in the vault. Full record: [m5-02](../evidence/m5-02-teardown.txt).

## Tear down Lab 8

Done 11-08-2026 ([lab8-06](../evidence/lab8-06-teardown.txt)):
1. Cleaned up the test failover and disabled replication.
2. Deleted both Site Recovery resource groups.
3. Deleted the VM, its disks (including `ms-asr-<id>`), public IP, VNet, NSG and SSH key resource.
4. Removed the downloaded private key from the PC.

Finished 11-22-2026, after the soft-deleted backup item purged ([lab8-08](../evidence/lab8-08-final-teardown.txt)):
1. Confirmed `rsv-dr-backup` had no backup items left.
2. The restore point collection in `AzureBackupRG_eastus_1` was already gone; Azure Backup removed it after the purge.
3. Deleted `AzureBackupRG_eastus_1`, `rsv-dr-backup` and `rg-dr-lab`, then checked by state, not exit codes: both groups
   gone, 0 Recovery Services vaults in the subscription.

Lesson: deleting a resource group doesn't override a hold on what's inside it. ARM tries to delete each resource and rolls the group back if one fails.
