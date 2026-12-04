# Start Claude Code with the glasses channel turned on.
# Run from anywhere:  powershell -ExecutionPolicy Bypass -File .\start-claude.ps1
# Claude Code asks you to confirm "I am using this for local development" each time:
# custom channels are a research preview and are not on Anthropic's allowlist.
$ErrorActionPreference = 'Stop'
$repo = $PSScriptRoot

if (-not (Test-Path (Join-Path $repo 'server\node_modules'))) {
    Write-Host 'Installing the server dependencies (first run)...'
    Push-Location (Join-Path $repo 'server')
    try { npm install --no-fund --no-audit } finally { Pop-Location }
}

Set-Location $repo
claude --dangerously-load-development-channels server:glasses @args
