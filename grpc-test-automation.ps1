# gRPC Test Automation Script for PowerShell 5.1+
<#
.SYNOPSIS
    Автоматический запуск port-forward и gRPC тестов для multiple сервисов.

.DESCRIPTION
    Параллельно запускает port-forward для всех сервисов, ждёт готовности,
    выполняет grpcurl команды, показывает результаты.

.USAGE
    .\grpc-test-automation.ps1

.REQUIREMENTS
    - kubectl
    - grpcurl
    - PowerShell 5.1+
#>

$ErrorActionPreference = "Stop"

# Initialize logging
$Global:LogFile = "$env:CI_PROJECT_DIR/grpc-test-results.log"
$Global:JUnitFile = "$env:CI_PROJECT_DIR/test-results.xml"
$Global:TestResults = @()
$Global:InvoiceId = $null
$Global:OrderId = $null
$Global:WithdrawalTaskId = $null
$Global:ExchangeTaskId = $null
$Global:FileStorageObjectKey = $null

function Get-RepoRoot([string]$startDir) {
    $current = $startDir
    for ($i = 0; $i -lt 8; $i++) {
        if (-not [string]::IsNullOrWhiteSpace($current)) {
            if (Test-Path (Join-Path $current "backend")) {
                return $current
            }
        }
        $parent = $null
        try {
            $parent = Split-Path -Path $current -Parent
        } catch {
            $parent = $null
        }
        if ([string]::IsNullOrWhiteSpace($parent) -or $parent -eq $current) {
            break
        }
        $current = $parent
    }
    return $null
}

$Global:RepoRoot = $null
if ($env:CI_PROJECT_DIR -and (Test-Path $env:CI_PROJECT_DIR)) {
    $Global:RepoRoot = $env:CI_PROJECT_DIR
} else {
    $Global:RepoRoot = Get-RepoRoot $PSScriptRoot
}

$Global:ProtoRoot = $null
if ($Global:RepoRoot) {
    $protoCandidates = @(
        (Join-Path $Global:RepoRoot "protos"),
        (Join-Path $Global:RepoRoot "postman/grpc/protos")
    )
    foreach ($candidate in $protoCandidates) {
        if (Test-Path $candidate) {
            $Global:ProtoRoot = $candidate
            break
        }
    }
}
if (-not $Global:ProtoRoot) {
    $Global:ProtoRoot = Join-Path $PSScriptRoot "protos"
}

function Get-FirstExistingPath([string[]]$Candidates) {
    foreach ($path in $Candidates) {
        if (-not [string]::IsNullOrWhiteSpace($path) -and (Test-Path $path)) {
            return $path
        }
    }
    return $Candidates[0]
}

$Global:GeoipProtoPath = Get-FirstExistingPath @(
    (Join-Path $Global:ProtoRoot "geoip_data.proto"),
    (Join-Path $Global:RepoRoot "geoip_data.proto"),
    (Join-Path $Global:RepoRoot "backend/services/geoip-data/geoip-data-types/proto/geoip_data.proto")
)
$Global:GeoipImportPath = Split-Path -Path $Global:GeoipProtoPath -Parent

$Global:HealthProtoPath = Get-FirstExistingPath @(
    (Join-Path $Global:ProtoRoot "health.proto"),
    (Join-Path $Global:RepoRoot "health.proto")
)
$Global:HealthImportPath = Split-Path -Path $Global:HealthProtoPath -Parent

$Global:FileStorageProtoPath = Get-FirstExistingPath @(
    (Join-Path $Global:ProtoRoot "file_storage.proto"),
    (Join-Path $Global:RepoRoot "file_storage.proto"),
    (Join-Path $Global:RepoRoot "backend/services/file-storage/file-storage-types/proto/file_storage.proto")
)
$Global:FileStorageImportPath = Split-Path -Path $Global:FileStorageProtoPath -Parent

$Global:EmailVerificationProtoPath = Get-FirstExistingPath @(
    (Join-Path $Global:ProtoRoot "email_verification.proto"),
    (Join-Path $Global:RepoRoot "backend/services/email-verification/email-verification-types/proto/email_verification.proto")
)
$Global:EmailVerificationImportPath = Split-Path -Path $Global:EmailVerificationProtoPath -Parent

$Global:CryptoExchangesProtoPath = Get-FirstExistingPath @(
    (Join-Path $Global:ProtoRoot "crypto_exchanges/v1/service.proto"),
    (Join-Path $Global:RepoRoot "backend/services/crypto-exchanges/crypto-exchanges-types/proto/crypto_exchanges/v1/service.proto")
)
$Global:CryptoExchangesBackendProtoRoot = Join-Path $Global:RepoRoot "backend/services/crypto-exchanges/crypto-exchanges-types/proto"
if ($Global:CryptoExchangesProtoPath -like ((Join-Path $Global:ProtoRoot "*"))) {
    $Global:CryptoExchangesImportPath = $Global:ProtoRoot
} else {
    $Global:CryptoExchangesImportPath = $Global:CryptoExchangesBackendProtoRoot
}

$Global:FileStorageProtoTempDir = $null
$Global:FileStorageProtoTempPath = $null
$Global:EmbeddedFileStorageProto = @'
syntax = "proto3";

package file_storage;

service FileStorage {
  rpc CreateFile(CreateFileRequest) returns (CreateFileResponse);
  rpc GetFile(GetFileRequest) returns (stream GetFileResponse);
  rpc DeleteFile(DeleteFileRequest) returns (DeleteFileResponse);
  rpc ListFiles(ListFilesRequest) returns (ListFilesResponse);
}

enum Bucket {
  KYC = 0;
}

message CreateFileRequest {
  string object_key = 1;
  Bucket bucket = 2;
  bytes file = 3;
}

message CreateFileResponse {
  bool success = 1;
  string message = 2;
}

message GetFileRequest {
  string object_key = 1;
  Bucket bucket = 2;
}

message GetFileResponse {
  bytes chunk = 1;
}

message DeleteFileRequest {
  repeated string object_keys = 1;
  Bucket bucket = 2;
}

message DeleteFileResponse {
  bool success = 1;
  string message = 2;
  int32 deleted_count = 3;
}

message ListFilesRequest {
  string prefix = 1;
  Bucket bucket = 2;
}

message ListFilesResponse {
  repeated FileObject objects = 1;
}

message FileObject {
  string key = 1;
  int64 size = 2;
}
'@

function Write-Log($Message, $Level = "INFO") {
    $timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    $logLine = "[$timestamp] [$Level] $Message"
    Write-Host $logLine
    Add-Content -Path $Global:LogFile -Value $logLine -ErrorAction SilentlyContinue
}

function Write-TestResult($TestName, $Passed, $Duration, $Output = "", $Error = "") {
    $result = [PSCustomObject]@{
        Name = $TestName
        Passed = $Passed
        Duration = $Duration
        Output = $Output
        Error = $Error
        Timestamp = Get-Date -Format "yyyy-MM-ddTHH:mm:ss"
    }
    $Global:TestResults += $result
    
    $status = if ($Passed) { "PASS" } else { "FAIL" }
    Write-Log "TEST [$status] $TestName (${Duration}ms)" $(if ($Passed) { "SUCCESS" } else { "ERROR" })
    if ($Error) {
        Write-Log "  Error: $Error" "ERROR"
    }
}

function Export-JUnitReport() {
    $passedCount = ($Global:TestResults | Where-Object { $_.Passed }).Count
    $failedCount = ($Global:TestResults | Where-Object { -not $_.Passed }).Count
    $totalTime = [math]::Round(($Global:TestResults | Measure-Object -Property Duration -Sum).Sum / 1000, 2)
    
    $xml = '<?xml version="1.0" encoding="UTF-8"?>' + "`n"
    $xml += '<testsuites name="gRPC Smoke Tests" tests="' + $Global:TestResults.Count + '" failures="' + $failedCount + '" time="' + $totalTime + '">' + "`n"
    
    foreach ($svc in $Global:TestResults | Group-Object { $_.Name.Split('/')[0].Trim() }) {
        $svcPassed = ($svc.Group | Where-Object { $_.Passed }).Count
        $svcFailed = ($svc.Group | Where-Object { -not $_.Passed }).Count
        $xml += '  <testsuite name="' + $svc.Name + '" tests="' + $svc.Count + '" failures="' + $svcFailed + '">' + "`n"
        foreach ($test in $svc.Group) {
            $className = $svc.Name
            $testName = $test.Name.Replace($svc.Name + " / ", "")
            $time = [math]::Round($test.Duration / 1000, 3)
            
            if ($test.Passed) {
                $xml += '    <testcase classname="' + $className + '" name="' + $testName + '" time="' + $time + '"/>' + "`n"
            } else {
                $errorMsg = [System.Security.SecurityElement]::Escape($test.Error)
                $xml += '    <testcase classname="' + $className + '" name="' + $testName + '" time="' + $time + '">' + "`n"
                $xml += '      <failure message="' + $errorMsg + '"><![CDATA[' + $test.Output + ']]></failure>' + "`n"
                $xml += '    </testcase>' + "`n"
            }
        }
        $xml += '  </testsuite>' + "`n"
    }
    
    $xml += '</testsuites>'
    $xml | Out-File -FilePath $Global:JUnitFile -Encoding UTF8
    Write-Log "JUnit report saved to: $Global:JUnitFile" "SUCCESS"
}

