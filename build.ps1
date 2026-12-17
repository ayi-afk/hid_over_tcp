# Builds the server (with the bundled Interception driver) and the console client into .\bin
# 'Continue': v writes progress to stderr; the exit code decides about failure
$ErrorActionPreference = 'Continue'
Set-Location $PSScriptRoot
New-Item -ItemType Directory -Force bin | Out-Null

function Invoke-Step($desc, [scriptblock]$cmd) {
    Write-Host "== $desc" -ForegroundColor Cyan
    & $cmd
    if ($LASTEXITCODE -ne 0) { throw "$desc - failed (exit code $LASTEXITCODE)" }
}

Invoke-Step 'Protocol tests' { v test vinput }
Invoke-Step 'Server bin\vinput_server.exe' { v -cc tcc -o bin\vinput_server.exe . }
Invoke-Step 'Client bin\vinput_client.exe' { v -cc tcc -o bin\vinput_client.exe tools\client }
Write-Host 'Done.' -ForegroundColor Green
