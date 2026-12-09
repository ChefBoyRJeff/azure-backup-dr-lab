# Disk and blob backup (Backup vault)

[Back to the README](../../README.md)

The first part of the project, built and tested from 10-30-2026 to 11-01-2026 as milestones M0 to M4. Teardown (M5) started on 11-01-2026 and finished on 11-15-2026, after the vault's soft-delete window. A Backup vault protected two things: the OS disk of `vm-spoke-lab2` from my networking project (Azure Disk Backup) and a storage account (operational blob backup). Evidence files `m0-*` to `m5-*` are in [evidence](../evidence/).

## Results

| Test | Data verified | RTO measured | Target | Result |
|---|---|---|---|---|
| Disk restore, attempt 1 | Failed: restored disk re-damaged on first boot | 10:38 | ≤ 30:00 | FAIL, see [RCA-001](../rca/rca-001-run-command-replay.md) |
| Disk restore, attempt 2 | Both hashes match | 10:23 | ≤ 30:00 | PASS |
| Blob point-in-time restore | Overwritten and deleted blobs restored, control blob unchanged | 26:27 | ≤ 15:00 | FAIL, see [RCA-002](../rca/rca-002-blob-rto-target.md) |

RPO (Recovery Point Objective): disk backups run daily, so the worst case is just under 24 h. In the test, the on-demand recovery point was 5½ minutes before the incident. Blob operational backup is continuous: any second inside the 7-day window can be restored.

## Architecture

```mermaid
flowchart LR
  subgraph rgvm["rg-hubspoke-vms (Project 1, existing)"]
    vm["vm-spoke-lab2<br/>Ubuntu, B1s"] --- osd[("OS disk<br/>30 GB Standard SSD")]
  end
  subgraph rglab["rg-backup-lab"]
    bv["Backup vault bv-backup-lab<br/>system-assigned identity"]
    sa[("Storage account<br/>container labdata")]
  end
  subgraph rgsnap["rg-backup-snapshots"]
    snap[("Incremental snapshots")]
  end
  subgraph rgres["rg-backup-restore"]
    rd[("Restored disk")]
  end
  bv -- "Disk Backup Reader" --> osd
  bv -- "Disk Snapshot Contributor" --> snap
  bv -- "Disk Restore Operator" --> rd
  bv -- "Storage Account Backup Contributor" --> sa
  osd -. "daily + on-demand backup" .-> snap
  snap -. "restore to new disk" .-> rd
  rd -. "OS disk swap" .-> vm
  sa -. "point-in-time restore, in place" .-> sa
```

| Resource group | Contents | Vault identity's role (least privilege) |
|---|---|---|
| `rg-backup-lab` | Backup vault, blob storage account | Storage Account Backup Contributor on the storage account only |
| `rg-hubspoke-vms` (Project 1) | Source VM and disk | Disk Backup Reader on the one disk only |
| `rg-backup-snapshots` | Snapshots taken by Disk Backup | Disk Snapshot Contributor on this RG |
| `rg-backup-restore` | Disks restored from recovery points | Disk Restore Operator on this RG |

These are the roles Microsoft documents for each operation ("Use only the role definitions provided in the documentation"). Nothing was assigned at subscription scope. My own account received Storage Blob Data Contributor on the storage account only, so uploads and downloads used Entra ID sign-in (`--auth-mode login`) and never account keys.

## Design decisions