# Конфигурация сервисов: имя = {namespace, podName|podSelector, local-port}
# Рекомендуется podSelector (стабильно при пересоздании pod'ов). podName можно указать для точного выбора.
$services = @{
    "email-sender" = @{
        namespace = "email-sender-dev"
        podSelector = "app.kubernetes.io/name=email-sender"
        port = 50051
        servicePort = 50051
        tests = @(
            @{
                name = "Common sender"
                method = "templates.common.EmailService.Send"
                data = '{"recipient":"a.sirotenko@lunu.io","to_any_custom_basic":{"subject":"Test Common","content":"Hi Test Common"}}'
            },
            @{
                name = "F2C sender"
                method = "templates.f2c.EmailService.Send"
                data = '{"recipient":"a.sirotenko@lunu.io","to_customer_auth_email_confirmation":{"code":"000000","date_time":"2026-03-11T00:00:00Z"}}'
            },
            @{
                name = "C2F sender"
                method = "templates.c2f.EmailService.Send"
                data = '{"recipient":"a.sirotenko@lunu.io","to_any_custom_basic":{"subject":"Test C2F","content":"Hi Test C2F"}}'
            },
            @{
                name = "Health Check"
                method = "grpc.health.v1.Health.Check"
                data = '{}'
            }
            @{
                name = "Health Watch (streaming, EmailService)"
                method = "grpc.health.v1.Health.Watch"
                data = '{"service":"templates.common.EmailService"}'
            }
        )
    }
    "oracle-pool" = @{
        namespace = "oracle-pool-dev"
        podSelector = "app.kubernetes.io/name=oracle-pool"
        port = 31333
        servicePort = 50051
        tests = @(
            @{
                name = "Subscribe"
                method = "oracle_pool.v1.OraclePoolService.Subscribe"
                data = '{"task_id":"5f9f2e7a-0a3e-4c2f-9f3e-6d42a3f3b7c3","currency":"USDC","network":"polygon","amount":"54","to_address":"0xa438B2dD4a6c8214c0Ea2a1CdD9C621fE204947F","callback_url":"https://webhook.site/3bacba55-29d0-4834-a95a-93c3d7cbb7ca","timeout_blockchain_sec":15}'
            },
            @{
                name = "Unsubscribe"
                method = "oracle_pool.v1.OraclePoolService.Unsubscribe"
                data = '{"task_id":"5f9f2e7a-0a3e-4c2f-9f3e-6d42a3f3b7c3","network":"polygon"}'
            },
            @{
                name = "TaskFoundByReserve"
                method = "oracle_pool.v1.OraclePoolService.TaskFoundByReserve"
                data = '{"task_id":"5f9f2e7a-0a3e-4c2f-9f3e-6d42a3f3b7c3"}'
            },
            @{
                name = "Get Transaction"
                method = "oracle_pool.v1.OraclePoolService.GetTransaction"
                data = '{"network":"polygon","transaction_hash":"0x0ee4aca7522d575a1cdd7cab6e2a30a9430e4f32531323148959209ccee3a962"}'
            },
            @{
                name = "Health Check"
                method = "grpc.health.v1.Health.Check"
                data = '{}'
            }
            @{
                name = "Health Watch (streaming, OraclePoolService)"
                method = "grpc.health.v1.Health.Watch"
                data = '{"service":"oracle_pool.v1.OraclePoolService"}'
            }
        )
    }
    "orders" = @{
        namespace = "orders-dev"
        podSelector = "app.kubernetes.io/name=orders"
        port = 12333
        servicePort = 50051
        tests = @(
            @{
                name = "Create order"
                method = "orders.v1.OrdersService.CreateOrder"
                data = '{"idempotence_key":"__IDEMPOTENCE_KEY__","merchant_id":"0e1e905a-40cf-47c2-877f-aef8e2f732c4","source_type":"SOURCE_TYPE_WIDGET","source_id":"12345678901234567890123456789012","assetCode":"EUR","amount":"10.00","amount_side":"AMOUNT_SIDE_INPUT","allowedPaymentCurrencyCodes":["EUR"],"description":"test order","ttl_seconds":600}'
            },
            @{
                name = "Get Order Meta By Id"
                method = "orders.v1.OrdersService.GetOrderMetaById"
                data = '{"order_id":"019cd733-53dd-7572-82fc-915035aa4ca4"}'
            },
            @{
                name = "Get Order Meta Legacy By Id"
                method = "orders.v1.OrdersService.GetOrderMetaLegacyByOldId"
                data = '{"legacy_order_old_id":"019cd733-53dd-7572-82fc-915035aa4ca4"}'
            },
            @{
                name = "Get Order Full By Id"
                method = "orders.v1.OrdersService.GetOrderFullById"
                data = '{"order_id":"019ce210-c810-70a0-a88b-0c293e431523"}'
            },
            @{
                name = "Get Order Full Legacy By Old Id"
                method = "orders.v1.OrdersService.GetOrderFullLegacyByOldId"
                data = '{"legacy_order_old_id":"019ce210-c810-70a0-a88b-0c293e431523"}'
            },
            @{
                name = "Import Orders"
                method = "orders.v1.OrdersService.ImportOrders"
                headers = @("x-migration-token:F099759C-70FD-4D57-8C77-69F2AB4C29C9")
                data = '{"orders":[{"idempotence_key":"__GUID__","merchant_id":"0e1e905a-40cf-47c2-877f-aef8e2f732c4","source_type":"SOURCE_TYPE_WIDGET","source_id":"12345678901234567890123456789013","asset_code":"EUR","amount":"10.00","amount_side":"AMOUNT_SIDE_INPUT","allowed_payment_currency_codes":["EUR"],"description":"test order","email":"a.sirotenko@lunu.io","old_id":"__GUID__","created_at":"2026-03-12T13:32:27.831Z","expires":"2026-03-12T13:32:27.831Z","receipt_code":"__GUID__"}]}'
                validate = @{ pmTests = @(
                    @{ name = "Response is OK"; responseOk = $true },
                    @{ name = "Has importedCount field"; hasFields = @(@{ name = "importedCount"; type = "number" }) },
                    @{ name = "Has alreadyPresentCount field"; hasFields = @(@{ name = "alreadyPresentCount"; type = "number" }) },
                    @{ name = "importedCount equals 1"; fieldValues = @(@{ name = "importedCount"; value = 1 }) },
                    @{ name = "alreadyPresentCount equals 0"; fieldValues = @(@{ name = "alreadyPresentCount"; value = 0 }) }
                )}
            },
            @{
                name = "Health Check"
                method = "orders.v1.OrdersService.HealthCheck"
                data = '{}'
            }
        )
    }
    "email-verification" = @{
        namespace = "email-verification-dev"
        podSelector = "app.kubernetes.io/name=email-verification"
        port = 23444
        servicePort = 50051
        proto = $Global:EmailVerificationProtoPath
        importPath = $Global:EmailVerificationImportPath
        tests = @(
            @{
                name = "Get status"
                method = "email_verification.EmailVerificationService.GetStatus"
                data = '{"task_id":"019cd7bc-ac65-79b0-b2ce-ee36bc02585e"}'
            },
            @{
                name = "Verify code"
                method = "email_verification.EmailVerificationService.VerifyCode"
                data = '{"task_id":"019cd7bc-ac65-79b0-b2ce-ee36bc02585e","code":"000001"}'
            },
            @{
                name = "Request verification"
                method = "email_verification.EmailVerificationService.RequestVerification"
                data = '{"task_id":"019cd7bc-ac65-79b0-b2ce-ee36bc02585e","email":"a.sirotenko@lunu.io"}'
                skip = $true
            }
        )
    }
    "exchange-flows" = @{
        namespace = "exchange-flows-dev"
        podSelector = "app.kubernetes.io/name=exchange-flows"
        port = 21333
        servicePort = 50051
        tests = @(
            @{
                name = "CreateSimulation"
                method = "exchange_flows.v1.ExchangeFlowsService.CreateSimulation"
                data = '{"source_asset":"BTC","target_asset":"AED","amount":"0.01","amount_kind":"AMOUNT_KIND_SOURCE","client_kind":"CLIENT_KIND_PAYMENTS"}'
            },
            @{
                name = "CreateRun"
                method = "exchange_flows.v1.ExchangeFlowsService.CreateRun"
                data = '{"source_asset":"BNB","target_asset":"AED","amount":{"value":"AAAFAH+qAAAAAAAAAAAAAA=="},"client_kind":"CLIENT_KIND_PAYMENTS"}'
            },
            @{
                name = "GetSimulation"
                method = "exchange_flows.v1.ExchangeFlowsService.GetSimulation"
                data = '{"id":{"value":"AZzeDXDPcmGyICyl556OgA=="}}'
            },
            @{
                name = "GetRun"
                method = "exchange_flows.v1.ExchangeFlowsService.GetRun"
                data = '{"id":{"value":"AZzhuwMHdcCUqww3G+L08g=="}}'
            }
        )
    }
    "crypto-exchanges" = @{
        namespace = "crypto-exchanges-dev"
        podSelector = "app.kubernetes.io/name=crypto-exchanges"
        port = 41333
        servicePort = 50051
        proto = $Global:CryptoExchangesProtoPath
        importPath = $Global:CryptoExchangesImportPath
        tests = @(
            @{
                name = "Health Check"
                method = "grpc.health.v1.Health.Check"
                data = '{}'
                proto = $Global:HealthProtoPath
                importPath = $Global:HealthImportPath
                validate = @{ pmTests = @(
                    @{ name = "Response is OK"; responseOk = $true },
                    @{ name = "Status is SERVING"; fieldValues = @(@{ name = "status"; value = "SERVING" }) }
                )}
            },
            @{
                name = "GetExchangeKindInfos"
                method = "crypto_exchanges.v1.CryptoExchangesService.GetExchangeKindInfos"
                data = '{}'
                validate = @{ pmTests = @(
                    @{ name = "Response is OK"; responseOk = $true },
                    @{ name = "Has infos array"; hasFields = @(@{ name = "infos"; type = "array" }) },
                    @{ name = "Array is not empty"; arrayMinLength = @(@{ name = "infos"; min = 1 }) }
                )}
            },
            @{
                name = "GetDepositAddress GATE BTC"
                method = "crypto_exchanges.v1.CryptoExchangesService.GetDepositAddress"
                data = '{"exchange_key_id":{"value":"LioFr9sRQz6K10VWGnSoKg=="},"kind":"EXCHANGE_KIND_GATE","asset":"BTC"}'
                validate = @{ pmTests = @(
                    @{ name = "Response is OK"; responseOk = $true },
                    @{ name = "Has asset field"; hasFields = @(@{ name = "asset"; type = "string" }) },
                    @{ name = "Has address field"; hasFields = @(@{ name = "address"; type = "string" }) },
                    @{ name = "Asset is BTC"; fieldValues = @(@{ name = "asset"; value = "BTC" }) }
                )}
            },
            @{
                name = "GetExchangeInfo BTC-USDT"
                method = "crypto_exchanges.v1.CryptoExchangesService.GetExchangeInfo"
                data = '{"from_asset":"BTC","to_asset":"USDT","kind":"EXCHANGE_KIND_GATE"}'
                validate = @{ pmTests = @(
                    @{ name = "Response is OK"; responseOk = $true },
                    @{ name = "Has fees object"; hasFields = @(@{ name = "fees"; type = "object" }) },
                    @{ name = "Has fees.takerFee"; hasNested = @("fees.takerFee") },
                    @{ name = "Has precision object"; hasFields = @(@{ name = "precision"; type = "object" }) },
                    @{ name = "Has precision fields"; hasNested = @("precision.minBase", "precision.minQuote", "precision.basePrecision", "precision.quotePrecision") }
                )}
            },
            @{
                name = "GetWithdrawalInfo BTC"
                method = "crypto_exchanges.v1.CryptoExchangesService.GetWithdrawalInfo"
                data = '{"asset":"BTC","network":"BTC","kind":"EXCHANGE_KIND_GATE"}'
                validate = @{ pmTests = @(
                    @{ name = "Response is OK"; responseOk = $true },
                    @{ name = "Has fees object"; hasFields = @(@{ name = "fees"; type = "object" }) },
                    @{ name = "Has fees.networkFee"; hasNested = @("fees.networkFee") },
                    @{ name = "Has fees.exchangeFee"; hasNested = @("fees.exchangeFee") }
                )}
            },
            @{
                name = "CreateExchange BTC-USDT (Kraken)"
                method = "crypto_exchanges.v1.CryptoExchangesService.CreateExchange"
                data = '{"client_id":"test-client-001","kind":"EXCHANGE_KIND_KRAKEN","exchange_key_id":{"value":"LioFr9sRQz6K10VWGnSoKg=="},"from_asset":"BTC","to_asset":"USDT","amount":{"value":"AAAAAAMAAAAAAAAAAAAAAA=="},"side":"EXCHANGE_SIDE_TO"}'
                validate = @{ pmTests = @(
                    @{ name = "Response is OK"; responseOk = $true },
                    @{ name = "Has meta object"; hasFields = @(@{ name = "meta"; type = "object" }) },
                    @{ name = "Has progress object"; hasFields = @(@{ name = "progress"; type = "object" }) },
                    @{ name = "Has meta.id.value"; hasNested = @("meta.id.value") },
                    @{ name = "Has meta.createdAt.value"; hasNested = @("meta.createdAt.value") },
                    @{ name = "Has meta.exchangeKeyId.value"; hasNested = @("meta.exchangeKeyId.value") }
                )}
                captureResponse = $true
            },
            @{
                name = "FindExchange"
                method = "crypto_exchanges.v1.CryptoExchangesService.FindExchange"
                data = '{"task_id":{"value":"__CAPTURED_EXCHANGE_ID__"}}'
                validate = @{ pmTests = @(
                    @{ name = "Response is OK"; responseOk = $true },
                    @{ name = "Has meta object"; hasFields = @(@{ name = "meta"; type = "object" }) },
                    @{ name = "Has progress object"; hasFields = @(@{ name = "progress"; type = "object" }) }
                )}
            },
            @{
                name = "FindExchange Completed"
                method = "crypto_exchanges.v1.CryptoExchangesService.FindExchange"
                data = '{"task_id":{"value":"__CAPTURED_EXCHANGE_ID__"}}'
                validate = @{ pmTests = @(
                    @{ name = "Response is OK"; responseOk = $true },
                    @{ name = "Has completed progress"; hasNested = @("progress.completed") },
                    @{ name = "Has completed timestamps"; hasNested = @("progress.completed.startedAt.value", "progress.completed.completedAt.value") },
                    @{ name = "Has completed amounts"; hasNested = @("progress.completed.feeAmount.value", "progress.completed.fromAmountActual.value", "progress.completed.toAmountActual.value") },
                    @{ name = "Fee asset is BTC"; nestedValues = @(@{ path = "progress.completed.feeAsset"; value = "BTC" }) },
                    @{ name = "Kind is KRAKEN"; nestedValues = @(@{ path = "meta.kind"; value = "EXCHANGE_KIND_KRAKEN" }) },
                    @{ name = "From asset is BTC"; nestedValues = @(@{ path = "meta.fromAsset"; value = "BTC" }) },
                    @{ name = "To asset is USDT"; nestedValues = @(@{ path = "meta.toAsset"; value = "USDT" }) },
                    @{ name = "Side is TO"; nestedValues = @(@{ path = "meta.side"; value = "EXCHANGE_SIDE_TO" }) }
                )}
            },
            @{
                name = "CreateWithdrawal BTC"
                method = "crypto_exchanges.v1.CryptoExchangesService.CreateWithdrawal"
                data = '{"client_id":"test-client-001","kind":"EXCHANGE_KIND_GATE","exchange_key_id":{"value":"LioFr9sRQz6K10VWGnSoKg=="},"asset":"BTC","amount":{"value":"AAAgAAAAAAAAAAAAAAAAAA=="},"network":"BTC","address":"bc1qxy2kgdygjrsqtzq2n0yrf2493p83kkfjhx0wlh","type":{"withdrawal":{}}}'
                validate = @{ pmTests = @(
                    @{ name = "Response is OK"; responseOk = $true },
                    @{ name = "Has meta object"; hasFields = @(@{ name = "meta"; type = "object" }) },
                    @{ name = "Has progress object"; hasFields = @(@{ name = "progress"; type = "object" }) },
                    @{ name = "Has meta.id.value"; hasNested = @("meta.id.value") },
                    @{ name = "Has meta.type"; hasNested = @("meta.type") },
                    @{ name = "Has meta.asset"; nestedValues = @(@{ path = "meta.asset"; value = "BTC" }) },
                    @{ name = "Has meta.network"; nestedValues = @(@{ path = "meta.network"; value = "BTC" }) },
                    @{ name = "Has meta.address"; hasNested = @("meta.address") }
                )}
                captureResponse = $true
            },
            @{
                name = "FindWithdrawal"
                method = "crypto_exchanges.v1.CryptoExchangesService.FindWithdrawal"
                data = '{"task_id":{"value":"__CAPTURED_WITHDRAWAL_ID__"}}'
                validate = @{ pmTests = @(
                    @{ name = "Response is OK"; responseOk = $true },
                    @{ name = "Has meta object"; hasFields = @(@{ name = "meta"; type = "object" }) },
                    @{ name = "Has progress object"; hasFields = @(@{ name = "progress"; type = "object" }) }
                )}
            }
        )
    }
    "payment-invoices" = @{
        namespace = "payment-invoices-dev"
        podSelector = "app.kubernetes.io/name=payment-invoices"
        port = 1033
        servicePort = 50051
        tests = @(
            @{
                name = "Create Invoice"
                method = "payment_invoices.v1.PaymentInvoicesService.CreateInvoice"
                data = '{"source_asset":{"symbol":"BTC"},"fee_config":{"fee_retailer_percent":{"value":"AQAAAAAAAAAAAAAAAAACAA=="},"fee_customer_percent":{"value":"BQAAAAAAAAAAAAAAAAADAA=="}},"id":{"value":"__INVOICE_ID_B64__"},"account_id":{"value":"AZrFdpa0c8Cuik++COQmSA=="},"target_asset":{"symbol":"EUR"},"order_id":{"value":"__ORDER_ID_B64__"},"expires_at":{"value":"2026-12-31T23:59:59Z"},"customer_id":{"value":"O/cRRaqPRbqc1baHcgV9Lg=="},"amount":{"target":{"value":"DAAAAAAAAAAAAAAAAAAAAA=="}}}'
                validate = @{ pmTests = @(
                    @{ name = "Response is OK"; responseOk = $true },
                    @{ name = "Has id.value"; hasNested = @("id.value") },
                    @{ name = "Has order_id.value"; hasNested = @("order_id.value") },
                    @{ name = "Has account_id.value"; hasNested = @("account_id.value") },
                    @{ name = "Has customer_id.value"; hasNested = @("customer_id.value") },
                    @{ name = "Has source_asset.symbol"; hasNested = @("source_asset.symbol") },
                    @{ name = "Has target_asset.symbol"; hasNested = @("target_asset.symbol") },
                    @{ name = "Has created_at.value"; hasNested = @("created_at.value") },
                    @{ name = "Has expires_at.value"; hasNested = @("expires_at.value") },
                    @{ name = "Has updated_at.value"; hasNested = @("updated_at.value") },
                    @{ name = "Has amount.target.value"; hasNested = @("amount.target.value") },
                    @{ name = "Has pending.created"; hasNested = @("pending.created") }
                )}
                captureResponse = $true
            },
            @{
                name = "Get Invoice"
                method = "payment_invoices.v1.PaymentInvoicesService.GetInvoice"
                data = '{"id":{"value":"__CAPTURED_INVOICE_ID__"}}'
                validate = @{ pmTests = @(
                    @{ name = "Response is OK"; responseOk = $true },
                    @{ name = "Has id.value"; hasNested = @("id.value") },
                    @{ name = "Has order_id.value"; hasNested = @("order_id.value") },
                    @{ name = "Has account_id.value"; hasNested = @("account_id.value") },
                    @{ name = "Has customer_id.value"; hasNested = @("customer_id.value") },
                    @{ name = "Has source_asset.symbol"; hasNested = @("source_asset.symbol") },
                    @{ name = "Has target_asset.symbol"; hasNested = @("target_asset.symbol") },
                    @{ name = "Has amount.target.value"; hasNested = @("amount.target.value") }
                )}
            },
            @{
                name = "Health Check"
                method = "grpc.health.v1.Health.Check"
                data = '{}'
                validate = @{ pmTests = @(
                    @{ name = "Response is OK"; responseOk = $true },
                    @{ name = "Has status field"; hasFields = @(@{ name = "status"; type = "string" }) }
                )}
            },
            @{
                name = "Get Invoice By Order"
                method = "payment_invoices.v1.PaymentInvoicesService.GetInvoiceByOrder"
                data = '{"order_id":{"value":"__CAPTURED_ORDER_ID__"}}'
                validate = @{ pmTests = @(
                    @{ name = "Response is OK"; responseOk = $true },
                    @{ name = "Has id.value"; hasNested = @("id.value") },
                    @{ name = "Has order_id.value"; hasNested = @("order_id.value") },
                    @{ name = "Has account_id.value"; hasNested = @("account_id.value") },
                    @{ name = "Has customer_id.value"; hasNested = @("customer_id.value") },
                    @{ name = "Has source_asset.symbol"; hasNested = @("source_asset.symbol") },
                    @{ name = "Has target_asset.symbol"; hasNested = @("target_asset.symbol") },
                    @{ name = "Has amount.target.value"; hasNested = @("amount.target.value") }
                )}
            },
            @{
                name = "Cancel Invoice"
                method = "payment_invoices.v1.PaymentInvoicesService.CancelInvoice"
                data = '{"id":{"value":"__CAPTURED_INVOICE_ID__"}}'
                validate = @{ pmTests = @(
                    @{ name = "Has id.value"; hasNested = @("id.value") },
                    @{ name = "Has order_id.value"; hasNested = @("order_id.value") },
                    @{ name = "Has account_id.value"; hasNested = @("account_id.value") },
                    @{ name = "Has customer_id.value"; hasNested = @("customer_id.value") },
                    @{ name = "Has source_asset.symbol"; hasNested = @("source_asset.symbol") },
                    @{ name = "Has target_asset.symbol"; hasNested = @("target_asset.symbol") },
                    @{ name = "Has amount.target.value"; hasNested = @("amount.target.value") },
                    @{ name = "Has cancelled.cancelled_at.value"; hasNested = @("cancelled.cancelled_at.value") }
                )}
            }
        )
    }
    "file-storage" = @{
        namespace = "file-storage-dev"
        podSelector = "app.kubernetes.io/name=file-storage"
        port = 33333
        servicePort = 50051
        proto = $Global:FileStorageProtoPath
        importPath = $Global:FileStorageImportPath
        tests = @(
            @{
                name = "CreateFile"
                method = "file_storage.FileStorage.CreateFile"
                data = '{"object_key":"__FILE_OBJECT_KEY__","bucket":"KYC","file":"aGVsbG8="}'
                validate = @{ pmTests = @(
                    @{ name = "Response is OK"; responseOk = $true },
                    @{ name = "Has success"; hasFields = @(@{ name = "success"; type = "boolean" }) },
                    @{ name = "Has message"; hasFields = @(@{ name = "message"; type = "string" }) },
                    @{ name = "success is true"; fieldValues = @(@{ name = "success"; value = $true }) }
                )}
            }
            @{
                name = "GetFile (streaming)"
                method = "file_storage.FileStorage.GetFile"
                data = '{"object_key":"__FILE_OBJECT_KEY__","bucket":"KYC"}'
                validate = @{ pmTests = @(
                    @{ name = "gRPC status is OK (code 0)"; grpcStatusOk = $true },
                    @{ name = "Response is OK"; responseOk = $true }
                )}
            }
            @{
                name = "ListFiles"
                method = "file_storage.FileStorage.ListFiles"
                data = '{"prefix":"__FILE_OBJECT_PREFIX__","bucket":"KYC"}'
                validate = @{ pmTests = @(
                    @{ name = "Response is OK"; responseOk = $true },
                    @{ name = "Has objects"; hasFields = @(@{ name = "objects"; type = "array" }) }
                )}
            }
            @{
                name = "DeleteFile"
                method = "file_storage.FileStorage.DeleteFile"
                data = '{"object_keys":["__FILE_OBJECT_KEY__"],"bucket":"KYC"}'
                validate = @{ pmTests = @(
                    @{ name = "Response is OK"; responseOk = $true },
                    @{ name = "Has success"; hasFields = @(@{ name = "success"; type = "boolean" }) },
                    @{ name = "Has message"; hasFields = @(@{ name = "message"; type = "string" }) },
                    @{ name = "Has deletedCount"; hasFields = @(@{ name = "deletedCount"; type = "number" }) },
                    @{ name = "success is true"; fieldValues = @(@{ name = "success"; value = $true }) }
                )}
            }
        )
    }
    "geoip-data" = @{
        namespace = "geoip-data-dev"
        podSelector = "app.kubernetes.io/name=geoip-data"
        port = 33
        servicePort = 50051
        proto = $Global:GeoipProtoPath
        importPath = $Global:GeoipImportPath
        tests = @(
            @{
                name = "GetIpAddressInfo"
                method = "geoip_data.v1.GeoipDataService.GetIpAddressInfo"
                data = '{"ip":"8.8.8.8"}'
                validate = @{ pmTests = @(
                    @{ name = "gRPC status is OK"; grpcStatusOk = $true },
                    @{ name = "Response has ip field"; hasFields = @(@{ name = "ip"; type = "string" }) },
                    @{ name = "Response has countryCode field"; hasFields = @(@{ name = "countryCode"; type = "string" }) }
                )}
            }
        )
    }
}

