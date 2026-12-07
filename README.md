# Password Request Classifier — Azure Functions (Node.js) + Microsoft Foundry

An HTTP-triggered Azure Functions app (Node.js 22 / TypeScript, v4 programming model) that uses a Microsoft Foundry Prompt Agent backed by your `gpt-6.2-sol` deployment in project `logic-apps-agentic-test-proj` to classify whether an incoming email is a password reset/recovery request.

It returns plain text **`YES`** or **`NO`**, designed to be called directly from your Logic App (`email-logic-app-test`) after the Office 365 **When a new email arrives** trigger.

> **Note on Microsoft Agent Framework & Node.js:** Microsoft Agent Framework currently provides SDKs for **.NET (C#)** and **Python** only. For **Node.js**, this app uses the official Microsoft Foundry SDK (`@azure/ai-projects` v2 + `@azure/identity`), creating and invoking a managed Foundry Prompt Agent in `logic-apps-agentic-test-proj` via Managed Identity (no API keys).

## Architecture

The existing Logic App receives an Office 365 email, posts its subject and body to the Function App, and checks whether the response is `YES`. As observed on 7 December 2026, both condition branches are empty: the workflow classifies emails but does not reset passwords or initiate a support action.

```mermaid
graph TB
    Mail["Office 365 mailbox"] -->|"New email"| Trigger["Existing Logic App: email-logic-app-test<br/>When a new email arrives V3"]
    Trigger --> HTTP["HTTP action<br/>POST subject and body"]
    HTTP -->|"HTTPS + function key"| Function["Function App<br/>Node.js 22, Linux Basic B1"]
    Function -->|"Email text and agent request"| Foundry["Microsoft Foundry project<br/>password-request-classifier<br/>gpt-6.2-sol"]
    Foundry -->|"Classification"| Function
    Function -->|"YES or NO"| HTTP
    HTTP -->|"On success"| Condition{"Response equals YES?"}
    Condition -->|"YES"| True["True branch: no actions"]
    Condition -->|"NO"| False["False branch: no actions"]

    Identity["User-assigned managed identity"] -.->|"Foundry and storage RBAC"| Foundry
    Function -->|"Uses"| Identity
    Function -->|"Outbound VNet integration"| VNet["VNet + private DNS"]
    VNet -->|"Blob, queue and table private endpoints"| Storage["Function host storage<br/>Public access and shared keys disabled"]
    Identity -.->|"Storage data roles"| Storage
    Function -->|"Telemetry"| Insights["Application Insights"]
    Insights -->|"Workspace-based telemetry"| Logs["Log Analytics workspace"]
```

The Logic App uses the Function App's public HTTPS endpoint; private connectivity is used for the Function host's storage. The Function authenticates to Foundry with its managed identity.

See the [detailed architecture design](./logic-apps-agentic-test-architecture.md) for the resource inventory, security considerations and deployment snapshot, or open the [editable diagram](./logic-apps-agentic-test-architecture.excalidraw) in Excalidraw.

## Project Structure

- [src/agent.ts](./src/agent.ts) — Creates/reuses the Foundry Prompt Agent (`password-request-classifier`) on `gpt-6.2-sol` and normalizes output to `YES` or `NO`.
- [src/functions/classifyPasswordRequest.ts](./src/functions/classifyPasswordRequest.ts) — HTTP trigger (`POST`/`GET /api/classify-password-request`, `authLevel: function`) accepting plain text or JSON email payloads (`subject`, `body`, `from`, `text`).
- [infra/main.bicep](./infra/main.bicep) & [infra/main.bicepparam](./infra/main.bicepparam) — Provisions a Linux Basic (`B1`) Function App (Node.js 22) with outbound VNet integration + Private Endpoints to its keyless Storage Account (required because subscription policy enforces `publicNetworkAccess: Disabled` on Storage), User-Assigned Managed Identity, Application Insights link (`appi-agentic-test-logic-app-6501`), and Foundry RBAC. Inbound HTTP remains public (protected by function key) so the Logic App needs no private connectivity.
- [deploy.ps1](./deploy.ps1) — End-to-end PowerShell deployment script (Bicep deploy, Azure CLI RBAC permissions, TypeScript build + zip deploy, and smoke tests).

## Deploy & Configure Permissions

```powershell
# Full deployment (infra + Foundry RBAC via Azure CLI + function code + smoke test)
.\deploy.ps1

# Run only specific steps
.\deploy.ps1 -Steps permissions
.\deploy.ps1 -Steps code,smoke
```

### Foundry RBAC Permissions

Because `agentic-test-logic-app` has `disableLocalAuth: true`, authentication uses the Function App's User-Assigned Managed Identity with these roles at the Foundry account scope:

- **Foundry User** (`53ca6127-db72-4b80-b1b0-d745d6d5456d`)
- **Cognitive Services OpenAI User** (`5e0bd9bd-7b93-4f28-af87-19fc36ad61bd`)

## Using in Your Logic App (`email-logic-app-test`)

The existing workflow already contains these steps. To recreate or configure them:

1. After **When a new email arrives (V3)**, add an **HTTP** action (or **Azure Functions** action):
   - **Method**: `POST`
   - **URI**: `https://<your-function-app>.azurewebsites.net/api/classify-password-request`
   - **Headers**:
     - `Content-Type`: `application/json`
     - `x-functions-key`: `<default function key>`
   - **Body**:
     ```json
     {
       "from": "@{triggerOutputs()?['body/from']}",
       "subject": "@{triggerOutputs()?['body/subject']}",
       "body": "@{triggerOutputs()?['body/body']}"
     }
     ```
2. Add a **Condition** action:
   - `body('HTTP')` **is equal to** `YES`

## Local Development

1. Copy `local.settings.json.example` to `local.settings.json`.
2. Ensure your signed-in Azure CLI user has the **Foundry User** role on `agentic-test-logic-app`.
3. Build and run:
   ```powershell
   npm install
   npm start
   ```
