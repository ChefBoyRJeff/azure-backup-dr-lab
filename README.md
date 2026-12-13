# Azure Backup and Recovery Lab

Backups that I proved by restoring them. In the first lab, a Backup vault protected a VM's OS disk and a storage account's blobs. I set recovery objectives first, destroyed the data on purpose, restored it, checked it with SHA-256 hashes, and timed it. In Lab 8, a Recovery Services vault backed up a whole VM, and Azure Site Recovery replicated it to West US for a test failover. Two of the first three tests failed, and the reasons are the most useful part. It's lab work in my own subscription, done while studying for AZ-104.

> **Status:** done and fully torn down. The Backup vault and its groups were deleted on 11-15-2026, and the last Lab 8 resources on 11-22-2026, each after its soft-delete window. A read-only check on 12-09-2026 found none of the project's 7 resource groups and no vaults, snapshots, restore point collections or leftover Site Recovery disks anywhere in the subscription. It put the project's actual cost at $0.94 ([check](docs/evidence/check-2026-12-09.txt)).

| Test | Data check | Recovery time | Target | Result |
|---|---|---|---|---|
| Disk restore, attempt 1 | Restored disk was damaged again on first boot | 10:38 | 30:00 | Failed ([RCA-001](docs/rca/rca-001-run-command-replay.md)) |
| Disk restore, attempt 2 | Both hashes match | 10:23 | 30:00 | Passed |
| Blob point-in-time restore | Changed and deleted blobs back, control blob unchanged | 26:27 | 15:00 | Missed the target ([RCA-002](docs/rca/rca-002-blob-rto-target.md)) |
| Lab 8: VM restore, Replace existing | 3 of 3 hashes match | 27:37 | 30:00 | Passed |
| Lab 8: Site Recovery test failover | 3 of 3 hashes match in West US | Job 2:27 | n/a | Data came back; recovery point age not proven ([RCA-004](docs/rca/rca-004-test-failover-stale-and-not-isolated.md)) |

## Architecture

```mermaid
flowchart LR
  subgraph lab1["Disk and blob lab (East US)"]
    bv["Backup vault bv-backup-lab<br/>managed identity, 4 scoped roles"]
    disk[("OS disk of vm-spoke-lab2")]
    sa[("Storage account<br/>versioning, change feed")]
    snap[("Snapshots<br/>rg-backup-snapshots")]
    rd[("Restored disk<br/>rg-backup-restore")]
  end
  subgraph lab8["Lab 8"]
    rsv["Recovery Services vault<br/>Enhanced policy"]
    vm["vm-dr01, East US<br/>private subnet"]
    asr["Site Recovery<br/>West US replica"]
  end
  bv -. "daily + on-demand" .-> disk
  disk -. snapshot .-> snap -. "restore to new disk" .-> rd -. "OS disk swap" .-> disk
  bv -. "point-in-time restore" .-> sa
  rsv -. "VM backup, Replace existing restore" .-> vm
  vm -- "replication (needs outbound HTTPS)" --> asr
```

Each lab has its own page with the full diagrams, design decisions and evidence: [disk and blob backup](docs/labs/disk-and-blob-backup.md) and [Lab 8: VM backup and Site Recovery](docs/labs/vm-backup-and-site-recovery.md).

## Choosing the tier

VM backup in a Recovery Services vault costs $10 a month per protected VM in East US. I checked that with the Azure Retail Prices API before I designed anything. The operational tier of a Backup vault (Azure Disk Backup plus operational blob backup) has no protected-instance fee and no vault storage charge. Snapshots bill at normal rates. That let me practice real restores for cents, with a $5 budget on the lab's resource groups. The trade-off is that the operational tier keeps everything in the same region and subscription, which I cover under limitations. Lab 8 went back and covered the services I'd skipped on cost, but kept billing to about a day.

## Disk backup and restore

I wrote test files to the VM's disk, recorded their SHA-256 hashes, took an on-demand backup, and then ran a destructive script with Run Command to simulate the incident. Disk Backup can't restore in place, so I restored to a new disk and swapped it in as the OS disk.

