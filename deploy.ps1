<#
.SYNOPSIS
    Deploys the Azure Functions (Node.js/TypeScript) password-request classifier agent,
    provisions infrastructure via Bicep, and configures Microsoft Foundry RBAC permissions via Azure CLI.

.EXAMPLE
    .\deploy.ps1

.EXAMPLE
    .\deploy.ps1 -Steps permissions,code,smoke
#>
[CmdletBinding()]
param(
    [string]$ResourceGroupName = 'logic-apps-agentic-test',
    [string]$Location = 'eastus',
    [string]$BaseName = 'email-pwd-agent',
    [string]$FoundryAccountName = 'agentic-test-logic-app',
    [string]$FoundryProjectName = 'logic-apps-agentic-test-proj',
    [string]$ModelDeploymentName = 'gpt-6.2-sol',
    [string]$AgentName = 'password-request-classifier',
    [string]$AppInsightsName = 'appi-agentic-test-logic-app-6501',
    [string[]]$Steps = @('all')
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$rootDir = $PSScriptRoot
$runAll = $Steps -contains 'all'

function Should-RunStep([string]$Name) {
    return $runAll -or ($Steps -contains $Name)
}

function Invoke-Az {
    param([string[]]$Arguments)
    $output = & az @Arguments 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw "az $($Arguments -join ' ') failed with exit code $LASTEXITCODE`:`n$output"
    }
    return $output
}

function Ensure-RoleAssignment {
    param(
        [string]$PrincipalId,
        [string]$RoleId,
        [string]$RoleName,
        [string]$Scope,
        [string]$PrincipalType = 'ServicePrincipal'
    )

    Write-Host "Ensuring role '$RoleName' ($RoleId) on $Scope ..." -ForegroundColor Cyan
    $existing = & az role assignment list `
        --assignee $PrincipalId `
        --role $RoleId `
        --scope $Scope `
        --query "length([])" -o tsv 2>$null

    if ($LASTEXITCODE -eq 0 -and [int]$existing -gt 0) {
        Write-Host "  Already assigned." -ForegroundColor DarkGray
        return
    }

    Invoke-Az -Arguments @(
        'role', 'assignment', 'create',
        '--assignee-object-id', $PrincipalId,
        '--assignee-principal-type', $PrincipalType,
        '--role', $RoleId,
        '--scope', $Scope,
        '--output', 'none'
    ) | Out-Null
    Write-Host "  Assigned '$RoleName'." -ForegroundColor Green
}

Write-Host "=== Verifying Azure CLI login ===" -ForegroundColor Yellow
$accountJson = Invoke-Az -Arguments @('account', 'show', '-o', 'json')
$account = $accountJson | ConvertFrom-Json
Write-Host "Subscription: $($account.name) ($($account.id))" -ForegroundColor Green
Write-Host "Account:      $($account.user.name)" -ForegroundColor Green

$rgExists = & az group exists --name $ResourceGroupName -o tsv
if ($rgExists -ne 'true') {
    throw "Resource group '$ResourceGroupName' does not exist in subscription '$($account.name)'."
}

$deploymentName = "deploy-$BaseName"
$functionAppName = $null
$functionEndpoint = $null
$managedIdentityPrincipalId = $null
$foundryAccountId = $null