# ============================================================================
# ФУНКЦИИ
# ============================================================================

function Write-Header($text) {
    Write-Host "`n========================================" -ForegroundColor Cyan
    Write-Host $text -ForegroundColor Cyan
    Write-Host "========================================" -ForegroundColor Cyan
}

function Write-Success($text) {
    Write-Host "[OK] $text" -ForegroundColor Green
}

function Write-Error($text) {
    Write-Host "[FAIL] $text" -ForegroundColor Red
}

function Write-Info($text) {
    Write-Host "[INFO] $text" -ForegroundColor Yellow
}

function Get-PodName($namespace, $podName, $podSelector) {
    if ($podName) {
        $exists = kubectl -n $namespace get pod $podName -o name 2>$null
        if ($LASTEXITCODE -eq 0 -and $exists) {
            return $podName
        }
        return $null
    }

    if (!$podSelector) {
        return $null
    }

    # Берём первый READY pod по selector (стабильно для deployment/rs)
    # Не используем jsonpath фильтры (они часто ломаются и могут вернуть склеенные имена)
    $pods = kubectl -n $namespace get pod -l $podSelector --field-selector=status.phase=Running -o jsonpath="{range .items[*]}{.metadata.name}{'|'}{.status.containerStatuses[0].ready}{'\n'}{end}" 2>$null
    if ($LASTEXITCODE -ne 0 -or !$pods) {
        return $null
    }

    $lines = $pods -split "`n" | Where-Object { $_ -and $_.Contains('|') }
    $ready = $lines | Where-Object { ($_ -split '\|')[1] -eq 'true' } | Select-Object -First 1
    if ($ready) {
        return ($ready -split '\|')[0]
    }

    $first = $lines | Select-Object -First 1
    if ($first) {
        return ($first -split '\|')[0]
    }

    return $null
}

