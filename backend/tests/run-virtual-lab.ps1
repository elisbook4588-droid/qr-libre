[CmdletBinding()]
param([switch]$Reset)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
Set-Location -LiteralPath $root

$fixturePath = Join-Path $root 'backend/tests/fixtures/notification-scenarios.json'
$fixture = Get-Content -LiteralPath $fixturePath -Raw | ConvertFrom-Json
if ($fixture.environment -ne 'virtual-lab-only') { throw 'REFUSING_NON_VIRTUAL_FIXTURE' }
if ($fixture.currency -ne 'COP' -or $fixture.scenarios.Count -lt 8) { throw 'VIRTUAL_FIXTURE_INCOMPLETE' }

Write-Host "Loaded $($fixture.scenarios.Count) isolated notification scenarios. No production data is used."
foreach ($scenario in $fixture.scenarios) {
    Write-Host ("FIXTURE {0}: {1} / {2} / {3}" -f $scenario.id,$scenario.provider,$scenario.direction,$scenario.amount_minor)
}

$container = @(& docker ps --filter 'name=^/supabase_db_envax-pay-local$' --format '{{.Names}}')
if ($LASTEXITCODE -ne 0 -or $container -notcontains 'supabase_db_envax-pay-local') {
    Write-Warning 'LAB_DATABASE_NOT_RUNNING: start the disposable Supabase stack, then rerun this script.'
    exit 2
}

$args = @{}
if ($Reset) { $args.Reset = $true }
& (Join-Path $PSScriptRoot 'run-local.ps1') @args
if ($LASTEXITCODE -ne 0) { throw 'VIRTUAL_LAB_SQL_SUITE_FAILED' }
Write-Host 'VIRTUAL_LAB_PASS: local SQL suite completed against the disposable database.'