| Decision | Alternative | Why |
|---|---|---|
| Backup vault, operational tier (Disk Backup + operational blob backup) | VM backup in a Recovery Services vault | VM backup carries a $10/month protected-instance fee (Azure Retail Prices API, East US). The operational tier has no protected-instance fee and no vault storage charge; snapshots bill at standard rates. Target lab cost under $1. |
| Restore to a new disk and swap the OS disk | Restore in place | Disk Backup doesn't support original-location restore. Keeping the original disk detached also made rollback trivial. |
| Snapshots and restores in separate resource groups | Everything in one RG | The vault's identity gets write access only where backups and restores land, and the budget can filter by RG. |
| Budget filtered by resource group | Filter by tag | Snapshots created by Azure Backup don't inherit our tags. |
| Vault and policies built in the portal, then codified in Bicep from exported state | Bicep first | Learn the settings, then prove the code matches what Azure stores: `what-if` reported 3 no change ([m1-04](../evidence/m1-04-vault-bicep-whatif.txt)). |
| Blob policy created from an explicit operational-only definition | Portal or default template | The portal wouldn't allow unchecking the paid vaulted tier, and the CLI default template is vaulted too ([m1-02](../evidence/m1-02-backup-policies.txt)). |
| Verification by SHA-256 of known data with a random nonce | "Job succeeded" | A completed job proves nothing about the data. Attempt 1 is the proof: the job succeeded, and the data was wrong. |

## Evidence

| Milestone | Evidence | What it proves |
|---|---|---|
| M0 Budget | `m0-01` to `m0-03` | Budget deployed by Bicep; drift check clean except the `@secure()` email |
| M1 Vault | `m1-01` to `m1-04` | Vault settings, policies, exact role scopes, Bicep what-if 3 no change |
| M2 Disk backup | `m2-01`, `m2-02` | Baseline hashes; backup job 3:37; recovery point taken after the baseline |
| M3 Disk restore | `m3-01` to `m3-03` | Attempt 1 FAIL and its forensic diagnosis; attempt 2 PASS with hash match |
| M4 Blob restore | `m4-01` to `m4-04` | Backup's changes to the account; PITR restore; hash match; RTO miss |
| M5 Teardown | `m5-01`, `m5-02`, `m5-03` | Inventory before deletion; every deletion and its verification; the final deletions after the purge |

## RTO breakdowns

| Disk, attempt 2 | Time |
|---|---|
| Restore (portal + job) | 6:32 |
| OS disk swap | 0:34 |
| VM start | 1:13 |
| Agent settle wait (90 s safeguard, see RCA-001) + verify | 2:05 |
| Total | 10:23 |

| Blob PITR | Time |
|---|---|
| Detection to restore job start (portal navigation) | 10:31 |
| Restore job | 15:22 |
| Download and verify | 0:34 |
| Total | 26:27 |

## Smaller findings

These are recorded in the evidence notes.

- The portal budget filter can't select empty resource groups; Bicep accepts their names.
- What-if flagged date-only strings against stored ISO timestamps; declaring exactly what Azure stores fixed it.
- The vault API rejected turning soft delete Off (`DppAlwaysOnSoftDeleteStateMandatory`): the current API version only accepts Always-On.
- On Windows, `az` is a `.cmd` file, so a JMESPath such as `length(@)` gets misparsed by `cmd.exe`. Counting in PowerShell avoids it.
- The `az` client crashed (`0xC0000005`) on several commands that succeeded anyway; state checks, not exit codes, confirmed the outcome.

## Limitations

- Same region, same subscription. Operational-tier backups are snapshots. They protect against deletion, corruption, and bad changes, but not against losing the region or the subscription. Snapshots in the operational store are zone-redundant, which covers the loss of one zone.
- One VM, one storage account, a few MB of data. Restore times at scale will differ; Microsoft documents PITR time scaling with the number of changes.
- The storage account allowed public network access, gated by Entra ID and RBAC. Production would use selected networks or a private endpoint.
- Shared-key access was left enabled but never used. Disabling it is a production hardening step.
- Restores were run from the portal, which cost about 10 minutes of the blob RTO.
- Role assignments aren't in Bicep. They were created with the CLI; declaring them in Bicep would have generated different names and collided.
- The disk policy schedule uses a fixed UTC−5 offset ("Eastern Standard Time"), so the local run time shifts by an hour across daylight saving.