function Show-AvailablePods($namespace) {
    Write-Host "`nAvailable pods in namespace '$namespace':" -ForegroundColor Yellow
    kubectl -n $namespace get pod --field-selector=status.phase=Running -o custom-columns="NAME:.metadata.name,STATUS:.status.phase,READY:.status.containerStatuses[0].ready" 2>$null
    Write-Host ""
}

function Start-PortForward($namespace, $pod, $localPort, $remotePort) {
    $job = Start-Job -ScriptBlock {
        param($ns, $p, $lp, $rp)
        kubectl -n $ns port-forward --address 127.0.0.1 $p ${lp}:$rp 2>&1
    } -ArgumentList $namespace, $pod, $localPort, $remotePort
    return $job
}

function Test-PortOpen($port, $timeoutSec = 30) {
    $start = Get-Date
    while (((Get-Date).Subtract($start)).TotalSeconds -lt $timeoutSec) {
        try {
            $client = New-Object System.Net.Sockets.TcpClient
            try {
                $async = $client.BeginConnect("127.0.0.1", $port, $null, $null)
                if ($async.AsyncWaitHandle.WaitOne(500)) {
                    $client.EndConnect($async) | Out-Null
                    if ($client.Connected) {
                        return $true
                    }
                }
            } finally {
                $client.Close()
            }
        } catch {}
        Start-Sleep -Milliseconds 500
    }
    return $false
}

