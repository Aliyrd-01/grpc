# gRPC Test Automation

Автоматизированный запуск smoke-тестов gRPC сервисов через PowerShell + `kubectl` + `grpcurl`.

## Test Automation

Коротко об экосистеме тестирования и что тут поддерживается:

- **API test automation**: REST — при помощи Python (`requests`, `pytest`) ; gRPC — в этой папке реализованы PowerShell-скрипты, которые используют `grpcurl` для вызовов и валидации (`grpc-test-automation.ps1`, `run-tests.ps1`).
- **UI test automation**: Playwright (JavaScript / TypeScript).
- **CI**: запуск автоматических тестов через GitLab CI (`gitlab-ci.yml`).
- **Поддержка и улучшение**: сопровождение существующих автотестов, добавление новых кейсов и рефакторинг.
- **Генераторы тестовых данных и фикстуры**: написание утилит для генерации входных данных и фикстур.
- **Интеграция с багтрекерами**: автоматическая привязка/создание тикетов при падениях (например, интеграция с Jira).
- **Отчётность и анализ**: экспорт результатов в JUnit/XML (`test-results.xml`) и агрегирование логов для последующего анализа.

Также в репозитории есть Postman-коллекция: `lunu-grpc-dev.postman_collection.json` (полезна для ручной отладки gRPC/HTTP-конвертеров).

## Быстрый старт

```powershell
cd postman/grpc
.\run-tests.ps1
```

## Что умеет локальный запуск

`run-tests.ps1` теперь умеет искать kubeconfig в нескольких вариантах:

- путь из `-KubeconfigPath`
- путь или список путей из переменной `KUBECONFIG`
- файл `%USERPROFILE%\.kube\config`
- папку `%USERPROFILE%\.kube` и все `config`, `*.yaml`, `*.yml` внутри неё

Это полезно, если kubeconfig больше не лежит строго в `C:\Users\<user>\.kube\config`, а хранится как набор файлов.

## Локальный запуск

Обычный запуск:

```powershell
cd postman/grpc
.\run-tests.ps1
```

Если хочешь указать конкретный файл:

```powershell
.\run-tests.ps1 -KubeconfigPath "C:\Users\You\.kube\config"
```

Если теперь у тебя kubeconfig лежит папкой:

```powershell
.\run-tests.ps1 -KubeconfigPath "C:\Users\You\.kube"
```

Если используется несколько kubeconfig-файлов через `KUBECONFIG`:

```powershell
$env:KUBECONFIG = "C:\Users\You\.kube\config;C:\Users\You\.kube\dev.yaml"
.\run-tests.ps1
```

При необходимости можно выбрать context:

```powershell
.\run-tests.ps1 -KubeContext "your-context-name"
```

## Docker

Вариант с передачей kubeconfig как base64:

```powershell
$env:KUBECONFIG_DATA = [Convert]::ToBase64String(
    [IO.File]::ReadAllBytes("C:\Users\You\.kube\config")
)
docker-compose up --build
```

Если у тебя kubeconfig теперь не один файл, сначала собери/экспортируй итоговый рабочий config в один файл, и уже его кодируй в base64.

## GitLab CI

Pipeline ожидает kubeconfig в переменной:

- `KUBECONFIG_B64`

Также оставлен fallback на:

- `KUBECONFIG_DATA`

Обе переменные должны содержать base64 от актуального kubeconfig-файла.

### Что нужно перезалить в GitLab после смены kubeconfig

Если у вас поменялся config в `C:\Users\valen\.kube`, нужно:

1. Взять актуальный рабочий kubeconfig, с которым локально проходит `kubectl cluster-info`.
2. Если конфигов несколько, сначала собрать один итоговый файл.
3. Перекодировать его в base64.
4. Обновить GitLab CI/CD variable `KUBECONFIG_B64`.
5. Если у вас исторически используется `KUBECONFIG_DATA`, обновить и её тоже или оставить только `KUBECONFIG_B64`.
6. Если изменился context name, обновить переменную `KUBE_CONTEXT`.

### Как подготовить base64 для GitLab

Один файл:

```powershell
[Convert]::ToBase64String(
    [IO.File]::ReadAllBytes("C:\Users\valen\.kube\config")
)
```

Если теперь kubeconfig лежит не в `config`, а в другом файле:

```powershell
[Convert]::ToBase64String(
    [IO.File]::ReadAllBytes("C:\Users\valen\.kube\dev.yaml")
)
```

После этого значение нужно вставить в:

- GitLab
- `Project`
- `Settings`
- `CI/CD`
- `Variables`
- `KUBECONFIG_B64`

## Требования

- PowerShell 7+
- доступ к Kubernetes cluster
- рабочий kubeconfig

`run-tests.ps1` сам скачивает `kubectl` и `grpcurl`.

## Диагностика

Если локально падает kubeconfig:

```powershell
kubectl cluster-info
kubectl config get-contexts
kubectl config current-context
```

Если в GitLab pipeline падает на шаге decode kubeconfig, почти всегда причина одна из этих:

- переменная `KUBECONFIG_B64` пустая
- в variable загружен старый kubeconfig
- в variable загружен base64 не от того файла
- в новом kubeconfig отсутствует нужный context/cluster/user

## Основные файлы

- `grpc-test-automation.ps1` - основной test runner
- `run-tests.ps1` - локальный Windows launcher
- `gitlab-ci.yml` - конфиг GitLab CI
- `docker-compose.yml` - локальный docker запуск
- `Dockerfile` - docker image для запуска тестов
