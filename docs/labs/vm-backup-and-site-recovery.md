# Lab 8: Azure VM backup and Site Recovery

[Back to the README](../../README.md)

Added on 11-07-2026 and 11-08-2026 to cover the two services the original design declined on cost:
- Azure VM backup in a Recovery Services vault;
- Azure Site Recovery (ASR) replication to a second region.

It was kept cheap:
- one B1s VM with a Standard HDD disk;
- backup protection stopped the same day;
- replication torn down right after the drill.

Every test had predictions recorded first ([lab8-01](../evidence/lab8-01-build.txt) to [lab8-05](../evidence/lab8-05-test-failover.txt)).

## Results

| Test | Result | Measured |
|---|---|---|
| VM backup, Enhanced policy, VM with no outbound internet | Completed | Job 27:18. Snapshot 8:11; the instant restore point existed before the vault transfer finished. |
| Change vault redundancy after protecting the VM | Refused as predicted (`StorageModelModifyError`) | n/a |
| Restore, Replace existing, attempt 1 | Failed: Refused: `UserErrorVmNotShutDown` (VM must be deallocated) | n/a |
| Restore, Replace existing, attempt 2 | 3 of 3 hashes match the baseline | RTO 27:37 against 30:00 |
| Enable replication from the private subnet | Failed: `151192` / agent `20507` ([RCA-003](../rca/rca-003-asr-registration-private-subnet.md)) | Failed after about 33 min |
| Enable replication with outbound HTTPS | Protected, health Normal | About 35 min |
| Test failover to West US | 3 of 3 hashes match; RPO not proven; not isolated ([RCA-004](../rca/rca-004-test-failover-stale-and-not-isolated.md)) | Job 2:27 |
| Vault as code (Bicep what-if) | NoChange on vault and policy, after one fix | n/a |

## Architecture

```mermaid
flowchart LR
  subgraph east["East US"]
    subgraph rgdr["rg-dr-lab"]
      vm["vm-dr01<br/>Ubuntu 24.04, B1s, Trusted Launch<br/>private subnet, NSG default rules"] --- disk[("OS disk<br/>30 GB Standard HDD")]
      rsv["Recovery Services vault rsv-dr-backup<br/>LRS, Enhanced policy pol-vm-enhanced"]
    end
    subgraph rgbk["AzureBackupRG_eastus_1 (created by Azure Backup)"]
      rpc[("Restore point collection<br/>instant restore snapshots")]
    end
    cache[("Site Recovery cache<br/>storage account")]
  end
  subgraph west["West US"]
    asrv["Site Recovery vault<br/>Site-recovery-vault-westus"]
    replica[("Replica disk")]
    test["vm-dr01-test<br/>test failover VM in vnet-dr-asr"]
  end
  rsv -. "backup: platform snapshot,<br/>no VM network needed" .-> rpc
  rpc -. "Replace existing restore" .-> disk
  vm -- "Mobility agent: outbound HTTPS<br/>(needed a public IP, RCA-003)" --> cache
  cache -. "replication" .-> replica
  asrv --- replica
  replica -. "test failover (RCA-004)" .-> test
```

## Design decisions

| Decision | Alternative | Why |
|---|---|---|
| Recovery Services vault, LRS, cross-region restore off | GRS with cross-region restore | Cheapest. Redundancy locks after the first protected item, and the lab proved it (portal greyed out, `StorageModelModifyError`). |
| Enhanced policy (V2): daily at 22:00 Eastern, 7-day retention, 1-day instant restore | Standard policy | The VM uses Trusted Launch (portal default), which the portal protects only with the Enhanced policy. Minimum retention keeps storage low. |
| Private subnet (`defaultOutboundAccess: false`), no public IP | Default outbound access | Shows which services need the VM's network. Backup didn't; Site Recovery did. |
| Standard public IP for Site Recovery outbound; NSG kept at default rules (inbound denied) | NAT gateway | The lab's cost policy blocks NAT gateways, and a public IP is $0.005/h. Lab pattern only; production would use NAT gateway, a firewall, or service-tag NSG rules. |
| Backup protection stopped the same day | Keep protecting | The VM protected-instance fee is $10/month and billed pro rata. Soft-deleted data has no charge. |
| ASR default policy and vault resource group | Custom policy and resource group | The VM blade only offered the defaults. Recorded as a deviation; replication was disabled after the drill. |
| Built in the portal, then codified in [`infra/lab8/recovery-vault.bicep`](../../infra/lab8/recovery-vault.bicep) from exported state | Bicep first | What-if first showed two `Delete` lines on the policy. Azure stores `duration: 0` and `durationType: Invalid` for "no archive tier", and the template hadn't declared them. After declaring them: NoChange=2 ([lab8-07](../evidence/lab8-07-bicep-whatif.txt)). |