if (Should-RunStep 'infra') {
    Write-Host "`n=== Step 1: Deploying Bicep infrastructure ===" -ForegroundColor Yellow
    $deployOutputJson = Invoke-Az -Arguments @(
        'deployment', 'group', 'create',
        '--resource-group', $ResourceGroupName,
        '--name', $deploymentName,
        '--template-file', (Join-Path $rootDir 'infra\main.bicep'),
        '--parameters',
        "location=$Location",
        "baseName=$BaseName",
        "foundryAccountName=$FoundryAccountName",
        "foundryProjectName=$FoundryProjectName",
        "modelDeploymentName=$ModelDeploymentName",
        "agentName=$AgentName",
        "appInsightsName=$AppInsightsName",
        '--query', 'properties.outputs',
        '-o', 'json'
    )
    $outputs = $deployOutputJson | ConvertFrom-Json
    $functionAppName = $outputs.functionAppName.value
    $functionEndpoint = $outputs.functionEndpoint.value
    $managedIdentityPrincipalId = $outputs.managedIdentityPrincipalId.value
    $foundryAccountId = $outputs.foundryAccountId.value

    Write-Host "Function App:      $functionAppName" -ForegroundColor Green
    Write-Host "Endpoint:          $functionEndpoint" -ForegroundColor Green
    Write-Host "Identity ObjectId: $managedIdentityPrincipalId" -ForegroundColor Green
} else {
    Write-Host "`n=== Loading existing deployment outputs ===" -ForegroundColor Yellow
    $outputsJson = Invoke-Az -Arguments @(
        'deployment', 'group', 'show',
        '--resource-group', $ResourceGroupName,
        '--name', $deploymentName,
        '--query', 'properties.outputs',
        '-o', 'json'
    )
    $outputs = $outputsJson | ConvertFrom-Json
    $functionAppName = $outputs.functionAppName.value
    $functionEndpoint = $outputs.functionEndpoint.value
    $managedIdentityPrincipalId = $outputs.managedIdentityPrincipalId.value
    $foundryAccountId = $outputs.foundryAccountId.value
}

if (Should-RunStep 'permissions') {
    Write-Host "`n=== Step 2: Configuring Microsoft Foundry RBAC permissions via Azure CLI ===" -ForegroundColor Yellow

    # Foundry User (53ca6127-db72-4b80-b1b0-d745d6d5456d): grants Microsoft.CognitiveServices/* data actions for Foundry Agents & models
    Ensure-RoleAssignment `
        -PrincipalId $managedIdentityPrincipalId `
        -RoleId '53ca6127-db72-4b80-b1b0-d745d6d5456d' `
        -RoleName 'Foundry User' `
        -Scope $foundryAccountId

    # Cognitive Services OpenAI User (5e0bd9bd-7b93-4f28-af87-19fc36ad61bd): grants OpenAI/Responses inference access
    Ensure-RoleAssignment `
        -PrincipalId $managedIdentityPrincipalId `
        -RoleId '5e0bd9bd-7b93-4f28-af87-19fc36ad61bd' `
        -RoleName 'Cognitive Services OpenAI User' `
        -Scope $foundryAccountId
}

if (Should-RunStep 'code') {
    Write-Host "`n=== Step 3: Building and deploying Node.js Function App ===" -ForegroundColor Yellow
    Push-Location $rootDir
    try {
        if (-not (Test-Path (Join-Path $rootDir 'node_modules'))) {
            Write-Host "Installing npm packages..." -ForegroundColor Cyan
            & npm install
            if ($LASTEXITCODE -ne 0) { throw "npm install failed." }
        }

        Write-Host "Compiling TypeScript..." -ForegroundColor Cyan
        & npm run build
        if ($LASTEXITCODE -ne 0) { throw "npm run build failed." }

        $stagingDir = Join-Path $env:TEMP "nn-email-logic-app-stage-$([guid]::NewGuid().ToString('N').Substring(0,8))"
        $zipPath = Join-Path $rootDir 'deploy.zip'
        if (Test-Path $zipPath) { Remove-Item $zipPath -Force }

        New-Item -ItemType Directory -Path $stagingDir -Force | Out-Null
        try {
            Copy-Item (Join-Path $rootDir 'host.json') $stagingDir
            Copy-Item (Join-Path $rootDir 'package.json') $stagingDir
            if (Test-Path (Join-Path $rootDir 'package-lock.json')) {
                Copy-Item (Join-Path $rootDir 'package-lock.json') $stagingDir
            }
            Copy-Item (Join-Path $rootDir 'dist') (Join-Path $stagingDir 'dist') -Recurse

            Write-Host "Installing production dependencies in staging folder..." -ForegroundColor Cyan
            Push-Location $stagingDir
            try {
                & npm ci --omit=dev
                if ($LASTEXITCODE -ne 0) {
                    & npm install --omit=dev
                    if ($LASTEXITCODE -ne 0) { throw "Production npm install failed." }
                }
            } finally {
                Pop-Location
            }

            Write-Host "Creating deployment zip..." -ForegroundColor Cyan
            Add-Type -AssemblyName System.IO.Compression.FileSystem
            [System.IO.Compression.ZipFile]::CreateFromDirectory($stagingDir, $zipPath)
        } finally {
            Remove-Item $stagingDir -Recurse -Force -ErrorAction SilentlyContinue
        }

        Write-Host "Publishing package to Function App '$functionAppName'..." -ForegroundColor Cyan
        Invoke-Az -Arguments @(
            'functionapp', 'deployment', 'source', 'config-zip',
            '--resource-group', $ResourceGroupName,
            '--name', $functionAppName,
            '--src', $zipPath,
            '--build-remote', 'false',
            '--output', 'none'
        ) | Out-Null

        Remove-Item $zipPath -Force -ErrorAction SilentlyContinue
        Write-Host "Code deployment succeeded! Waiting 45s for host restart..." -ForegroundColor Green
        Start-Sleep -Seconds 45
    } finally {
        Pop-Location
    }
}