function Invoke-Grpcurl($port, $method, $data, $serviceName, $testName, $headers, $validate, $proto, $importPath) {
    $testStartTime = Get-Date
    $fullTestName = "$serviceName / $testName"
    
    Write-Log "========================================" "INFO"
    Write-Log "TEST START: $fullTestName" "INFO"
    Write-Log "Method: $method" "INFO"
    Write-Log "Port: localhost:$port" "INFO"
    
    if (!$Global:GrpcurlPath -or !(Test-Path $Global:GrpcurlPath)) {
        $errorMsg = "grpcurl path not available"
        Write-Log $errorMsg "ERROR"
        $duration = ([DateTime]::Now - $testStartTime).TotalMilliseconds
        Write-TestResult $fullTestName $false $duration "" $errorMsg
        return $false
    }

    function Escape-WindowsProcessArg([string]$arg) {
        if ($null -eq $arg) { return '""' }

        if ($arg -notmatch '[\s\"]') {
            return $arg
        }

        # Escape for CreateProcess/C runtime parsing so the callee receives the original string.
        # - Wrap in quotes
        # - Escape backslashes that precede a quote
        # - Escape quotes
        $escaped = $arg -replace '(\\*)"', '$1$1\"'
        return '"' + $escaped + '"'
    }

    try {
        $jsonPayload = if ([string]::IsNullOrWhiteSpace($data)) { "{}" } else { [string]$data }
        if ($jsonPayload -like '*__IDEMPOTENCE_KEY__*') {
            $jsonPayload = $jsonPayload.Replace('__IDEMPOTENCE_KEY__', ([Guid]::NewGuid().ToString()))
        }
        function Replace-First([string]$text, [string]$old, [string]$new) {
            $idx = $text.IndexOf($old, [System.StringComparison]::Ordinal)
            if ($idx -lt 0) { return $text }
            return $text.Substring(0, $idx) + $new + $text.Substring($idx + $old.Length)
        }

        while ($jsonPayload -like '*__GUID__*') {
            $jsonPayload = Replace-First $jsonPayload '__GUID__' ([Guid]::NewGuid().ToString())
        }
        # Generate fresh base64 UUIDs for invoice tests
        if ($jsonPayload -like '*__INVOICE_ID_B64__*') {
            $freshInvoiceId = [Convert]::ToBase64String(([Guid]::NewGuid().ToByteArray()))
            $jsonPayload = $jsonPayload.Replace('__INVOICE_ID_B64__', $freshInvoiceId)
        }
        if ($jsonPayload -like '*__ORDER_ID_B64__*') {
            $freshOrderId = [Convert]::ToBase64String(([Guid]::NewGuid().ToByteArray()))
            $jsonPayload = $jsonPayload.Replace('__ORDER_ID_B64__', $freshOrderId)
        }
        # File Storage placeholders
        if ($jsonPayload -like '*__FILE_OBJECT_KEY__*') {
            if (-not $Global:FileStorageObjectKey) {
                $guid = [Guid]::NewGuid().ToString()
                $Global:FileStorageObjectKey = "kyc/$guid/passport.jpg"
            }
            $jsonPayload = $jsonPayload.Replace('__FILE_OBJECT_KEY__', $Global:FileStorageObjectKey)
        }
        if ($jsonPayload -like '*__FILE_OBJECT_PREFIX__*') {
            $prefix = if ($Global:FileStorageObjectKey) {
                ($Global:FileStorageObjectKey -replace '[^/]+$', '')
            } else {
                'kyc/'
            }
            $jsonPayload = $jsonPayload.Replace('__FILE_OBJECT_PREFIX__', $prefix)
        }
        # Substitute captured IDs from previous tests
        if ($jsonPayload -like '*__CAPTURED_INVOICE_ID__*' -and $Global:InvoiceId) {
            $jsonPayload = $jsonPayload.Replace('__CAPTURED_INVOICE_ID__', $Global:InvoiceId)
        }
        if ($jsonPayload -like '*__CAPTURED_ORDER_ID__*' -and $Global:OrderId) {
            $jsonPayload = $jsonPayload.Replace('__CAPTURED_ORDER_ID__', $Global:OrderId)
        }
        if ($jsonPayload -like '*__CAPTURED_EXCHANGE_ID__*' -and $Global:ExchangeTaskId) {
            $jsonPayload = $jsonPayload.Replace('__CAPTURED_EXCHANGE_ID__', $Global:ExchangeTaskId)
        }
        if ($jsonPayload -like '*__CAPTURED_WITHDRAWAL_ID__*' -and $Global:WithdrawalTaskId) {
            $jsonPayload = $jsonPayload.Replace('__CAPTURED_WITHDRAWAL_ID__', $Global:WithdrawalTaskId)
        }
        # Warn if placeholders still present
        if ($jsonPayload -like '*__CAPTURED_*__*') {
            Write-Log "WARNING: Capture placeholders still present in payload - previous test may have failed to capture values" "WARN"
            Write-Log "InvoiceId is null: $($null -eq $Global:InvoiceId), OrderId is null: $($null -eq $Global:OrderId)" "WARN"
        }  
        $target = "localhost:$port"

        Write-Log "Request Payload:" "INFO"
        Write-Log $jsonPayload "INFO"
        
        if ($headers) {
            Write-Log "Headers: $($headers -join '; ')" "INFO"
        }

        $grpcArgs = @(
            "-plaintext",
            "-emit-defaults"
        )

        # Add timeout for streaming Watch methods to prevent infinite hang
        if ($method -like "*Watch*") {
            $grpcArgs += "-max-time"
            $grpcArgs += "5"
            Write-Log "Streaming method detected - adding 5s timeout" "INFO"
        }

        $resolvedProto = $null
        $resolvedImportPath = $null

        if ($proto) {
            $resolvedProto = $proto
            try {
                if (Test-Path $proto) {
                    $resolvedProto = (Resolve-Path $proto).Path
                } else {
                    Write-Log "WARNING: proto file not found at path: $proto" "WARN"
                    $resolvedProto = $null
                    if ($method -like 'file_storage.FileStorage.*') {
                        if (-not $Global:FileStorageProtoTempDir) {
                            $Global:FileStorageProtoTempDir = Join-Path ([IO.Path]::GetTempPath()) ("grpc-protos-" + [Guid]::NewGuid().ToString())
                            New-Item -ItemType Directory -Force -Path $Global:FileStorageProtoTempDir | Out-Null
                            $Global:FileStorageProtoTempPath = Join-Path $Global:FileStorageProtoTempDir "file_storage.proto"
                            Set-Content -Path $Global:FileStorageProtoTempPath -Value $Global:EmbeddedFileStorageProto -Encoding UTF8
                        }
                        $resolvedProto = $Global:FileStorageProtoTempPath
                        $resolvedImportPath = $Global:FileStorageProtoTempDir
                        Write-Log "Using embedded file_storage.proto at: $resolvedProto" "WARN"
                    }
                }
            } catch {
                Write-Log "WARNING: failed to resolve proto path '$proto': $_" "WARN"
                $resolvedProto = $null
            }
        }

        if ($importPath -and -not $resolvedImportPath) {
            $resolvedImportPath = $importPath
            try {
                if (Test-Path $importPath) {
                    $resolvedImportPath = (Resolve-Path $importPath).Path
                } else {
                    Write-Log "WARNING: import-path not found at path: $importPath" "WARN"
                    $resolvedImportPath = $null
                }
            } catch {
                Write-Log "WARNING: failed to resolve import-path '$importPath': $_" "WARN"
                $resolvedImportPath = $null
            }
        }

        if ($resolvedProto) {
            $grpcArgs += "-proto"
            $grpcArgs += $resolvedProto
        }
        if ($resolvedImportPath) {
            $grpcArgs += "-import-path"
            $grpcArgs += $resolvedImportPath
        }

        if ($headers) {
            foreach ($header in $headers) {
                $grpcArgs += "-H"
                $grpcArgs += $header
            }
        }

        $grpcArgs += @(
            "-d",
            $jsonPayload,
            $target,
            $method
        )

        Write-Log "grpcurl args: $($grpcArgs -join ' ')" "DEBUG"

        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $Global:GrpcurlPath
        $psi.Arguments = ($grpcArgs | ForEach-Object { Escape-WindowsProcessArg $_ }) -join ' '
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true

        Write-Log "Executing grpcurl..." "INFO"
        $proc = [System.Diagnostics.Process]::Start($psi)
        $stdout = $proc.StandardOutput.ReadToEnd()
        $stderr = $proc.StandardError.ReadToEnd()
        $proc.WaitForExit()

        $output = ($stdout + $stderr).Trim()
        $exitCode = $proc.ExitCode
        
        Write-Log "STDOUT:" "INFO"
        Write-Log $stdout "INFO"
        if ($stderr) {
            Write-Log "STDERR:" "WARN"
            Write-Log $stderr "WARN"
        }

        $isWatchMethod = ($method -like "*Watch*")
        $treatDeadlineAsSuccess = $false

        if ($exitCode -ne 0 -and $isWatchMethod -and -not [string]::IsNullOrWhiteSpace($stdout)) {
            # Only treat a stream termination as success if grpcurl explicitly reports
            # deadline timeout semantics. Any other error must fail the test.
            $looksLikeTimeoutEnd = (
                $stderr -match "DeadlineExceeded" -or
                $stderr -match "context deadline exceeded"
            )
            if ($looksLikeTimeoutEnd) {
                $treatDeadlineAsSuccess = $true
                Write-Log "Watch stream ended by timeout with response; treating as success" "WARN"
            }
        }

        if ($exitCode -eq 0) {
            Write-Log "Exit code: $exitCode" "SUCCESS"
        } elseif ($treatDeadlineAsSuccess) {
            Write-Log "Exit code: $exitCode (expected timeout for Watch stream)" "WARN"
        } else {
            Write-Log "Exit code: $exitCode" "ERROR"
        }

        if ($exitCode -eq 0 -or $treatDeadlineAsSuccess) {
            $validationPassed = $true
            $validationResults = @()
            
            if ($validate) {
                try {
                    $jsonResponse = $stdout | ConvertFrom-Json -ErrorAction Stop
                    Write-Log "Response parsed as JSON successfully" "SUCCESS"
                    
                    if ($validate.pmTests) {
                        Write-Log "Running $($validate.pmTests.Count) pm.test validations..." "INFO"
                        
                        foreach ($pmTest in $validate.pmTests) {
                            $pmTestStart = Get-Date
                            $pmTestName = $pmTest.name
                            $pmTestPassed = $true
                            $pmTestErrors = @()
                            
                            Write-Log "  pm.test: $pmTestName" "INFO"
                            
                            if ($pmTest.responseOk) {
                                if ($stderr -match "error" -or $stdout -match '"error"' -or $stdout -match '"code":') {
                                    $pmTestErrors += "Response contains error"
                                    $pmTestPassed = $false
                                } else {
                                    Write-Log "    ✓ Response is OK" "SUCCESS"
                                }
                            }
                            
                            if ($pmTest.hasFields) {
                                foreach ($fieldCheck in $pmTest.hasFields) {
                                    $fieldName = $fieldCheck.name
                                    $fieldType = $fieldCheck.type
                                    $actualValue = $jsonResponse.$fieldName
                                    
                                    if ($null -eq $actualValue) {
                                        $pmTestErrors += "Field '$fieldName' does not exist"
                                        $pmTestPassed = $false
                                    } else {
                                        $actualType = $actualValue.GetType().Name
                                        $typeMatch = switch ($fieldType) {
                                            "string" { $actualValue -is [string] }
                                            "number" { $actualValue -is [int] -or $actualValue -is [long] -or $actualValue -is [double] }
                                            "boolean" { $actualValue -is [bool] }
                                            "array" { $actualValue -is [array] }
                                            "object" { $actualValue -is [System.Management.Automation.PSCustomObject] }
                                            default { $true }
                                        }
                                        if ($typeMatch) {
                                            Write-Log "    ✓ Field '$fieldName' exists with type $fieldType" "SUCCESS"
                                        } else {
                                            $pmTestErrors += "Field '$fieldName' should be $fieldType, got $actualType"
                                            $pmTestPassed = $false
                                        }
                                    }
                                }
                            }
                            
                            if ($pmTest.fieldValues) {
                                foreach ($fieldCheck in $pmTest.fieldValues) {
                                    $fieldName = $fieldCheck.name
                                    $expectedValue = $fieldCheck.value
                                    $actualValue = $jsonResponse.$fieldName
                                    
                                    if ($null -eq $actualValue) {
                                        $pmTestErrors += "Field '$fieldName' does not exist"
                                        $pmTestPassed = $false
                                    } elseif ($actualValue -ne $expectedValue) {
                                        $pmTestErrors += "Field '$fieldName' expected '$expectedValue', got '$actualValue'"
                                        $pmTestPassed = $false
                                    } else {
                                        Write-Log "    ✓ Field '$fieldName' = '$expectedValue'" "SUCCESS"
                                    }
                                }
                            }
                            
                            if ($pmTest.nestedValues) {
                                foreach ($nestedCheck in $pmTest.nestedValues) {
                                    $path = $nestedCheck.path
                                    $expectedValue = $nestedCheck.value
                                    $parts = $path -split '\.'
                                    $current = $jsonResponse
                                    $found = $true
                                    foreach ($part in $parts) {
                                        $current = $current.$part
                                        if ($null -eq $current) {
                                            $found = $false
                                            break
                                        }
                                    }
                                    if (-not $found) {
                                        $pmTestErrors += "Nested path '$path' does not exist"
                                        $pmTestPassed = $false
                                    } elseif ($current -ne $expectedValue) {
                                        $pmTestErrors += "Nested '$path' expected '$expectedValue', got '$current'"
                                        $pmTestPassed = $false
                                    } else {
                                        Write-Log "    ✓ Nested '$path' = '$expectedValue'" "SUCCESS"
                                    }
                                }
                            }
                            
                            if ($pmTest.hasNested) {
                                foreach ($path in $pmTest.hasNested) {
                                    $result = Test-NestedFieldFlexible -jsonResponse $jsonResponse -path $path
                                    if (-not $result.Success) {
                                        $pmTestErrors += "Nested field '$path' does not exist"
                                        $pmTestPassed = $false
                                    } else {
                                        if ($result.MatchedPath -ne $path) {
                                            Write-Log "    ✓ Nested field '$path' exists (matched '$($result.MatchedPath)')" "SUCCESS"
                                        } else {
                                            Write-Log "    ✓ Nested field '$path' exists" "SUCCESS"
                                        }
                                    }
                                }
                            }
                            
                            if ($pmTest.arrayMinLength) {
                                foreach ($arrCheck in $pmTest.arrayMinLength) {
                                    $fieldName = $arrCheck.name
                                    $minLength = $arrCheck.min
                                    $actualArray = $jsonResponse.$fieldName
                                    
                                    if ($null -eq $actualArray) {
                                        $pmTestErrors += "Array field '$fieldName' does not exist"
                                        $pmTestPassed = $false
                                    } elseif ($actualArray.Count -lt $minLength) {
                                        $pmTestErrors += "Array '$fieldName' expected min length $minLength, got $($actualArray.Count)"
                                        $pmTestPassed = $false
                                    } else {
                                        Write-Log "    ✓ Array '$fieldName' has $($actualArray.Count) items (min: $minLength)" "SUCCESS"
                                    }
                                }
                            }
                            
                            $pmTestDuration = ([DateTime]::Now - $pmTestStart).TotalMilliseconds
                            $validationResults += [PSCustomObject]@{ 
                                Name = $pmTestName; 
                                Passed = $pmTestPassed; 
                                Errors = $pmTestErrors;
                                Duration = $pmTestDuration
                            }
                            
                            if ($pmTestPassed) {
                                Write-Log ("  PASS: {0} ({1})" -f $pmTestName, $pmTestDuration) "SUCCESS"
                            } else {
                                Write-Log ("  FAIL: {0} ({1})" -f $pmTestName, $pmTestDuration) "ERROR"
                                foreach ($err in $pmTestErrors) {
                                    Write-Log "    → $err" "ERROR"
                                }
                                $validationPassed = $false
                            }
                        }
                    }
                } catch {
                    Write-Log "JSON parsing error: $_" "ERROR"
                    Write-Log "Raw response that failed to parse:" "ERROR"
                    Write-Log $stdout "ERROR"
                    $validationPassed = $false
                }
            }
            
            $duration = ([DateTime]::Now - $testStartTime).TotalMilliseconds
            
            if ($validationPassed) {
                # Capture response data for subsequent tests if needed
                if ($test.captureResponse -and $jsonResponse) {
                    # Try snake_case first (as per proto), then camelCase fallback
                    $idProp = $jsonResponse.PSObject.Properties['id']
                    $orderIdProp = $jsonResponse.PSObject.Properties['order_id']
                    $orderIdCamelProp = $jsonResponse.PSObject.Properties['orderId']
                    
                    if ($idProp -and $idProp.Value -and $idProp.Value.value) {
                        $Global:InvoiceId = $idProp.Value.value
                        Write-Log "Captured invoice_id: $($Global:InvoiceId)" "INFO"
                    } elseif ($jsonResponse.id -and $jsonResponse.id.value) {
                        $Global:InvoiceId = $jsonResponse.id.value
                        Write-Log "Captured invoice_id: $($Global:InvoiceId)" "INFO"
                    }
                    
                    # Try snake_case first, then camelCase
                    if ($orderIdProp -and $orderIdProp.Value -and $orderIdProp.Value.value) {
                        $Global:OrderId = $orderIdProp.Value.value
                        Write-Log "Captured order_id (snake_case): $($Global:OrderId)" "INFO"
                    } elseif ($orderIdCamelProp -and $orderIdCamelProp.Value -and $orderIdCamelProp.Value.value) {
                        $Global:OrderId = $orderIdCamelProp.Value.value
                        Write-Log "Captured order_id (camelCase): $($Global:OrderId)" "INFO"
                    } elseif ($jsonResponse.order_id -and $jsonResponse.order_id.value) {
                        $Global:OrderId = $jsonResponse.order_id.value
                        Write-Log "Captured order_id: $($Global:OrderId)" "INFO"
                    } elseif ($jsonResponse.orderId -and $jsonResponse.orderId.value) {
                        $Global:OrderId = $jsonResponse.orderId.value
                        Write-Log "Captured order_id: $($Global:OrderId)" "INFO"
                    } else {
                        Write-Log "WARNING: Could not capture order_id - field not found in response" "WARN"
                        Write-Log "Available properties: $($jsonResponse.PSObject.Properties.Name -join ', ')" "WARN"
                    }

                    if ($method -eq "crypto_exchanges.v1.CryptoExchangesService.CreateWithdrawal") {
                        if ($jsonResponse.meta -and $jsonResponse.meta.id -and $jsonResponse.meta.id.value) {
                            $Global:WithdrawalTaskId = $jsonResponse.meta.id.value
                            Write-Log "Captured withdrawal task_id: $($Global:WithdrawalTaskId)" "INFO"
                        } else {
                            Write-Log "WARNING: Could not capture withdrawal task_id from CreateWithdrawal response" "WARN"
                        }
                    }

                    if ($method -eq "crypto_exchanges.v1.CryptoExchangesService.CreateExchange") {
                        if ($jsonResponse.meta -and $jsonResponse.meta.id -and $jsonResponse.meta.id.value) {
                            $Global:ExchangeTaskId = $jsonResponse.meta.id.value
                            Write-Log "Captured exchange task_id: $($Global:ExchangeTaskId)" "INFO"
                        } else {
                            Write-Log "WARNING: Could not capture exchange task_id from CreateExchange response" "WARN"
                        }
                    }
                }
                $duration = ([DateTime]::Now - $testStartTime).TotalMilliseconds
                Write-Log "TEST COMPLETE: PASS $fullTestName (${duration}ms)" "SUCCESS"
                if ($null -ne $jsonResponse) {
                    Write-Log "Response JSON:" "INFO"
                    Write-Log ($jsonResponse | ConvertTo-Json -Depth 5) "INFO"
                } else {
                    Write-Log "Response JSON parse skipped (streaming or no validation JSON required)" "INFO"
                }
                Write-Log "========================================" "INFO"
                Write-TestResult $fullTestName $true $duration $stdout
                return $true
            } else {
                $errorMsg = "Validation failed: $($validationResults | Where-Object { -not $_.Passed } | ForEach-Object { $_.Name + ': ' + ($_.Errors -join '; ') } | Join-String -Separator '; ')"
                Write-Log "TEST COMPLETE: FAIL $fullTestName (${duration}ms)" "ERROR"
                Write-Log $errorMsg "ERROR"
                Write-Log "DEBUG: JSON response type: $($jsonResponse.GetType().Name)" "ERROR"
                Write-Log "DEBUG: JSON response keys: $($jsonResponse.PSObject.Properties.Name -join ', ')" "ERROR"
                Write-Log "Full JSON response for debugging:" "ERROR"
                Write-Log ($jsonResponse | ConvertTo-Json -Depth 10) "ERROR"
                Write-Log "========================================" "INFO"
                Write-TestResult $fullTestName $false $duration $stdout $errorMsg
                return $false
            }
        } else {
            $duration = ([DateTime]::Now - $testStartTime).TotalMilliseconds
            $errorMsg = "gRPC call failed with exit code $exitCode"
            Write-Log "TEST COMPLETE: FAIL $fullTestName (${duration}ms)" "ERROR"
            Write-Log $errorMsg "ERROR"
            Write-Log "========================================" "INFO"
            Write-TestResult $fullTestName $false $duration $output $errorMsg
            return $false
        }
    } catch {
        $duration = ([DateTime]::Now - $testStartTime).TotalMilliseconds
        $errorMsg = "Exception: $_"
        Write-Log "TEST COMPLETE: FAIL $fullTestName (${duration}ms)" "ERROR"
        Write-Log $errorMsg "ERROR"
        Write-Log "========================================" "INFO"
        Write-TestResult $fullTestName $false $duration "" $errorMsg
        return $false
    }
}

