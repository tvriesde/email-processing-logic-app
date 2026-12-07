# Email password-request classifier: architecture

**Resource group:** `logic-apps-agentic-test`  
**Subscription:** `MCAPS-Hybrid-REQ-49229-2022-tvriesde`  
**Snapshot:** 7 December 2026  
**Regions:** Logic App and Office 365 connection in North Central US; Function App, Foundry, networking and monitoring in East US.

## Overview

The existing Logic App receives email through an Office 365 Outlook trigger and sends its subject and body to an HTTP-triggered Azure Function. The Function uses a Microsoft Foundry prompt agent to classify the email and returns `YES` or `NO`. The workflow checks for `YES`; both branches currently contain no actions. This solution does not reset passwords or authenticate the email sender.

The Function App has public HTTPS ingress protected by a function key. Its outbound VNet integration provides private connectivity to the Function host's storage account. Foundry is accessed with a user-assigned managed identity.

## Architecture

```mermaid
graph TB
    Sender["Email sender"]
    Mailbox["Office 365 mailbox"]
    Sender -->|"Email"| Mailbox

    subgraph Logic["Existing workflow - North Central US"]
        Conn["Office 365 API connection<br/>office365"]
        Trigger["Logic App: email-logic-app-test<br/>When a new email arrives V3"]
        HTTP["HTTP action<br/>POST subject and body"]
        Condition{"HTTP body equals YES?"}
        Yes["True branch<br/>0 actions"]
        No["False branch<br/>0 actions"]
        Conn -->|"Connects trigger to mailbox"| Trigger
        Trigger -->|"Email data"| HTTP
        HTTP -->|"Response after successful HTTP action"| Condition
        Condition -->|"YES"| Yes
        Condition -->|"Not YES"| No
    end
    Mailbox -->|"New email notification"| Conn

    subgraph Compute["Compute and AI - East US"]
        Func["Function App: func-email-pwd-agent-wfj3fe<br/>Node.js 22, Functions v4<br/>Public HTTPS, function-key authentication"]
        Plan["App Service plan: asp-email-pwd-agent-wfj3fe<br/>Linux Basic B1"]
        Identity["User-assigned managed identity<br/>id-email-pwd-agent-wfj3fe"]
        Foundry["Foundry account: agentic-test-logic-app<br/>Project: logic-apps-agentic-test-proj<br/>Agent: password-request-classifier<br/>Model deployment: gpt-6.2-sol"]
        Plan -->|"Hosts"| Func
        Func -->|"Uses identity"| Identity
        Identity -.->|"Foundry User + Cognitive Services OpenAI User"| Foundry
        Func -->|"Agent request and email text"| Foundry
        Foundry -->|"Model classification"| Func
    end
    HTTP ==>|"HTTPS POST with function key"| Func
    Func ==>|"200: YES or NO; 400/500 on error"| HTTP

    subgraph Network["VNet: vnet-email-pwd-agent-wfj3fe - 10.0.0.0/16"]
        FuncSubnet["snet-func: 10.0.1.0/24<br/>App Service delegation + NSG"]
        PESubnet["snet-pe: 10.0.2.0/24<br/>Private endpoints + NSG"]
        PE["Blob, queue and table<br/>private endpoints"]
        DNS["Private DNS zones and VNet links<br/>blob, queue and table"]
        FuncSubnet -->|"Private storage traffic"| PE
        PESubnet -->|"Hosts"| PE
        DNS -.->|"Resolves storage private endpoints"| PE
    end
    Func -->|"Outbound VNet integration<br/>route all enabled"| FuncSubnet
    Storage["Storage: stemailpwdagwfj3fektbd<br/>Standard LRS, public access disabled<br/>shared key access disabled"]
    PE -->|"Private Link"| Storage
    Identity -.->|"Blob Data Owner<br/>Queue and Table Data Contributor"| Storage

    subgraph Monitoring["Monitoring"]
        Insights["Application Insights<br/>appi-agentic-test-logic-app-6501"]
        Workspace["Log Analytics workspace<br/>log-agentic-test-logic-app-vtgklipdjx7xg"]
        Alert["Failure Anomalies<br/>smart detector alert"]
        Insights -->|"Workspace-based telemetry"| Workspace
        Alert -.->|"Monitors"| Insights
    end
    Func -->|"Host and invocation telemetry"| Insights
```

The VNet integration is **outbound**. The existing Logic App reaches the Function's public HTTPS endpoint; it does not need a private endpoint or VNet integration for that call. The Foundry account currently has public network access enabled; its access is authenticated with managed identity.

## Workflow and function behavior