Write-Host "`n=== Retrieving Function App access details ===" -ForegroundColor Yellow
$defaultKey = $null
for ($attempt = 1; $attempt -le 6; $attempt++) {
    $keyResult = & az functionapp keys list `
        --resource-group $ResourceGroupName `
        --name $functionAppName `
        --query "functionKeys.default" -o tsv 2>$null
    if ($LASTEXITCODE -eq 0 -and -not [string]::IsNullOrWhiteSpace($keyResult)) {
        $defaultKey = $keyResult.Trim()
        break
    }
    Start-Sleep -Seconds 5
}

Write-Host "Function URL: $functionEndpoint" -ForegroundColor Cyan
if ($defaultKey) {
    Write-Host "Use header 'x-functions-key' (or query ?code=<key>) in your Logic App HTTP action." -ForegroundColor Cyan
}

if (Should-RunStep 'smoke') {
    if (-not $defaultKey) {
        Write-Warning "Skipping smoke test because default function key could not be retrieved yet."
    } else {
        Write-Host "`n=== Step 4: Running smoke tests ===" -ForegroundColor Yellow
        $headers = @{
            'Content-Type'    = 'application/json'
            'x-functions-key' = $defaultKey
        }

        $testCases = @(
            @{
                Name     = 'Password reset email (expect YES)'
                Payload  = @{ subject = 'Locked out of my account'; body = 'Hi IT, I forgot my password and cannot log in. Can you please reset my password?' }
                Expected = 'YES'
            },
            @{
                Name     = 'Non-password email (expect NO)'
                Payload  = @{ subject = 'Team lunch Friday'; body = 'Hey everyone, are we still on for pizza at noon on Friday?' }
                Expected = 'NO'
            }
        )

        foreach ($tc in $testCases) {
            $jsonBody = $tc.Payload | ConvertTo-Json -Compress
            $resp = $null
            for ($attempt = 1; $attempt -le 6; $attempt++) {
                try {
                    $resp = Invoke-RestMethod -Method Post -Uri $functionEndpoint -Headers $headers -Body $jsonBody
                    break
                } catch {
                    if ($attempt -lt 6 -and $_.Exception.Message -match '404') {
                        Start-Sleep -Seconds 5
                        continue
                    }
                    throw
                }
            }
            $trimmed = "$resp".Trim()
            $color = if ($trimmed -eq $tc.Expected) { 'Green' } else { 'Red' }
            Write-Host "  $($tc.Name) => $trimmed" -ForegroundColor $color
        }
    }
}

Write-Host "`nDone." -ForegroundColor Green
