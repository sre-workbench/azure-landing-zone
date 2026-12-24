// Alerts for the incident register, by email. Written in Bicep on purpose: the rest of this repository uses OpenTofu.
targetScope = 'resourceGroup'

@description('Address that gets the alerts. Asked for when deploying, never stored in this repository.')
@secure()
param email string

@description('Region of the log rules.')
param location string = resourceGroup().location

@description('The app to watch.')
param appName string = 'ca-register'

@description('Resource group of the app.')
param appGroup string = 'rg-lz-app'

@description('The database server to watch.')
param databaseName string

@description('Resource group of the database server.')
param databaseGroup string = 'rg-lz-data'

param tags object = {
  env: 'lab'
  owner: 'platform'
  project: 'azure-landing-zone'
  managed_by: 'bicep'
}

resource workspace 'Microsoft.OperationalInsights/workspaces@2023-09-01' existing = {
  name: 'log-lz'
}

resource app 'Microsoft.App/containerApps@2024-03-01' existing = {
  name: appName
  scope: resourceGroup(appGroup)
}

resource database 'Microsoft.DBforPostgreSQL/flexibleServers@2024-08-01' existing = {
  name: databaseName
  scope: resourceGroup(databaseGroup)
}

resource onCall 'Microsoft.Insights/actionGroups@2023-01-01' = {
  name: 'ag-lz-oncall'
  location: 'global'
  tags: tags
  properties: {
    enabled: true
    groupShortName: 'lz-oncall'
    emailReceivers: [
      {
        name: 'on-call'
        emailAddress: email
        useCommonAlertSchema: true
      }
    ]
  }
}

var checks = 'ContainerAppConsoleLogs | where ContainerAppName == "${appName}" and Log has "database_check"'

// Alerts on what a user notices, not on every possible cause.
var logRules = [
  {
    name: 'register-database-unreachable'
    text: 'Users cannot work: the app runs, but does not reach its database.'
    query: '${checks} | where tobool(parse_json(Log).ok) == false'
    operator: 'GreaterThanOrEqual'
    threshold: 3
    every: 'PT1M'
    over: 'PT5M'
  }
  {
    name: 'register-silent'
    text: 'The app sends no checks any more: it is stopped, or its logs do not arrive.'
    query: checks
    operator: 'LessThan'
    threshold: 1
    every: 'PT5M'
    over: 'PT15M' // longer than the usual delay of logs, against false alarms
  }
]

resource logAlerts 'Microsoft.Insights/scheduledQueryRules@2023-12-01' = [
  for rule in logRules: {
    name: rule.name
    location: location
    tags: tags
    kind: 'LogAlert'
    properties: {
      displayName: rule.name
      description: rule.text
      severity: 1
      enabled: true
      autoMitigate: true
      scopes: [workspace.id]
      evaluationFrequency: rule.every
      windowSize: rule.over
      criteria: {
        allOf: [
          {
            query: rule.query
            timeAggregation: 'Count'
            operator: rule.operator
            threshold: rule.threshold
            failingPeriods: {
              numberOfEvaluationPeriods: 1
              minFailingPeriodsToAlert: 1
            }
          }
        ]
      }
      actions: {
        actionGroups: [onCall.id]
      }
    }
  }
]

var metricRules = [
  {
    name: 'register-database-server-down'
    text: 'The database server itself says that it is down.'
    scope: database.id
    space: 'Microsoft.DBforPostgreSQL/flexibleServers'
    metric: 'is_db_alive'
    operator: 'LessThan'
    threshold: 1
    severity: 1
  }
  {
    name: 'register-restarts'
    text: 'The app keeps restarting.'
    scope: app.id
    space: 'Microsoft.App/containerapps'
    metric: 'RestartCount'
    operator: 'GreaterThan'
    threshold: 2
    severity: 2
  }
]

resource metricAlerts 'Microsoft.Insights/metricAlerts@2018-03-01' = [
  for rule in metricRules: {
    name: rule.name
    location: 'global'
    tags: tags
    properties: {
      description: rule.text
      severity: rule.severity
      enabled: true
      autoMitigate: true
      scopes: [rule.scope]
      evaluationFrequency: 'PT1M'
      windowSize: 'PT5M'
      criteria: {
        'odata.type': 'Microsoft.Azure.Monitor.SingleResourceMultipleMetricCriteria'
        allOf: [
          {
            name: 'limit'
            criterionType: 'StaticThresholdCriterion'
            metricNamespace: rule.space
            metricName: rule.metric
            timeAggregation: 'Maximum'
            operator: rule.operator
            threshold: rule.threshold
          }
        ]
      }
      actions: [
        {
          actionGroupId: onCall.id
        }
      ]
    }
  }
]