## Evidence

| File | What it proves |
|---|---|
| [lab8-00](../evidence/lab8-00-preflight.txt) | Providers, inventory, quotas, policy (NAT gateway blocked), retail prices |
| [lab8-01](../evidence/lab8-01-build.txt) | Private subnet, no outbound (`curl 000`), baseline SHA-256 hashes |
| [lab8-02](../evidence/lab8-02-backup.txt) | Vault settings, refused redundancy change, backup job timings, AlwaysON soft delete |
| [lab8-03](../evidence/lab8-03-restore.txt) | Incident, refused and successful restore, hash match, RTO, Run Command replay |
| [lab8-04](../evidence/lab8-04-asr.txt) | Replication failure diagnosis (ARM, ASR jobs, agent logs), fix, retry |
| [lab8-05](../evidence/lab8-05-test-failover.txt) | Health diagnosis, test failover, data check, process deviation |
| [lab8-06](../evidence/lab8-06-teardown.txt) | Teardown, corrections, blocked snapshot deletion |
| [lab8-07](../evidence/lab8-07-bicep-whatif.txt) | Bicep lint, what-if drift check, fix, clean re-run |

## Findings

- Replace existing doesn't manage VM power. The VM must be deallocated before the restore is accepted, and the job leaves it deallocated. Both steps belong in the runbook and in the RTO.
- Run Command replay (RCA-001) was reproduced on purpose. The restored disk re-ran the latest Run Command at first boot. Because the read-only command had been issued last, the replay was harmless.
- Replace existing keeps the original OS disk as an Unattached disk. It keeps billing until you delete it.
- Soft delete is AlwaysON on a new Recovery Services vault (secure by default). The vault can't be deleted until the soft-deleted item is purged, 14 days after protection stops.
- The instant restore snapshot outlived its 1-day retention. Deleting its resource group failed with `ResourceDeletionFailed`, with no further detail. Microsoft documents that recovery points of a soft-deleted item aren't cleaned up on expiry, so the soft-delete hold is the likely cause. That is inferred, not confirmed by the error. After the item purged, Azure Backup had removed the collection by
  itself before I tried again on 11-22-2026 ([lab8-08](../evidence/lab8-08-final-teardown.txt)). That fits the hold
  explanation (the snapshot went once the soft-deleted item was gone), but I never saw the delete succeed or fail, so it
  stays inferred. My prediction that I'd have to delete it by hand was wrong.
- Disable replication left the Site Recovery extensions on the VM; my prediction K3 was wrong. ASR also left a disk `ms-asr-<id>` in the source resource group; its purpose is unconfirmed, and it was deleted.
- The target VNet created by ASR didn't copy the private-subnet setting: default outbound access was on.
- Windows `az` is a `.cmd` file. An `&` in an `az rest` URL ends the command, so pass query parameters with `--uri-parameters` instead.

## Cost

| Item | Basis (Azure Retail Prices API, East US / West US) | Estimate |
|---|---|---|
| VM backup protected instance | $10/month, protection stopped after about a day | ~$0.35 |
| Vault storage (LRS) | $0.0224/GB-month, a few GB for a day | < $0.01 |
| VM runtime | B1s $0.0104/h, about 10 h (auto-shutdown at 19:00) | ~$0.10 |
| Test failover VM | B1s West US $0.0124/h, under 30 min | < $0.01 |
| Public IP | $0.005/h, about 26 h | ~$0.13 |
| Disks, replica disk, cache account | 30 GB Standard HDD, about a day each | ~$0.15 |
| Site Recovery | $25/month per VM, but the first 31 days per instance are free | $0 |
| Instant restore snapshot | Incremental, held until the purge date | Cents |
| Total | | Estimate under $1. Actual: $0.59 (Cost Management, 11-07 to 11-21-2026, the four Lab 8 resource groups) |

## Teardown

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

## Limitations

- The drill didn't prove the RPO. The marker test was skipped, and the recovery point was most likely about 19 hours old ([RCA-004](../rca/rca-004-test-failover-stale-and-not-isolated.md)).
- No real failover or failback, only a test failover. A planned or unplanned failover would also exercise re-protect and failback.
- The outbound path was a public IP on the VM. That's acceptable in a lab with inbound denied, not as a production pattern.
- Crash-consistent only. No app-consistent recovery points (warning `153006`); a single VM with no application.
- The vault is in Bicep, but the VM, network and replication aren't. They were built in the portal for practice.
