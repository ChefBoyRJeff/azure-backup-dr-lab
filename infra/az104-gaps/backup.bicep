// AZ-104 gap session (12-11-2026): Recovery Services vault for backup alerts and backup reports.
// Based on azure-backup-dr-lab infra/lab8/recovery-vault.bicep (deployed and what-if checked in Lab 8).
// Resource group: rg-az104-gaps. Protection of vm-ops is enabled with the CLI, as in Lab 8.
targetScope = 'resourceGroup'

param location string = resourceGroup().location

param vaultName string = 'rsv-gaps'

param workspaceId string

param tags object = {
  project: 'az104-gaps'
  environment: 'lab'
  owner: 'jeff'
  costCenter: 'CC-1001'
}

resource vault 'Microsoft.RecoveryServices/vaults@2024-04-01' = {
  name: vaultName
  location: location
  tags: tags
  sku: {
    name: 'RS0'
    tier: 'Standard'
  }
  properties: {
    publicNetworkAccess: 'Enabled'
    redundancySettings: {
      standardTierStorageRedundancy: 'LocallyRedundant'
      crossRegionRestore: 'Disabled'
    }
    securitySettings: {
      softDeleteSettings: {
        // Same as Lab 8. Soft-deleted VM backup data is free for 14 days, and the vault can't be deleted until
        // it is purged. Soft delete also has to be on for the "Delete Backup Data" security alert to fire.
        softDeleteState: 'AlwaysON'
        softDeleteRetentionPeriodInDays: 14
        enhancedSecurityState: 'AlwaysON'
      }
      immutabilitySettings: {
        state: 'Disabled'
      }
    }
  }
}

// Enhanced policy (V2): works for both Trusted Launch and standard VMs.
resource vmPolicy 'Microsoft.RecoveryServices/vaults/backupPolicies@2024-04-01' = {
  parent: vault
  name: 'pol-vm-gaps'
  properties: {
    backupManagementType: 'AzureIaasVM'
    policyType: 'V2'
    instantRpRetentionRangeInDays: 1
    timeZone: 'Eastern Standard Time'
    schedulePolicy: {
      schedulePolicyType: 'SimpleSchedulePolicyV2'
      scheduleRunFrequency: 'Daily'
      dailySchedule: {
        scheduleRunTimes: [
          '2026-12-11T22:00:00Z'
        ]
      }
    }
    retentionPolicy: {
      retentionPolicyType: 'LongTermRetentionPolicy'
      dailySchedule: {
        retentionTimes: [
          '2026-12-11T22:00:00Z'
        ]
        retentionDuration: {
          count: 7
          durationType: 'Days'
        }
      }
    }
    tieringPolicy: {
      ArchivedRP: {
        tieringMode: 'DoNotTier'
        duration: 0
        durationType: 'Invalid'
      }
    }
  }
}

// Backup reports read these six resource-specific tables (Microsoft Learn: backup-azure-diagnostic-events).
// Addon Azure Backup Alerts is left out on purpose: it is the classic alerts solution.
resource diag 'Microsoft.Insights/diagnosticSettings@2021-05-01-preview' = {
  name: 'diag-rsv-gaps-to-law'
  scope: vault
  properties: {
    workspaceId: workspaceId
    logAnalyticsDestinationType: 'Dedicated'
    logs: [for category in [
      'CoreAzureBackup'
      'AddonAzureBackupJobs'
      'AddonAzureBackupPolicy'
      'AddonAzureBackupStorage'
      'AddonAzureBackupProtectedInstance'
      'AzureBackupOperations'
    ]: {
      category: category
      enabled: true
    }]
  }
}

output vaultId string = vault.id