The first attempt failed verification even though the restore job succeeded. The restored disk came back with the destroyed data. I ruled out the obvious causes one at a time: there was only one recovery point and it was older than the incident, the restored disk pointed at that snapshot, and the VM really was running on the restored disk. Then I read the disk's own boot history and the VM agent's Run Command folders. The disk was a genuine pre-incident copy, but 20 seconds after first boot, the agent replayed the destructive script. The agent's record of what it had already run lives on the disk, and that record was older than the VM's latest command.

I predicted that the retry would replay whatever command came last. So I made the last command a read-only one, and that's what happened. Both hashes matched, with a recovery time of 10:23 against a 30-minute target ([RCA-001](docs/rca/rca-001-run-command-replay.md)). The lesson I keep: a successful restore job isn't recovery. Only verified data is.

## Blob point-in-time restore

The storage account had versioning, change feed and soft delete turned on, with operational backup keeping 7 days of continuous restore points. I overwrote and deleted blobs and left a control blob alone. Point-in-time restore brought back exactly the right data. It took 26:27 against my 15-minute target: 10:31 of finding my way through the portal and 15:22 for the restore job itself.

Microsoft documents that a point-in-time restore can take up to an hour even for a few changes. My target was the problem. I'd set it without checking how the service behaves ([RCA-002](docs/rca/rca-002-blob-rto-target.md)). For a single deleted file, undeleting it or promoting a previous version takes seconds. Point-in-time restore is for rolling back a whole container.

## VM backup (Lab 8)

`vm-dr01` ran in a private subnet with no outbound internet. VM backup still worked from there, because Azure takes the snapshot from the platform side. The VM uses Trusted Launch, so it needed the Enhanced policy. The backup job took 27:18, and the instant restore point existed after 8:11, before the transfer to the vault finished.

The first Replace existing restore was refused with `UserErrorVmNotShutDown`, because the VM has to be deallocated first. The second attempt passed with 3 of 3 hashes in 27:37, which includes the refused attempt. I also tried to change the vault's redundancy after protecting the VM, and Azure refused it as I'd predicted (`StorageModelModifyError`).

## Site Recovery (Lab 8)

I predicted that replication would fail from the private subnet, and it did. The agent installed, but registration timed out (ARM error `151192`, agent error `20507`). Backup works without the VM's network, but Site Recovery's Mobility agent runs inside the guest and needs outbound HTTPS. A public IP fixed it, which confirmed the cause, and the VM reached Protected in about 35 minutes ([RCA-003](docs/rca/rca-003-asr-registration-private-subnet.md)). In production I'd use a NAT gateway, a firewall or service tags instead. My subscription's cost policy blocks NAT gateways, and inbound traffic stayed denied.

The test failover brought the files back in West US, but I don't count it as a full pass. The VM's overnight auto-shutdown had paused replication. I started the drill before it caught up, so it most likely used a point about 19 hours old. A check on unchanged files can't tell an old point from a new one, and I skipped the marker file that would have. The test VM also landed in the default target VNet, which has internet access, so the drill wasn't isolated ([RCA-004](docs/rca/rca-004-test-failover-stale-and-not-isolated.md)).

## Backup alerts and reports (AZ-104 gap session)
A Recovery Services vault with resource-specific diagnostic tables in Log Analytics (the data Backup reports read) and an alert processing rule that sends Azure Backup's built-in alerts to an action group. An on-demand VM backup took 27 minutes. Stopping protection with "delete data" fired the Sev0 Delete Backup Data alert 18 seconds later, and the email arrived through the alert processing rule. The vault waits out its 14 days of soft delete before it can be deleted.

Details: [docs/labs/backup-alerts-and-reports.md](docs/labs/backup-alerts-and-reports.md).

## Least privilege and code

The Backup vault acts through its own managed identity, and it got four built-in roles, each at the narrowest scope:
- Disk Backup Reader on the one disk
- Disk Snapshot Contributor on the snapshot group
- Disk Restore Operator on the restore group
- Storage Account Backup Contributor on the one storage account

