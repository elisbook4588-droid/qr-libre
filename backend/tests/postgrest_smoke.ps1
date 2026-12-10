param(
  [switch]$SelfTestHostValidation
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

function Get-ApiPortFromConfig {
  param([Parameter(Mandatory)][string]$ConfigPath)

  $section = ''
  foreach ($line in [IO.File]::ReadAllLines($ConfigPath)) {
    $clean = ($line -split '#', 2)[0].Trim()
    if ($clean -match '^\[([^\]]+)\]$') {
      $section = $Matches[1]
      continue
    }
    if ($section -eq 'api' -and $clean -match '^port\s*=\s*(\d+)\s*$') {
      $port = [int]$Matches[1]
      if ($port -lt 1 -or $port -gt 65535) { throw 'LOCAL_CONFIG_INVALID' }
      return $port
    }
  }
  throw 'LOCAL_API_PORT_NOT_CONFIGURED'
}

function Assert-LocalApiUrl {
  param(
    [Parameter(Mandatory)][string]$Url,
    [Parameter(Mandatory)][int]$ConfiguredPort
  )

  $uri = $null
  if (-not [Uri]::TryCreate($Url, [UriKind]::Absolute, [ref]$uri)) { throw 'LOCAL_API_URL_INVALID' }
  if ($uri.Scheme -cne 'http' -or $uri.UserInfo -or $uri.Query -or $uri.Fragment -or
      ($uri.AbsolutePath -ne '/' -and $uri.AbsolutePath -ne '') -or
      $uri.Port -ne $ConfiguredPort) {
    throw 'NON_LOCAL_API_URL_REJECTED'
  }

  # Accept only a literal loopback address or localhost. Do not resolve arbitrary
  # names (and never issue HTTP) based on status output from an unexpected host.
  $hostName = $uri.DnsSafeHost.Trim('[', ']')
  $literal = $null
  if ([Net.IPAddress]::TryParse($hostName, [ref]$literal)) {
    if (-not [Net.IPAddress]::IsLoopback($literal)) { throw 'NON_LOCAL_API_URL_REJECTED' }
    return $uri
  }
  if ($hostName -ine 'localhost') { throw 'NON_LOCAL_API_URL_REJECTED' }

  try { $addresses = [Net.Dns]::GetHostAddresses($hostName) }
  catch { throw 'LOCALHOST_DID_NOT_RESOLVE' }
  if (-not $addresses -or $addresses.Count -eq 0) { throw 'LOCALHOST_DID_NOT_RESOLVE' }
  foreach ($address in $addresses) {
    if (-not [Net.IPAddress]::IsLoopback($address)) { throw 'NON_LOCAL_API_URL_REJECTED' }
  }
  return $uri
}

function Invoke-JsonHttp {
  param(
    [Parameter(Mandatory)][ValidateSet('GET','POST','DELETE')][string]$Method,
    [Parameter(Mandatory)][Uri]$Uri,
    [Parameter(Mandatory)][hashtable]$Headers,
    [AllowNull()][object]$Body,
    [Parameter(Mandatory)][string]$Label
  )

  $handler = [Net.Http.HttpClientHandler]::new()
  $handler.AllowAutoRedirect = $false
  $client = [Net.Http.HttpClient]::new($handler)
  $httpMethod = switch ($Method) {
    'GET' { [Net.Http.HttpMethod]::Get }
    'POST' { [Net.Http.HttpMethod]::Post }
    'DELETE' { [Net.Http.HttpMethod]::Delete }
  }
  $request = [Net.Http.HttpRequestMessage]::new($httpMethod, $Uri)
  try {
    foreach ($name in $Headers.Keys) {
      if (-not $request.Headers.TryAddWithoutValidation([string]$name, [string]$Headers[$name])) {
        throw "HTTP_HEADER_INVALID:$Label"
      }
    }
    if ($null -ne $Body) {
      $json = ConvertTo-Json -InputObject $Body -Depth 20 -Compress
      $request.Content = [Net.Http.StringContent]::new($json, [Text.Encoding]::UTF8, 'application/json')
    }
    try { $response = $client.SendAsync($request).GetAwaiter().GetResult() }
    catch { throw "HTTP_TRANSPORT_FAILED:$Label" }
    try {
      $status = [int]$response.StatusCode
      $content = $response.Content.ReadAsStringAsync().GetAwaiter().GetResult()
      $parsed = $null
      if (-not [string]::IsNullOrWhiteSpace($content)) {
        try { $parsed = ConvertFrom-Json -InputObject $content -ErrorAction Stop }
        catch { if ($status -ge 200 -and $status -lt 300) { throw "HTTP_JSON_INVALID:$Label" } }
      }
      return [pscustomobject]@{ Status = $status; Json = $parsed }
    }
    finally { $response.Dispose() }
  }
  finally {
    $request.Dispose()
    $client.Dispose()
    $handler.Dispose()
  }
}

function Assert-Status {
  param($Response, [int]$Expected, [string]$Label)
  if ($Response.Status -ne $Expected) {
    $code = Get-ErrorCode $Response.Json
    throw "HTTP_STATUS_MISMATCH:$Label expected=$Expected actual=$($Response.Status) error_code=$code"
  }
}

function Get-ErrorCode {
  param($Json)
  if ($null -eq $Json) { return 'missing_error_object' }
  if ($Json -is [System.Array]) { return 'unexpected_error_array' }
  $codeProperty = $Json.PSObject.Properties['code']
  $messageProperty = $Json.PSObject.Properties['message']
  if ($null -eq $codeProperty -or $null -eq $messageProperty -or
      [string]::IsNullOrWhiteSpace([string]$messageProperty.Value)) { return 'invalid_error_shape' }
  $code = [string]$codeProperty.Value
  if ($code -notmatch '^[A-Z0-9_]{2,40}$') { return 'invalid_error_code' }
  return $code
}

function ConvertTo-ExactMinorUnitString {
  param([Parameter(Mandatory)][object]$Value, [Parameter(Mandatory)][string]$Label)
  if ($Value -isnot [string]) { throw "MONEY_FIELD_NOT_DECIMAL_STRING:$Label" }
  $text = $Value
  if ($text -notmatch '^(0|[1-9][0-9]*)$') { throw "MONEY_FIELD_NOT_DECIMAL_STRING:$Label" }
  return $text
}

function Assert-RpcError {
  param($Response, [int]$ExpectedStatus, [string]$ExpectedCode, [string]$Label)
  Assert-Status $Response $ExpectedStatus $Label
  $code = Get-ErrorCode $Response.Json
  if ($code -ne $ExpectedCode) { throw "HTTP_ERROR_CODE_MISMATCH:$Label expected=$ExpectedCode actual=$code" }
}

function Invoke-Rpc {
  param(
    [Uri]$BaseUri,
    [string]$AnonKey,
    [string]$AccessToken,
    [string]$Name,
    [hashtable]$Arguments,
    [string]$Label
  )
  $headers = @{
    apikey = $AnonKey
    Authorization = "Bearer $AccessToken"
    Accept = 'application/json'
  }
  $rpcUri = [Uri]::new($BaseUri, "rest/v1/rpc/$Name")
  return Invoke-JsonHttp -Method POST -Uri $rpcUri -Headers $headers -Body $Arguments -Label $Label
}

function Invoke-AuthAdmin {
  param(
    [Uri]$BaseUri,
    [string]$ServiceKey,
    [string]$Method,
    [string]$Path,
    [object]$Body,
    [string]$Label
  )
  $headers = @{ apikey = $ServiceKey; Authorization = "Bearer $ServiceKey"; Accept = 'application/json' }
  return Invoke-JsonHttp -Method $Method -Uri ([Uri]::new($BaseUri, $Path)) -Headers $headers -Body $Body -Label $Label
}

if ($SelfTestHostValidation) {
  $port = 55421
  foreach ($good in @("http://127.0.0.1:$port", "http://[::1]:$port")) {
    $null = Assert-LocalApiUrl -Url $good -ConfiguredPort $port
  }
  $null = Assert-LocalApiUrl -Url "http://localhost:$port" -ConfiguredPort $port
  $badUrls = @(
    "https://127.0.0.1:$port",
    "http://127.0.0.1:55422",
    "http://127.0.0.1.evil.invalid:$port",
    "http://example.invalid:$port",
    "http://user:password@127.0.0.1:$port",
    "http://127.0.0.1:$port/path"
  )
  foreach ($bad in $badUrls) {
    $rejected = $false
    try { $null = Assert-LocalApiUrl -Url $bad -ConfiguredPort $port }
    catch { $rejected = $true }
    if (-not $rejected) { throw 'HOST_GUARD_SELF_TEST_FAILED' }
  }
  if ((ConvertTo-ExactMinorUnitString '9007199254740993' 'precision-self-test') -cne '9007199254740993') {
    throw 'MONEY_STRING_SELF_TEST_FAILED'
  }
  'PASS: local API host guard and exact decimal-string assertion self-tests.'
  exit 0
}

$backendPath = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$configPath = Join-Path $backendPath 'supabase/config.toml'
if (-not (Test-Path -LiteralPath $configPath -PathType Leaf)) { throw 'LOCAL_SUPABASE_CONFIG_MISSING' }
$configuredPort = Get-ApiPortFromConfig -ConfigPath $configPath
$projectConfig = [IO.File]::ReadAllText($configPath)
if ($projectConfig -notmatch '(?m)^\s*project_id\s*=\s*"[A-Za-z0-9_-]+"\s*$') { throw 'LOCAL_PROJECT_ID_MISSING' }

$supabase = Get-Command supabase -ErrorAction SilentlyContinue
if ($null -eq $supabase) { throw 'SUPABASE_CLI_NOT_FOUND' }

# Capture status output only in memory. Never echo, persist, or interpolate its
# contents into an exception: it contains local anon/service-role credentials.
$statusLines = @(& $supabase.Source status --workdir $backendPath --output env 2>$null)
$statusExit = $LASTEXITCODE
if ($statusExit -ne 0) { throw 'LOCAL_SUPABASE_STATUS_UNAVAILABLE' }
$localEnv = @{}
foreach ($line in $statusLines) {
  if ([string]$line -match '^([A-Z][A-Z0-9_]*)=(.*)$') {
    $value = $Matches[2].Trim()
    if ($value.Length -ge 2 -and $value[0] -eq '"' -and $value[$value.Length - 1] -eq '"') {
      $value = $value.Substring(1, $value.Length - 2)
    }
    $localEnv[$Matches[1]] = $value
  }
}
$apiUrl = [string]$localEnv['API_URL']
$anonKey = [string]$localEnv['ANON_KEY']
$serviceKey = [string]$localEnv['SERVICE_ROLE_KEY']
if ([string]::IsNullOrWhiteSpace($apiUrl) -or [string]::IsNullOrWhiteSpace($anonKey) -or
    [string]::IsNullOrWhiteSpace($serviceKey)) { throw 'LOCAL_SUPABASE_STATUS_MISSING_REQUIRED_VALUES' }

# This is the first network-related operation. Fail closed before any HTTP when
# status reports a host/protocol/port outside this backend's local config.
$apiUri = Assert-LocalApiUrl -Url $apiUrl -ConfiguredPort $configuredPort
$baseUri = [Uri]::new($apiUri.GetLeftPart([UriPartial]::Authority) + '/')

$fixtureIds = [Collections.Generic.List[string]]::new()
$userIds = @{}
$ownerToken = $null
$cashierToken = $null
$outsiderToken = $null
$nonce = [Guid]::NewGuid().ToString('N')
$passwordBytes = New-Object byte[] 24
$passwordRng = [Security.Cryptography.RandomNumberGenerator]::Create()
$passwordRng.GetBytes($passwordBytes)
$password = 'Envax-local-' + [Convert]::ToBase64String($passwordBytes) + '!aA7'
$passwordRng.Dispose()
$users = @(
  [pscustomobject]@{ Role = 'owner'; Email = "owner-$nonce@envax-smoke.invalid" },
  [pscustomobject]@{ Role = 'cashier'; Email = "cashier-$nonce@envax-smoke.invalid" },
  [pscustomobject]@{ Role = 'outsider'; Email = "outsider-$nonce@envax-smoke.invalid" }
)
$successCount = 0

try {
  foreach ($fixture in $users) {
    $created = Invoke-AuthAdmin -BaseUri $baseUri -ServiceKey $serviceKey -Method POST `
      -Path 'auth/v1/admin/users' -Body @{ email = $fixture.Email; password = $password; email_confirm = $true } `
      -Label "auth-fixture-$($fixture.Role)"
    Assert-Status $created 200 "auth-fixture-$($fixture.Role)"
    $userId = [string]$created.Json.id
    if ($userId -notmatch '^[0-9a-fA-F-]{36}$') { throw "AUTH_FIXTURE_ID_INVALID:$($fixture.Role)" }
    $fixtureIds.Add($userId)
    $userIds[$fixture.Role] = $userId

    $signIn = Invoke-JsonHttp -Method POST -Uri ([Uri]::new($baseUri, 'auth/v1/token?grant_type=password')) `
      -Headers @{ apikey = $anonKey; Accept = 'application/json' } `
      -Body @{ email = $fixture.Email; password = $password } -Label "auth-signin-$($fixture.Role)"
    Assert-Status $signIn 200 "auth-signin-$($fixture.Role)"
    if ([string]::IsNullOrWhiteSpace([string]$signIn.Json.access_token)) { throw "AUTH_TOKEN_MISSING:$($fixture.Role)" }
    switch ($fixture.Role) {
      'owner' { $ownerToken = [string]$signIn.Json.access_token }
      'cashier' { $cashierToken = [string]$signIn.Json.access_token }
      'outsider' { $outsiderToken = [string]$signIn.Json.access_token }
    }
  }

  $workspaceResponse = Invoke-Rpc $baseUri $anonKey $ownerToken 'envax_create_workspace' `
    @{ p_name = "HTTP smoke $nonce"; p_kind = 'business' } 'owner-create-workspace'
  Assert-Status $workspaceResponse 200 'owner-create-workspace'
  $workspaceId = [string]$workspaceResponse.Json
  if ($workspaceId -notmatch '^[0-9a-fA-F-]{36}$') { throw 'WORKSPACE_ID_INVALID' }

  $accountResponse = Invoke-Rpc $baseUri $anonKey $ownerToken 'envax_create_account' `
    @{ p_workspace = $workspaceId; p_label = "Smoke cash $nonce"; p_kind = 'cash'; p_currency = 'COP' } 'owner-create-account'
  Assert-Status $accountResponse 200 'owner-create-account'
  $accountId = [string]$accountResponse.Json
  if ($accountId -notmatch '^[0-9a-fA-F-]{36}$') { throw 'ACCOUNT_ID_INVALID' }

  $amount = Get-Random -Minimum 150000 -Maximum 950000
  $obligationResponse = Invoke-Rpc $baseUri $anonKey $ownerToken 'envax_create_obligation' `
    @{ p_workspace = $workspaceId; p_kind = 'sale'; p_condition = 'credit'; p_direction = 'receivable';
      p_amount = $amount; p_currency = 'COP'; p_due = (Get-Date).AddDays(10).ToString('yyyy-MM-dd');
      p_reference = "HTTP-$nonce"; p_key = [Guid]::NewGuid().ToString() } 'owner-create-obligation'
  Assert-Status $obligationResponse 200 'owner-create-obligation'
  $obligationId = [string]$obligationResponse.Json
  if ($obligationId -notmatch '^[0-9a-fA-F-]{36}$') { throw 'OBLIGATION_ID_INVALID' }

  $paymentAmount = [int][Math]::Max(1, [Math]::Floor($amount / 2))
  $paymentKey = [Guid]::NewGuid().ToString()
  $allocation = @(@{ obligation_id = $obligationId; amount_minor = $paymentAmount })
  $paymentResponse = Invoke-Rpc $baseUri $anonKey $ownerToken 'envax_record_payment' `
    @{ p_workspace = $workspaceId; p_account = $accountId; p_direction = 'in'; p_method = 'cash';
      p_amount = $paymentAmount; p_currency = 'COP'; p_occurred = [DateTime]::UtcNow.ToString('o');
      p_key = $paymentKey; p_allocations = $allocation } 'owner-record-payment'
  Assert-Status $paymentResponse 200 'owner-record-payment'
  $paymentId = [string]$paymentResponse.Json
  if ($paymentId -notmatch '^[0-9a-fA-F-]{36}$') { throw 'PAYMENT_ID_INVALID' }

  $balances = Invoke-Rpc $baseUri $anonKey $ownerToken 'envax_obligation_balances' `
    @{ p_workspace = $workspaceId } 'owner-read-obligations'
  Assert-Status $balances 200 'owner-read-obligations'
  $balanceRow = @($balances.Json | Where-Object { [string]$_.id -eq $obligationId }) | Select-Object -First 1
  if ($null -eq $balanceRow) { throw 'OBLIGATION_BALANCE_MISMATCH' }
  $amountText = ConvertTo-ExactMinorUnitString $balanceRow.amount_minor 'obligation.amount_minor'
  $paidText = ConvertTo-ExactMinorUnitString $balanceRow.paid_minor 'obligation.paid_minor'
  $balanceText = ConvertTo-ExactMinorUnitString $balanceRow.balance_minor 'obligation.balance_minor'
  if ($amountText -cne $amount.ToString([Globalization.CultureInfo]::InvariantCulture) -or
      $paidText -cne $paymentAmount.ToString([Globalization.CultureInfo]::InvariantCulture) -or
      $balanceText -cne ($amount - $paymentAmount).ToString([Globalization.CultureInfo]::InvariantCulture)) {
    throw 'OBLIGATION_BALANCE_MISMATCH'
  }

  $payments = Invoke-Rpc $baseUri $anonKey $ownerToken 'envax_list_payments' `
    @{ p_workspace = $workspaceId; p_limit = 50; p_before = $null; p_before_id = $null } 'owner-list-payments'
  Assert-Status $payments 200 'owner-list-payments'
  $listedPayment = @($payments.Json | Where-Object { [string]$_.id -eq $paymentId }) | Select-Object -First 1
  if ($null -eq $listedPayment) { throw 'PAYMENT_NOT_LISTED' }
  $listedPaymentAmount = ConvertTo-ExactMinorUnitString $listedPayment.amount_minor 'payment.amount_minor'
  if ($listedPaymentAmount -cne $paymentAmount.ToString([Globalization.CultureInfo]::InvariantCulture)) { throw 'PAYMENT_NOT_LISTED' }

  # A formalized advance classifies an existing unallocated payment; it must not
  # create another financial movement or obligation.
  $counterparty = Invoke-Rpc $baseUri $anonKey $ownerToken 'envax_create_counterparty' `
    @{ p_workspace = $workspaceId; p_name = "Advance customer $nonce"; p_kind = 'customer'; p_key = [Guid]::NewGuid().ToString() } 'owner-create-advance-counterparty'
  Assert-Status $counterparty 200 'owner-create-advance-counterparty'
  $counterpartyId = [string]$counterparty.Json
  if ($counterpartyId -notmatch '^[0-9a-fA-F-]{36}$') { throw 'COUNTERPARTY_ID_INVALID' }
  $advanceAmount = 777
  $advancePayment = Invoke-Rpc $baseUri $anonKey $ownerToken 'envax_record_payment' `
    @{ p_workspace = $workspaceId; p_account = $accountId; p_direction = 'in'; p_method = 'cash';
      p_amount = $advanceAmount; p_currency = 'COP'; p_occurred = [DateTime]::UtcNow.ToString('o');
      p_key = [Guid]::NewGuid().ToString(); p_allocations = @() } 'owner-record-advance-payment'
  Assert-Status $advancePayment 200 'owner-record-advance-payment'
  $advancePaymentId = [string]$advancePayment.Json
  if ($advancePaymentId -notmatch '^[0-9a-fA-F-]{36}$') { throw 'PAYMENT_ID_INVALID' }
  $advance = Invoke-Rpc $baseUri $anonKey $ownerToken 'envax_register_payment_advance' `
    @{ p_workspace = $workspaceId; p_payment = $advancePaymentId; p_counterparty = $counterpartyId;
      p_key = [Guid]::NewGuid().ToString() } 'owner-register-payment-advance'
  Assert-Status $advance 200 'owner-register-payment-advance'
  $advanceId = [string]$advance.Json
  if ($advanceId -notmatch '^[0-9a-fA-F-]{36}$') { throw 'ADVANCE_ID_INVALID' }
  $advanceList = Invoke-Rpc $baseUri $anonKey $ownerToken 'envax_list_payment_advances' `
    @{ p_workspace = $workspaceId; p_limit = 50 } 'owner-list-payment-advances'
  Assert-Status $advanceList 200 'owner-list-payment-advances'
  $listedAdvance = @($advanceList.Json | Where-Object { [string]$_.advance_id -eq $advanceId }) | Select-Object -First 1
  if ($null -eq $listedAdvance -or
      (ConvertTo-ExactMinorUnitString $listedAdvance.amount_minor 'advance.amount_minor') -cne '777' -or
      (ConvertTo-ExactMinorUnitString $listedAdvance.remaining_minor 'advance.remaining_minor') -cne '777' -or
      [string]$listedAdvance.target_direction -cne 'receivable') { throw 'PAYMENT_ADVANCE_NOT_LISTED' }

  $inviteResponse = Invoke-Rpc $baseUri $anonKey $ownerToken 'envax_create_invitation' `
    @{ p_workspace = $workspaceId; p_email = $users[1].Email; p_role = 'cashier'; p_valid_for = '00:15:00' } 'owner-invite-cashier'
  Assert-Status $inviteResponse 200 'owner-invite-cashier'
  $invitation = @($inviteResponse.Json) | Select-Object -First 1
  if ($null -eq $invitation -or [string]::IsNullOrWhiteSpace([string]$invitation.invitation_id) -or
      [string]::IsNullOrWhiteSpace([string]$invitation.invitation_token)) { throw 'INVITATION_RESPONSE_INVALID' }

  $accepted = Invoke-Rpc $baseUri $anonKey $cashierToken 'envax_accept_invitation' `
    @{ p_invitation = [string]$invitation.invitation_id; p_token = [string]$invitation.invitation_token } 'cashier-accept-invitation'
  Assert-Status $accepted 200 'cashier-accept-invitation'
  if ([string]$accepted.Json -ne $workspaceId) { throw 'CASHIER_WORKSPACE_MISMATCH' }

  $granted = Invoke-Rpc $baseUri $anonKey $ownerToken 'envax_grant_account' `
    @{ p_workspace = $workspaceId; p_account = $accountId; p_user = $userIds['cashier']; p_record = $true } 'owner-grant-cashier-account'
  Assert-Status $granted 204 'owner-grant-cashier-account'

  $cashierAccounts = Invoke-Rpc $baseUri $anonKey $cashierToken 'envax_list_accounts' `
    @{ p_workspace = $workspaceId } 'cashier-read-accounts'
  Assert-Status $cashierAccounts 200 'cashier-read-accounts'
  if (@($cashierAccounts.Json | Where-Object { [string]$_.id -eq $accountId }).Count -ne 1) { throw 'CASHIER_ACCOUNT_NOT_VISIBLE' }

  $installments = @(
    @{ due_date = (Get-Date).AddDays(3).ToString('yyyy-MM-dd'); amount_minor = $paymentAmount },
    @{ due_date = (Get-Date).AddDays(6).ToString('yyyy-MM-dd'); amount_minor = ($amount - $paymentAmount) }
  )
  $schedule = Invoke-Rpc $baseUri $anonKey $ownerToken 'envax_create_installment_schedule' `
    @{ p_workspace = $workspaceId; p_obligation = $obligationId; p_installments = $installments; p_key = [Guid]::NewGuid().ToString() } 'owner-create-installment-schedule'
  Assert-Status $schedule 200 'owner-create-installment-schedule'
  if ([string]$schedule.Json -notmatch '^[0-9a-fA-F-]{36}$') { throw 'INSTALLMENT_SCHEDULE_ID_INVALID' }

  $cashierForbidden = Invoke-Rpc $baseUri $anonKey $cashierToken 'envax_create_installment_schedule' `
    @{ p_workspace = $workspaceId; p_obligation = $obligationId; p_installments = $installments; p_key = [Guid]::NewGuid().ToString() } 'cashier-create-installment-schedule'
  Assert-RpcError $cashierForbidden 400 'P0001' 'cashier-create-installment-schedule'
  if ([string]$cashierForbidden.Json.message -cne 'FORBIDDEN') { throw 'CASHIER_SCHEDULE_FORBIDDEN_SHAPE_MISMATCH' }

  $outsiderForbidden = Invoke-Rpc $baseUri $anonKey $outsiderToken 'envax_obligation_balances' `
    @{ p_workspace = $workspaceId } 'outsider-read-obligations'
  Assert-RpcError $outsiderForbidden 400 'P0001' 'outsider-read-obligations'
  if ([string]$outsiderForbidden.Json.message -cne 'FORBIDDEN') { throw 'OUTSIDER_READ_FORBIDDEN_SHAPE_MISMATCH' }

  # Verify that actual PostgREST JSON preserves values beyond JS safe integer.
  $precisionAccount = Invoke-Rpc $baseUri $anonKey $ownerToken 'envax_create_account' `
    @{ p_workspace = $workspaceId; p_label = "Precision cash $nonce"; p_kind = 'cash'; p_currency = 'COP' } 'owner-create-precision-account'
  Assert-Status $precisionAccount 200 'owner-create-precision-account'
  $precisionAccountId = [string]$precisionAccount.Json
  if ($precisionAccountId -notmatch '^[0-9a-fA-F-]{36}$') { throw 'PRECISION_ACCOUNT_ID_INVALID' }

  $precisionOpening = Invoke-Rpc $baseUri $anonKey $ownerToken 'envax_record_opening_balance' `
    @{ p_workspace = $workspaceId; p_account = $precisionAccountId; p_amount = '9007199254740991';
      p_currency = 'COP'; p_effective_at = [DateTime]::UtcNow.AddMinutes(-1).ToString('o'); p_key = [Guid]::NewGuid().ToString() } `
    'owner-record-precision-opening'
  Assert-Status $precisionOpening 200 'owner-record-precision-opening'

  $precisionPayment = Invoke-Rpc $baseUri $anonKey $ownerToken 'envax_record_payment' `
    @{ p_workspace = $workspaceId; p_account = $precisionAccountId; p_direction = 'in'; p_method = 'cash';
      p_amount = 2; p_currency = 'COP'; p_occurred = [DateTime]::UtcNow.ToString('o');
      p_key = [Guid]::NewGuid().ToString(); p_allocations = @() } 'owner-record-precision-payment'
  Assert-Status $precisionPayment 200 'owner-record-precision-payment'

  $precisionBalances = Invoke-Rpc $baseUri $anonKey $ownerToken 'envax_list_account_balances' `
    @{ p_workspace = $workspaceId } 'owner-read-precision-balances'
  Assert-Status $precisionBalances 200 'owner-read-precision-balances'
  $precisionBalanceRow = @($precisionBalances.Json | Where-Object { [string]$_.account_id -eq $precisionAccountId }) | Select-Object -First 1
  if ($null -eq $precisionBalanceRow -or
      (ConvertTo-ExactMinorUnitString $precisionBalanceRow.balance_minor 'precision.balance_minor') -cne '9007199254740993') {
    throw 'POSTGREST_AGGREGATED_BALANCE_NOT_EXACT'
  }

  # P0 Android contract: register an isolated device, ingest only parsed facts,
  # deduplicate by fingerprint, and keep reconciliation human-reviewed.
  $deviceToken = ('{0}{1}' -f [Guid]::NewGuid().ToString('N'), [Guid]::NewGuid().ToString('N')).Substring(0, 64)
  $deviceKey = [Guid]::NewGuid().ToString()
  $deviceResponse = Invoke-Rpc $baseUri $anonKey $ownerToken 'envax_register_device' `
    @{ p_workspace = $workspaceId; p_label = "Android P0 $nonce"; p_token = $deviceToken; p_key = $deviceKey } 'owner-register-envax-device'
  Assert-Status $deviceResponse 200 'owner-register-envax-device'
  $deviceRow = @($deviceResponse.Json) | Select-Object -First 1
  $deviceId = [string]$deviceRow.device_id
  if ($deviceId -notmatch '^[0-9a-fA-F-]{36}$' -or [string]$deviceRow.device_token -cne $deviceToken) { throw 'ENVAX_DEVICE_RESPONSE_INVALID' }

  $fingerprint = ('{0}{1}' -f [Guid]::NewGuid().ToString('N'), [Guid]::NewGuid().ToString('N')).Substring(0, 64)
  $ingestArgs = @{ p_device = $deviceId; p_token = $deviceToken; p_provider = 'Nequi';
    p_source_package = 'com.nequi.MobileApp'; p_observed_at = [DateTime]::UtcNow.ToString('o');
    p_amount_minor = 250000; p_currency = 'COP'; p_reference = [string]$obligationResponse.Json;
    p_fingerprint = $fingerprint; p_key = [Guid]::NewGuid().ToString(); p_direction = 'in' }
  $ingested = Invoke-Rpc $baseUri $anonKey $anonKey 'envax_ingest_notification' $ingestArgs 'device-ingest-notification'
  Assert-Status $ingested 200 'device-ingest-notification'
  $ingestRow = @($ingested.Json) | Select-Object -First 1
  $observationId = [string]$ingestRow.observation_id
  $candidateId = [string]$ingestRow.candidate_id
  if ($observationId -notmatch '^[0-9a-fA-F-]{36}$' -or $candidateId -notmatch '^[0-9a-fA-F-]{36}$') { throw 'ENVAX_INGEST_RESPONSE_INVALID' }

  $retryArgs = $ingestArgs.Clone()
  $retryArgs.p_key = [Guid]::NewGuid().ToString()
  $retry = Invoke-Rpc $baseUri $anonKey $anonKey 'envax_ingest_notification' $retryArgs 'device-ingest-fingerprint-retry'
  Assert-Status $retry 200 'device-ingest-fingerprint-retry'
  if ([string]$retry.Json[0].observation_id -cne $observationId -or [string]$retry.Json[0].candidate_id -cne $candidateId) { throw 'ENVAX_FINGERPRINT_DEDUPE_FAILED' }

  $proposal = Invoke-Rpc $baseUri $anonKey $ownerToken 'envax_propose_reconciliation' `
    @{ p_workspace = $workspaceId; p_candidate = $candidateId; p_obligation = $obligationId; p_method = 'reference'; p_key = [Guid]::NewGuid().ToString() } 'owner-propose-notification-reconciliation'
  Assert-Status $proposal 200 'owner-propose-notification-reconciliation'
  $reconciliationId = [string]$proposal.Json[0].reconciliation_id
  if ($reconciliationId -notmatch '^[0-9a-fA-F-]{36}$') { throw 'ENVAX_RECONCILIATION_RESPONSE_INVALID' }

  $evidence = Invoke-Rpc $baseUri $anonKey $ownerToken 'envax_attach_evidence' `
    @{ p_workspace = $workspaceId; p_candidate = $candidateId; p_reconciliation = $reconciliationId; p_kind = 'invoice_a2';
      p_storage_path = "private/$nonce-a2.jpg"; p_sha256 = ('c' * 64); p_key = [Guid]::NewGuid().ToString() } 'owner-attach-notification-evidence'
  Assert-Status $evidence 200 'owner-attach-notification-evidence'

  $review = Invoke-Rpc $baseUri $anonKey $ownerToken 'envax_review_reconciliation' `
    @{ p_workspace = $workspaceId; p_reconciliation = $reconciliationId; p_status = 'operator_accepted';
      p_note = 'local HTTP smoke operator review'; p_key = [Guid]::NewGuid().ToString() } 'owner-review-notification-reconciliation'
  Assert-Status $review 204 'owner-review-notification-reconciliation'
  $candidateList = Invoke-Rpc $baseUri $anonKey $ownerToken 'envax_list_payment_candidates' `
    @{ p_workspace = $workspaceId; p_limit = 50 } 'owner-list-notification-candidates'
  Assert-Status $candidateList 200 'owner-list-notification-candidates'
  $candidateRow = @($candidateList.Json | Where-Object { [string]$_.candidate_id -eq $candidateId }) | Select-Object -First 1
  if ($null -eq $candidateRow -or [string]$candidateRow.status -cne 'reconciled') { throw 'ENVAX_CANDIDATE_NOT_RECONCILED' }

  $revoke = Invoke-Rpc $baseUri $anonKey $ownerToken 'envax_revoke_device' `
    @{ p_workspace = $workspaceId; p_device = $deviceId } 'owner-revoke-envax-device'
  Assert-Status $revoke 204 'owner-revoke-envax-device'
  $revokedIngest = Invoke-Rpc $baseUri $anonKey $anonKey 'envax_ingest_notification' $ingestArgs 'revoked-device-ingest'
  Assert-RpcError $revokedIngest 400 'P0001' 'revoked-device-ingest'
  if ([string]$revokedIngest.Json.message -cne 'DEVICE_REVOKED') { throw 'ENVAX_REVOKED_DEVICE_ALLOWED' }

  $successCount = 35
  "PASS: PostgREST smoke completed ($successCount scenario assertions) against configured local Supabase only."
}
catch {
  # Do not emit exception bodies, HTTP payloads, credentials, or bearer tokens.
  $safeMessage = [string]$_.Exception.Message
  if ($safeMessage -match '^(HTTP_STATUS_MISMATCH|HTTP_ERROR_CODE_MISMATCH|HTTP_TRANSPORT_FAILED|HTTP_JSON_INVALID|AUTH_FIXTURE_ID_INVALID|AUTH_TOKEN_MISSING|WORKSPACE_ID_INVALID|ACCOUNT_ID_INVALID|OBLIGATION_ID_INVALID|PAYMENT_ID_INVALID|COUNTERPARTY_ID_INVALID|ADVANCE_ID_INVALID|PAYMENT_ADVANCE_NOT_LISTED|OBLIGATION_BALANCE_MISMATCH|PAYMENT_NOT_LISTED|MONEY_FIELD_NOT_DECIMAL_STRING|INVITATION_RESPONSE_INVALID|CASHIER_WORKSPACE_MISMATCH|CASHIER_ACCOUNT_NOT_VISIBLE|INSTALLMENT_SCHEDULE_ID_INVALID|CASHIER_SCHEDULE_FORBIDDEN_SHAPE_MISMATCH|OUTSIDER_READ_FORBIDDEN_SHAPE_MISMATCH|PRECISION_ACCOUNT_ID_INVALID|POSTGREST_AGGREGATED_BALANCE_NOT_EXACT|ENVAX_[A-Z0-9_]+|LOCAL_[A-Z0-9_]+|NON_LOCAL_API_URL_REJECTED|SUPABASE_CLI_NOT_FOUND)') {
    throw $safeMessage
  }
  throw 'POSTGREST_SMOKE_FAILED; detailed response data suppressed to protect credentials.'
}
finally {
  # Auth fixtures exist only in this local project. Best-effort removal uses
  # service_role solely on the Auth admin endpoint; never on PostgREST.
  foreach ($fixtureId in $fixtureIds) {
    try {
      $null = Invoke-AuthAdmin -BaseUri $baseUri -ServiceKey $serviceKey -Method DELETE `
        -Path "auth/v1/admin/users/$fixtureId" -Body $null -Label 'auth-fixture-cleanup'
    }
    catch { Write-Warning 'Auth fixture cleanup failed; delete only these synthetic *.invalid users from the disposable local Supabase Auth instance.' }
  }
  $ownerToken = $null; $cashierToken = $null; $outsiderToken = $null; $password = $null
  $anonKey = $null; $serviceKey = $null; $statusLines = $null; $localEnv = $null
}