function Test-NestedFieldFlexible {
    param(
        [Parameter(Mandatory = $true)] $jsonResponse,
        [Parameter(Mandatory = $true)] [string] $path
    )

    function Convert-ToCamelCase([string]$s) {
        # converts foo_bar_baz -> fooBarBaz
        if ([string]::IsNullOrEmpty($s)) { return $s }
        $sb = New-Object System.Text.StringBuilder
        $upperNext = $false
        foreach ($ch in $s.ToCharArray()) {
            if ([string]$ch -eq "_") {
                $upperNext = $true
                continue
            }
            if ($upperNext) {
                [void]$sb.Append(([string]$ch).ToUpper())
                $upperNext = $false
            } else {
                [void]$sb.Append($ch)
            }
        }
        return $sb.ToString()
    }

    # Only camelCase is expected in responses. If a caller provides snake_case,
    # convert to camelCase and check only that.
    $camelCaseParts = @()
    foreach ($seg in ($path -split '\.')) {
        $camelCaseParts += (Convert-ToCamelCase $seg)
    }
    $camelCasePath = $camelCaseParts -join '.'

    $candidates = if ($path -match "_") { @($camelCasePath) } else { @($path) }

    foreach ($candidate in $candidates) {
        $parts = $candidate -split '\.'
        $current = $jsonResponse
        $found = $true

        Write-Log "    → Checking nested path: $candidate" "DEBUG"

        foreach ($part in $parts) {
            if ($current -is [System.Management.Automation.PSCustomObject]) {
                $next = $current.$part
                Write-Log "      → Part '$part': $(if ($next -ne $null) { 'found' } else { 'NOT FOUND' })" $(if ($next -ne $null) { "DEBUG" } else { "WARN" })
                $current = $next
                if ($null -eq $current) {
                    $found = $false
                    break
                }
            } else {
                Write-Log "      → Part '$part': parent is not an object (type: $($current.GetType().Name))" "WARN"
                $found = $false
                break
            }
        }

        if ($found) {
            return [PSCustomObject]@{ Success = $true; MatchedPath = $candidate }
        }
    }

    return [PSCustomObject]@{ Success = $false; MatchedPath = $null }
}

