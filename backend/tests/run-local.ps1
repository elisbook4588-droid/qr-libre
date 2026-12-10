[CmdletBinding()]
param(
    [switch]$Reset
)

$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
Set-Location -LiteralPath $repoRoot

$container = 'supabase_db_envax-pay-local'
$runningContainers = @(& docker ps --filter "name=^/$container$" --format '{{.Names}}')
if ($LASTEXITCODE -ne 0) {
    throw 'Docker is unavailable. Start Docker Desktop and the local Supabase test stack first.'
}
if ($runningContainers -notcontains $container) {
    throw "Refusing to run: expected only the local test database container '$container'."
}

if ($Reset) {
    & supabase db reset --workdir backend --local --yes
    if ($LASTEXITCODE -ne 0) {
        throw 'Supabase local reset failed.'
    }
}

$fixture = @'
insert into auth.users (id, aud, role, email, email_confirmed_at)
values
 ('10000000-0000-4000-8000-000000000001','authenticated','authenticated','envax-owner-test@example.invalid',now()),
 ('10000000-0000-4000-8000-000000000002','authenticated','authenticated','envax-cashier-test@example.invalid',now()),
 ('10000000-0000-4000-8000-000000000003','authenticated','authenticated','envax-outsider-test@example.invalid',null)
on conflict (id) do update set email=excluded.email,email_confirmed_at=excluded.email_confirmed_at;
'@

$fixture | & docker exec -i $container psql -U postgres -d postgres -v ON_ERROR_STOP=1
if ($LASTEXITCODE -ne 0) {
    throw 'Could not create synthetic local-only Auth fixtures.'
}

$tests = @(
    @{ Path = 'backend/tests/finance_smoke.sql'; Users = @('owner_id', 'cashier_id', 'outsider_id') },
    @{ Path = 'backend/tests/apply_later_smoke.sql'; Users = @('owner_id', 'cashier_id', 'outsider_id') },
    @{ Path = 'backend/tests/internal_transfer_smoke.sql'; Users = @('owner_id', 'cashier_id') },
    @{ Path = 'backend/tests/payment_reversal_smoke.sql'; Users = @('owner_id', 'cashier_id', 'outsider_id') },
    @{ Path = 'backend/tests/workspace_access_smoke.sql'; Users = @('owner_id', 'cashier_id', 'outsider_id') },
    @{ Path = 'backend/tests/workspace_access_directory_smoke.sql'; Users = @('owner_id', 'cashier_id', 'outsider_id') },
    @{ Path = 'backend/tests/operation_registry_smoke.sql'; Users = @('owner_id', 'cashier_id', 'outsider_id') },
    @{ Path = 'backend/tests/counterparties_smoke.sql'; Users = @('owner_id', 'cashier_id', 'outsider_id') },
    @{ Path = 'backend/tests/categories_smoke.sql'; Users = @('owner_id', 'cashier_id', 'outsider_id') },
    @{ Path = 'backend/tests/budgets_smoke.sql'; Users = @('owner_id', 'cashier_id', 'outsider_id') },
    @{ Path = 'backend/tests/audit_readonly_smoke.sql'; Users = @('owner_id', 'cashier_id', 'outsider_id') },
    @{ Path = 'backend/tests/account_balances_smoke.sql'; Users = @('owner_id', 'cashier_id', 'outsider_id') },
    @{ Path = 'backend/tests/installment_schedules_smoke.sql'; Users = @('owner_id', 'cashier_id', 'outsider_id') },
    @{ Path = 'backend/tests/monetary_precision_smoke.sql'; Users = @('owner_id') },
    @{ Path = 'backend/tests/payment_advances_smoke.sql'; Users = @('owner_id', 'cashier_id', 'outsider_id') },
    @{ Path = 'backend/tests/notification_sync_smoke.sql'; Users = @('owner_id', 'cashier_id', 'outsider_id') },
    @{ Path = 'backend/tests/verify_pilot_smoke.sql'; Users = @('owner_id', 'cashier_id', 'outsider_id') }
)

$ids = @{
    owner_id = '10000000-0000-4000-8000-000000000001'
    cashier_id = '10000000-0000-4000-8000-000000000002'
    outsider_id = '10000000-0000-4000-8000-000000000003'
}

foreach ($test in $tests) {
    Write-Host "Running $($test.Path)"
    $arguments = @('-U', 'postgres', '-d', 'postgres', '-v', 'ON_ERROR_STOP=1')
    foreach ($name in $test.Users) {
        $arguments += @('-v', "$name=$($ids[$name])")
    }
    $sql = Get-Content -Raw -LiteralPath $test.Path
    # Read RPC money columns are decimal text now. Quote only integer literals
    # in predicates on those returned fields; comparisons between fields remain
    # text-to-text, and write payloads / table storage are not rewritten.
    $moneyPredicate = '(\b(?:[a-z_][a-z0-9_]*\.)?(?:amount_minor|paid_minor|balance_minor|opening_minor|debit_minor|credit_minor|unapplied_minor|limit_minor|actual_minor|remaining_minor)\b)(\s*(?:<>|!=|>=|<=|=|>|<)\s*)(-?\d+)\b'
    $sql = [System.Text.RegularExpressions.Regex]::Replace(
        $sql,
        $moneyPredicate,
        [System.Text.RegularExpressions.MatchEvaluator]{
            param($match)
            return "$($match.Groups[1].Value)$($match.Groups[2].Value)'$($match.Groups[3].Value)'"
        }
    )
    $sql | & docker exec -i $container psql @arguments
    if ($LASTEXITCODE -ne 0) {
        throw "SQL test failed: $($test.Path)"
    }
}

Write-Host 'All local SQL smoke tests passed. No production database was contacted.'
