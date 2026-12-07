using './main.bicep'

param location = 'eastus'
param baseName = 'email-pwd-agent'
param foundryAccountName = 'agentic-test-logic-app'
param foundryProjectName = 'logic-apps-agentic-test-proj'
param modelDeploymentName = 'gpt-6.2-sol'
param agentName = 'password-request-classifier'
param appInsightsName = 'appi-agentic-test-logic-app-6501'
param assignFoundryRbac = true