function Stop-AllPortForwards($jobs) {
    Write-Log "Stopping port-forwards..." "INFO"
    $jobs | Stop-Job -ErrorAction SilentlyContinue
    $jobs | Remove-Job -ErrorAction SilentlyContinue
    Get-Process | Where-Object { $_.ProcessName -eq "kubectl" } | Stop-Process -Force -ErrorAction SilentlyContinue
    Write-Log "All port-forwards stopped" "SUCCESS"
}

# ============================================================================
# MAIN SCRIPT
# ============================================================================

Write-Log "========================================" "INFO"
Write-Log "gRPC Test Automation Starting" "INFO"
Write-Log "Log file: $Global:LogFile" "INFO"
Write-Log "JUnit report: $Global:JUnitFile" "INFO"
Write-Log "========================================" "INFO"

# Get grpcurl path
$Global:GrpcurlPath = (Get-Command grpcurl -ErrorAction SilentlyContinue).Source
if (!$Global:GrpcurlPath) {
    Write-Log "grpcurl not found in PATH" "ERROR"
    Export-JUnitReport
    throw "grpcurl not found in PATH"
}
Write-Log "grpcurl path: $Global:GrpcurlPath" "SUCCESS"

# Проверка зависимостей
Write-Log "Checking dependencies..." "INFO"
if (!(Get-Command kubectl -ErrorAction SilentlyContinue)) {
    throw "kubectl not found in PATH"
}
Write-Log "Dependencies OK" "SUCCESS"