Nothing was assigned at subscription scope. Being subscription Owner doesn't give access to blob contents, so I gave myself Storage Blob Data Contributor on the account and used Entra ID sign-in (`--auth-mode login`), never account keys.

I built each vault in the portal first, then wrote it in Bicep from the exported state. What-if came back with 3 no change for the Backup vault ([m1-04](docs/evidence/m1-04-vault-bicep-whatif.txt)). For the Recovery Services vault it first showed two deletes on the policy, because Azure stores `duration: 0` and `durationType: Invalid` for "no archive tier." After I declared those, it came back clean ([lab8-07](docs/evidence/lab8-07-bicep-whatif.txt)).

## Cost

The whole project cost $0.94 in actual charges, from a Cost Management query over its 7 resource groups for 10-01-2026 to 12-09-2026 ([check](docs/evidence/check-2026-12-09.txt)). The disk and blob lab was $0.35, and $0.34 of that was the two restored 30 GB disks, which existed for about two days. The Backup vault and the operational backups themselves cost $0.00. Lab 8 was $0.59 against an estimate of under $1. That covered the VM, its public IP and disks, about a day of the $10 a month protected-instance fee, and Site Recovery's replica and cache storage. Site Recovery's own charge of $25 a month per VM didn't apply, because the first 31 days for each instance are free. The VM time for the disk tests was billed in my networking project's resource group, so it isn't in these numbers.

## Teardown

Order matters with backups. Azure Backup puts a delete lock on a protected storage account. Soft delete keeps a deleted backup item for 14 days and blocks deleting the vault. And deleting a backup instance doesn't delete its snapshots. In Lab 8, deleting the resource group that held the instant restore snapshot failed with no detail. By the time the soft-deleted item purged, Azure Backup had removed the snapshot itself, so the soft-delete hold is my best explanation, not a confirmed one. I confirmed every deletion by checking that the resource was gone, not by the exit code, because `az` crashed on several commands that succeeded anyway. The full order is in the [runbook](docs/runbooks/deploy-and-teardown.md).

## Repository layout

| Path | Contents |
|---|---|
| `infra/vault.bicep` | Backup vault with the disk and blob policies |
| `infra/lab8/recovery-vault.bicep` | Lab 8 Recovery Services vault and Enhanced VM policy |
| `infra/az104-gaps/backup.bicep` | AZ-104 gap session: vault, policy and the diagnostic setting for Backup reports |
| `infra/budget.bicep`, `budget.example.bicepparam` | $5 budget on the lab's resource groups; the real parameter file with my email is gitignored |
| `docs/labs/` | [Disk and blob backup](docs/labs/disk-and-blob-backup.md), [Lab 8](docs/labs/vm-backup-and-site-recovery.md), [backup alerts and reports](docs/labs/backup-alerts-and-reports.md) |
| `docs/rca/` | Four root cause reports |
| `docs/runbooks/` | [Deploy and tear down](docs/runbooks/deploy-and-teardown.md) |
| `docs/evidence/` | Sanitized command output for every milestone |
| `docs/` | The original [plan](docs/plan.md) and the [interview guide](docs/interview-guide.md) |

## Limitations

- Same region and subscription for the operational tier. It protects against deletion, corruption and bad changes, not against losing the region or the subscription. Production would use vaulted backups with cross-region restore.
- On the Backup vault, immutability and always-on soft delete were off so it could be torn down, and Azure rated its security level as Poor. Production would turn on immutability and add a Resource Guard.
- One VM, one storage account and a few MB of data, so restore times at scale will be different.
- I ran the restores from the portal, which cost about 10 minutes of the blob recovery time. Scripting them is the first improvement.
- Role assignments were made with the CLI, not in Bicep, and Lab 8's VM, network and replication were built in the portal.
- Lab 8 only ran a test failover, with no real failover or failback, and it didn't prove the recovery point age.

All test data is synthetic, and everything ran in my own Azure subscription.