1. The pre-created `email-logic-app-test` workflow uses the connected Office 365 trigger **When a new email arrives (V3)**.
2. Its HTTP action posts the subject and body to `/api/classify-password-request`, using an `x-functions-key` header. The key is not included in this document.
3. The function strips basic HTML from the email body and sends the input to the Foundry prompt agent. It uses `DefaultAzureCredential` with the configured user-assigned identity.
4. The prompt asks for `YES` for a user requesting a password reset, recovery, unlock, change or new password; otherwise it asks for `NO`. The function normalizes the model output and returns plain text.
5. After a successful HTTP action, the Logic App checks whether `body('HTTP')` equals `YES`. Both branches are empty, so classification does not yet initiate a support action. An HTTP failure does not run this condition under its current run-after configuration.
6. Missing input returns HTTP 400; failures in the function return HTTP 500. The first request per running process creates an agent version; each classification creates a conversation, which the code attempts to delete. A direct model completion is used only if the agent response contains no text.

The workflow definition and recent run statuses were checked on 7 December 2026: the three most recent runs returned **Succeeded**. A successful run by itself does not establish that the classification was correct; inspect the HTTP output and condition result in run history.

## Resource inventory

The following inventory reflects the resource group at the snapshot time. Child network interfaces and DNS links are included because they are part of the private endpoint deployment.

| Resource | Type / key details | Location |
|---|---|---|
| `email-logic-app-test` | Existing Logic App workflow; Office 365 trigger, HTTP action, condition | North Central US |
| `office365` | Office 365 API connection | North Central US |
| `func-email-pwd-agent-wfj3fe` | Function App; Linux, Node.js 22, Functions v4 | East US |
| `asp-email-pwd-agent-wfj3fe` | App Service plan, Basic B1 | East US |
| `id-email-pwd-agent-wfj3fe` | User-assigned managed identity | East US |
| `agentic-test-logic-app` | Microsoft Foundry / Azure AI Services account; local auth disabled | East US |
| `agentic-test-logic-app/logic-apps-agentic-test-proj` | Foundry project; model deployment `gpt-6.2-sol` | East US |
| `stemailpwdagwfj3fektbd` | StorageV2, Standard LRS; public access and shared-key access disabled | East US |
| `vnet-email-pwd-agent-wfj3fe` | VNet `10.0.0.0/16`; function and private endpoint subnets | East US |
| `pe-stemailpwdagwfj3fektbd-blob`, `-queue`, `-table` | Storage private endpoints, one per named service | East US |
| `pe-stemailpwdagwfj3fektbd-{blob,queue,table}.nic.*` | Three private endpoint network interfaces | East US |
| `privatelink.{blob,queue,table}.core.windows.net` | Three private DNS zones | Global |
| `privatelink.{blob,queue,table}.core.windows.net/link-vnet-email-pwd-agent-wfj3fe` | Three private DNS zone links to the VNet | Global |
| `vnet-email-pwd-agent-wfj3fe-snet-func-nsg-eastus` | NSG associated with the function integration subnet | East US |
| `vnet-email-pwd-agent-wfj3fe-snet-pe-nsg-eastus` | NSG associated with the private endpoint subnet | East US |
| `appi-agentic-test-logic-app-6501` | Application Insights component | East US |
| `log-agentic-test-logic-app-vtgklipdjx7xg` | Log Analytics workspace linked to Application Insights | East US |
| `Failure Anomalies - appi-agentic-test-logic-app-6501` | Application Insights smart detector alert | Global |
| `stemailpwdagwfj3fektbd-1f96c084-f569-4787-9303-15a51bfa07c7` | Event Grid system topic associated with the storage account; no role in the classifier flow was verified | East US |

## Operational and security notes

- **Secrets:** The Logic App uses a function key. A key was exposed in a shared screenshot; rotate it and update all affected callers if that has not already been done. Use secure inputs on the HTTP action and restrict workflow run-history access.
- **Privacy:** Email content is sent to Foundry. The function logs model output and a response summary; review telemetry access, retention and sensitive-data handling.
- **Classification limits:** The model may make mistakes. The current normalization returns `YES` if a response contains the word `YES`; other nonempty outputs become `NO`. Avoid using the output alone to authorize password changes.
- **Configuration drift:** `Always On` was observed disabled, although the Bicep template specifies `true`; assess cold starts and correct the drift through an approved change.
- **Policy:** Azure Policy reported noncompliance for storage networking, network security and Foundry networking. Public storage access is disabled and subnet NSGs are attached despite some of those reported findings. Investigate evaluation details and freshness before changing networking; do not assume policy is blocking the working path.
- **Health visibility:** Resource Health could not be queried with the available permissions. Running state, recent workflow runs, Function App smoke tests and Application Insights telemetry were checked separately.

## Implementation references

- [Function HTTP trigger](./src/functions/classifyPasswordRequest.ts)
- [Foundry agent and classification logic](./src/agent.ts)
- [Bicep infrastructure](./infra/main.bicep)
- [Deployment parameters](./infra/main.bicepparam)
- [Deployment and usage guide](./README.md)
