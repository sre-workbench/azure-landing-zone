// Always on and free: an email when somebody changes a traffic rule by hand.
// The pipeline writes a whole rule set at once ("networkSecurityGroups/write"). The portal and the command line write
// single rules. So these operations only happen outside the pipeline.
targetScope = 'resourceGroup'

@description('Address that gets the alert. Asked for when deploying, never stored in this repository.')
@secure()
param email string

@description('Resource group with the networks to watch.')
param networkGroup string = 'rg-lz-network'

param tags object = {
  env: 'lab'
  owner: 'platform'
  project: 'azure-landing-zone'
  managed_by: 'bicep'
  part: 'watch' // stays when the paid part is removed
}

resource group 'Microsoft.Insights/actionGroups@2023-01-01' = {
  name: 'ag-lz-watch'
  location: 'global'
  tags: tags
  properties: {
    enabled: true
    groupShortName: 'lz-watch'
    emailReceivers: [
      {
        name: 'owner'
        emailAddress: email
        useCommonAlertSchema: true
      }
    ]
  }
}

resource byHand 'Microsoft.Insights/activityLogAlerts@2020-10-01' = {
  name: 'network-rule-by-hand'
  location: 'global'
  tags: tags
  properties: {
    enabled: true
    description: 'Somebody changed a traffic rule outside the pipeline. Compare Azure with the code: run the workflow drift.'
    scopes: [
      '${subscription().id}/resourceGroups/${networkGroup}'
    ]
    condition: {
      allOf: [
        {
          field: 'category'
          equals: 'Administrative'
        }
        {
          field: 'status'
          equals: 'Succeeded'
        }
        {
          anyOf: [
            {
              field: 'operationName'
              equals: 'Microsoft.Network/networkSecurityGroups/securityRules/write'
            }
            {
              field: 'operationName'
              equals: 'Microsoft.Network/networkSecurityGroups/securityRules/delete'
            }
            {
              field: 'operationName'
              equals: 'Microsoft.Network/networkSecurityGroups/delete'
            }
          ]
        }
      ]
    }
    actions: {
      actionGroups: [
        {
          actionGroupId: group.id
        }
      ]
    }
  }
}
