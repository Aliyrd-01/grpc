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

# Get grpcurl path once at startup (scoop shims need full path)
$Global:GrpcurlPath = (Get-Command grpcurl -ErrorAction SilentlyContinue).Source
if (!$Global:GrpcurlPath) {
    throw "grpcurl not found in PATH"
}

$Global:InvoiceId = $null
$Global:OrderId = $null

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
                skip = $true  # Требует email-sender, может упасть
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
        kubectl -n $ns port-forward $p ${lp}:$rp 2>&1
    } -ArgumentList $namespace, $pod, $localPort, $remotePort
    return $job
}

function Test-PortOpen($port, $timeoutSec = 30) {
    $start = Get-Date
    while (((Get-Date).Subtract($start)).TotalSeconds -lt $timeoutSec) {
        try {
            $isOpen = Test-NetConnection -ComputerName localhost -Port $port -InformationLevel Quiet -WarningAction SilentlyContinue
            if ($isOpen) {
                return $true
            }
        } catch {}
        Start-Sleep -Milliseconds 500
    }
    return $false
}

function Invoke-Grpcurl($port, $method, $data, $serviceName, $testName) {
    Write-Info "Testing: $serviceName / $testName"
    Write-Host "  Method: $method"
    Write-Host "  Port: localhost:$port"

    if (!$Global:GrpcurlPath -or !(Test-Path $Global:GrpcurlPath)) {
        Write-Error "grpcurl path not available"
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
        $target = "localhost:$port"

        if ($serviceName -eq "email-sender" -and $method -match "EmailService\.Send$") {
            Write-Host "  Payload: $jsonPayload" -ForegroundColor DarkGray
        }

        $grpcArgs = @(
            "-plaintext",
            "-emit-defaults",
            "-d",
            $jsonPayload,
            $target,
            $method
        )

        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $Global:GrpcurlPath
        $psi.Arguments = ($grpcArgs | ForEach-Object { Escape-WindowsProcessArg $_ }) -join ' '
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true

        $proc = [System.Diagnostics.Process]::Start($psi)
        $stdout = $proc.StandardOutput.ReadToEnd()
        $stderr = $proc.StandardError.ReadToEnd()
        $proc.WaitForExit()

        $output = ($stdout + $stderr).Trim()
        $exitCode = $proc.ExitCode

        if ($exitCode -eq 0) {
            Write-Success "$serviceName / $testName"
            Write-Host "  Response: $output" -ForegroundColor Gray
            return $true
        }

        Write-Error "$serviceName / $testName - Exit code: $exitCode"
        Write-Host "  Output: $output" -ForegroundColor Gray
        return $false
    } catch {
        Write-Error "$serviceName / $testName - Exception: $_"
        return $false
    }
}

function Stop-AllPortForwards($jobs) {
    Write-Host "`nStopping port-forwards..." -ForegroundColor Yellow
    $jobs | Stop-Job -ErrorAction SilentlyContinue
    $jobs | Remove-Job -ErrorAction SilentlyContinue

    # Дополнительно убиваем процессы kubectl port-forward
    Get-Process | Where-Object { $_.ProcessName -eq "kubectl" } | Stop-Process -Force -ErrorAction SilentlyContinue
    Write-Success "All port-forwards stopped"
}

# ============================================================================
# ОСНОВНОЙ СКРИПТ
# ============================================================================

Write-Header "gRPC Test Automation"

# Проверка зависимостей
Write-Info "Checking dependencies..."
if (!(Get-Command kubectl -ErrorAction SilentlyContinue)) {
    throw "kubectl not found in PATH"
}
if (!(Get-Command grpcurl -ErrorAction SilentlyContinue)) {
    throw "grpcurl not found in PATH"
}
Write-Success "Dependencies OK"

# Получаем pod имена
Write-Header "Getting pod names..."
$servicePods = @{}
foreach ($svc in $services.GetEnumerator()) {
    $pod = Get-PodName $svc.Value.namespace $svc.Value.podName $svc.Value.podSelector
    if (!$pod) {
        Write-Error "Pod not found for $($svc.Key). namespace='$($svc.Value.namespace)' podName='$($svc.Value.podName)' podSelector='$($svc.Value.podSelector)'"
        Show-AvailablePods $svc.Value.namespace
        continue
    }
    $servicePods[$svc.Key] = $pod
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

        $success = Invoke-Grpcurl $config.port $test.method $test.data $svcName $test.name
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

# Остановка port-forward
Stop-AllPortForwards $portForwardJobs.Job

Write-Header "Done!"