# Получаем pod имена
Write-Log "Getting pod names..." "INFO"
$servicePods = @{}
foreach ($svc in $services.GetEnumerator()) {
    $pod = Get-PodName $svc.Value.namespace $svc.Value.podName $svc.Value.podSelector
    if (!$pod) {
        Write-Log "Pod not found for $($svc.Key). namespace='$($svc.Value.namespace)' podName='$($svc.Value.podName)' podSelector='$($svc.Value.podSelector)'" "ERROR"
        Show-AvailablePods $svc.Value.namespace
        continue
    }
    $servicePods[$svc.Key] = $pod
    Write-Log "$($svc.Key): $pod" "SUCCESS"
    Write-Success "$($svc.Key): $pod"
}

if ($servicePods.Count -eq 0) {
    throw "No pods found for any service!"
}

# Запускаем port-forward
Write-Header "Starting port-forwards..."
$portForwardJobs = @()
foreach ($svc in $servicePods.GetEnumerator()) {
    $config = $services[$svc.Key]
    Write-Info "Starting port-forward for $($svc.Key): localhost:$($config.port) -> pod:$($config.servicePort)"

    $job = Start-PortForward $config.namespace $svc.Value $config.port $config.servicePort
    $portForwardJobs += [PSCustomObject]@{
        Service = $svc.Key
        Job = $job
        Port = $config.port
    }
    Start-Sleep -Milliseconds 500
}

# Ждём открытия портов
Write-Header "Waiting for ports to open..."
$portsReady = @()
foreach ($pf in $portForwardJobs) {
    Write-Info "Checking port $($pf.Port) for $($pf.Service)..."
    if (Test-PortOpen $pf.Port 30) {
        Write-Success "Port $($pf.Port) for $($pf.Service) is open"
        $portsReady += $pf.Service
    } else {
        Write-Error "Port $($pf.Port) for $($pf.Service) did not open in time"
    }
}

if ($portsReady.Count -eq 0) {
    Stop-AllPortForwards $portForwardJobs.Job
    throw "No ports available for testing!"
}

# Выполняем тесты
Write-Header "Running gRPC tests..."
$results = @{
    Passed = 0
    Failed = 0
    Skipped = 0
}

foreach ($svcName in $portsReady) {
    $config = $services[$svcName]
    Write-Host "`n--- Testing service: $svcName ---" -ForegroundColor Magenta

    foreach ($test in $config.tests) {
        if ($test.skip) {
            Write-Info "SKIP: $($test.name) (marked as skippable)"
            $results.Skipped++
            continue
        }

        $testProto = if ($test.proto) { $test.proto } else { $config.proto }
        $testImportPath = if ($test.importPath) { $test.importPath } else { $config.importPath }

        $success = Invoke-Grpcurl $config.port $test.method $test.data $svcName $test.name $test.headers $test.validate $testProto $testImportPath
        if ($success) {
            $results.Passed++
        } else {
            $results.Failed++
        }

        Start-Sleep -Milliseconds 200
    }
}

# Итоги
Write-Header "Test Results Summary"
Write-Success "Passed: $($results.Passed)"
if ($results.Failed -gt 0) {
    Write-Error "Failed: $($results.Failed)"
}
if ($results.Skipped -gt 0) {
    Write-Info "Skipped: $($results.Skipped)"
}

# FAILED TESTS SUMMARY
$failedTests = $Global:TestResults | Where-Object { -not $_.Passed }
if ($failedTests.Count -gt 0) {
    Write-Header "❌ FAILED TESTS DETAILS"
    foreach ($test in $failedTests) {
        Write-Error "$($test.Name)"
        if ($test.Error) {
            Write-Host "   Error: $($test.Error)" -ForegroundColor Red
        }
        Write-Host ""
    }
}

# Остановка port-forward
Stop-AllPortForwards $portForwardJobs.Job

# Exit code для CI - если есть фейлы, возвращаем 1
if ($results.Failed -gt 0) {
    Write-Host "`n❌ TEST SUITE FAILED" -ForegroundColor Red
    exit 1
} else {
    Write-Host "`n✅ TEST SUITE PASSED" -ForegroundColor Green
}

Write-Header "Done!"
