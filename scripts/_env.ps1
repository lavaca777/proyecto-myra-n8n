# =====================================================================
# Utilidades compartidas por los scripts de PowerShell.
# Se importa con:  . "$PSScriptRoot\_env.ps1"
# =====================================================================

function Get-ProjectRoot {
    return (Split-Path -Parent $PSScriptRoot)
}

function Import-DotEnv {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path
    )

    if (-not (Test-Path $Path)) {
        throw "No existe $Path. Copia .env.example a .env y completa los valores."
    }

    Get-Content -Path $Path | ForEach-Object {
        $line = $_.Trim()
        if ($line -eq '' -or $line.StartsWith('#')) { return }
        $idx = $line.IndexOf('=')
        if ($idx -lt 1) { return }
        $name = $line.Substring(0, $idx).Trim()
        $value = $line.Substring($idx + 1).Trim().Trim('"').Trim("'")
        [Environment]::SetEnvironmentVariable($name, $value, 'Process')
    }
}

function Assert-Docker {
    $oldPreference = $ErrorActionPreference
    $ErrorActionPreference = 'SilentlyContinue'
    docker info *> $null
    $dockerExitCode = $LASTEXITCODE
    $ErrorActionPreference = $oldPreference

    if ($dockerExitCode -ne 0) {
        throw 'Docker Desktop no esta corriendo o no responde. Abrelo y vuelve a intentar.'
    }
}

function Test-ContainerRunning {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Name
    )

    $names = docker ps --format '{{.Names}}' 2>$null
    return ($names -contains $Name)
}

function Ensure-PgVolume {
    $oldPreference = $ErrorActionPreference
    $ErrorActionPreference = 'SilentlyContinue'
    # "docker volume create" es idempotente: si ya existe, no falla.
    docker volume create myra_db_pg_data *> $null
    $dockerExitCode = $LASTEXITCODE
    $ErrorActionPreference = $oldPreference

    if ($dockerExitCode -ne 0) {
        throw 'No se pudo crear el volumen myra_db_pg_data. Revisa Docker Desktop.'
    }
}

function Wait-PostgresHealthy {
    param(
        [int]$TimeoutSeconds = 30
    )

    for ($i = 0; $i -lt $TimeoutSeconds; $i++) {
        $status = docker inspect --format '{{.State.Health.Status}}' myra-postgres 2>$null
        if ($status -eq 'healthy') { return $true }
        Start-Sleep -Seconds 1
    }
    return $false
}

function Wait-N8nHealthy {
    param(
        [int]$TimeoutSeconds = 60
    )

    for ($i = 0; $i -lt $TimeoutSeconds; $i++) {
        $status = docker inspect --format '{{.State.Health.Status}}' myra-n8n 2>$null
        if ($status -eq 'healthy') { return $true }
        Start-Sleep -Seconds 1
    }
    return $false
}

function Stop-LegacyContainers {
    $oldContainers = @('myra_db-postgres-1', 'myra_db-n8n-1', 'n8n_local_myra')
    foreach ($name in $oldContainers) {
        if (Test-ContainerRunning -Name $name) {
            Write-Host "Deteniendo contenedor anterior: $name" -ForegroundColor Yellow
            docker stop $name | Out-Null
        }
    }
}

function Start-CloudflareTunnel {
    param(
        [Parameter(Mandatory = $true)][string]$LogPath,
        [int]$TimeoutSeconds = 30,
        [int]$MaxAttempts = 5,
        [int]$InitialDelaySeconds = 20
    )

    if (-not (Get-Command cloudflared -ErrorAction SilentlyContinue)) {
        throw 'No se encontro cloudflared en el PATH. Instalalo o agregalo al PATH.'
    }

    for ($attempt = 1; $attempt -le $MaxAttempts; $attempt++) {
        if ($attempt -gt 1) {
            $delay = [int][Math]::Min($InitialDelaySeconds * [Math]::Pow(2, $attempt - 2), 90)
            Write-Host "Cloudflare rechazo el tunel (429). Reintento $attempt/$MaxAttempts en $delay s..." -ForegroundColor Yellow
            Start-Sleep -Seconds $delay
        }

        try {
            return Start-CloudflareTunnelOnce -LogPath $LogPath -TimeoutSeconds $TimeoutSeconds
        } catch {
            $logContent = if (Test-Path $LogPath) {
                Get-Content $LogPath -Raw -ErrorAction SilentlyContinue
            } else {
                ''
            }

            $isRateLimit = $logContent -match '429|Tunnelstore request failed|Too Many Requests'
            if (-not $isRateLimit) { throw }

            if ($attempt -eq $MaxAttempts) {
                throw "Cloudflare sigue rechazando el tunel rapido (429) tras $MaxAttempts intentos. Usa un tunel nombrado/ngrok o intenta mas tarde. Detalle: $($_.Exception.Message)"
            }
        }
    }
}

function Start-CloudflareTunnelOnce {
    param(
        [Parameter(Mandatory = $true)][string]$LogPath,
        [int]$TimeoutSeconds = 30
    )

    if (Test-Path $LogPath) { Remove-Item $LogPath -Force }

    $process = Start-Process -FilePath 'cloudflared' `
        -ArgumentList 'tunnel', '--url', 'http://localhost:5678' `
        -RedirectStandardError $LogPath `
        -NoNewWindow -PassThru

    $url = $null
    $timeout = $TimeoutSeconds

    while ($timeout -gt 0 -and [string]::IsNullOrEmpty($url)) {
        if ($process.HasExited) {
            throw "cloudflared termino inesperadamente (codigo $($process.ExitCode)). Revisa $LogPath."
        }
        Start-Sleep -Seconds 1
        $timeout--
        if (Test-Path $LogPath) {
            $content = Get-Content $LogPath -Raw
            if ($content -match 'https://[a-zA-Z0-9-]+\.trycloudflare\.com') {
                $url = $Matches[0]
            }
        }
    }

    if ([string]::IsNullOrEmpty($url)) {
        Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue
        throw 'No se pudo obtener la URL de Cloudflare. Revisa cloudflared.log.'
    }

    return [pscustomobject]@{
        Process = $process
        Url     = $url
        LogPath = $LogPath
    }
}

function Set-WebhookUrl {
    param(
        [Parameter(Mandatory = $true)][string]$EnvPath,
        [Parameter(Mandatory = $true)][string]$Url
    )

    $urlWithSlash = if ($Url.EndsWith('/')) { $Url } else { "$Url/" }

    $content = Get-Content -Path $EnvPath -Raw
    if ($content -match '(?m)^WEBHOOK_URL=') {
        $content = $content -replace '(?m)^WEBHOOK_URL=.*$', "WEBHOOK_URL=$urlWithSlash"
    } else {
        $content = $content.TrimEnd() + "`nWEBHOOK_URL=$urlWithSlash`n"
    }
    Write-Utf8NoBom -Path $EnvPath -Content $content

    # CRITICO: Docker Compose prioriza las variables del proceso sobre el .env.
    # Si no actualizamos $env:WEBHOOK_URL, el contenedor queda con la URL vieja
    # (por ejemplo, http://localhost:5678/) aunque el .env ya tenga el tunel.
    $env:WEBHOOK_URL = $urlWithSlash
    [Environment]::SetEnvironmentVariable('WEBHOOK_URL', $urlWithSlash, 'Process')

    return $urlWithSlash
}

function Get-TelegramTriggerInfo {
    param(
        [Parameter(Mandatory = $true)][string]$DatabasePath
    )

    if (-not (Get-Command node -ErrorAction SilentlyContinue)) {
        throw 'No se encontro Node.js en el PATH; se necesita para leer el ID del trigger de Telegram.'
    }

    $js = @'
const { DatabaseSync } = require("node:sqlite");
const db = new DatabaseSync(process.env.MYRA_DB_PATH, { readOnly: true });
const rows = db.prepare("select id,nodes from workflow_entity where active=1 and name like '%Telegram Router%'").all();
if (rows.length === 0) { console.error("NO_WORKFLOW"); process.exit(2); }
const wf = rows[0];
const trigger = JSON.parse(wf.nodes).find((n) => n.type === "n8n-nodes-base.telegramTrigger");
if (!trigger) { console.error("NO_TRIGGER"); process.exit(3); }
console.log(JSON.stringify({ workflowId: wf.id, nodeId: trigger.id, webhookId: trigger.webhookId }));
'@

    $previousDbPath = $env:MYRA_DB_PATH
    $env:MYRA_DB_PATH = $DatabasePath
    try {
        $output = $js | node - 2>$null | Select-Object -Last 1
    }
    finally {
        $env:MYRA_DB_PATH = $previousDbPath
    }

    if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($output)) {
        throw 'No se pudo leer el workflow de Telegram desde la base de n8n.'
    }

    return $output | ConvertFrom-Json
}

function Set-TelegramWebhook {
    param(
        [Parameter(Mandatory = $true)][string]$WebhookUrl,
        [string]$BotToken = $env:TELEGRAM_BOT_TOKEN,
        [string]$DatabasePath
    )

    if ([string]::IsNullOrWhiteSpace($BotToken)) {
        Write-Warning 'TELEGRAM_BOT_TOKEN no esta definido en .env; no se actualiza el webhook de Telegram.'
        return $false
    }

    $baseUrl = $WebhookUrl.TrimEnd('/')
    if (-not $baseUrl.StartsWith('https://')) {
        Write-Warning "WEBHOOK_URL no es una URL publica HTTPS ($baseUrl); no se actualiza el webhook de Telegram."
        return $false
    }

    if ([string]::IsNullOrWhiteSpace($DatabasePath)) {
        $DatabasePath = Join-Path (Get-ProjectRoot) 'n8n/data/database.sqlite'
    }
    if (-not (Test-Path $DatabasePath)) {
        Write-Warning "No existe la base de n8n en $DatabasePath; no se actualiza el webhook de Telegram."
        return $false
    }

    try {
        $trigger = Get-TelegramTriggerInfo -DatabasePath $DatabasePath
    } catch {
        Write-Warning "No se pudo obtener el trigger de Telegram: $($_.Exception.Message)"
        return $false
    }

    $webhookPath = "$($trigger.webhookId)/webhook"
    $secret = "$($trigger.workflowId)_$($trigger.nodeId)" -replace '[^a-zA-Z0-9_\-]', ''
    $body = @{
        url                 = "$baseUrl/webhook/$webhookPath"
        allowed_updates     = @('message', 'callback_query')
        secret_token        = $secret
        drop_pending_updates = $false
    } | ConvertTo-Json -Depth 4

    try {
        $response = Invoke-RestMethod `
            -Uri "https://api.telegram.org/bot$BotToken/setWebhook" `
            -Method Post -Body $body -ContentType 'application/json'

        if ($response.ok) {
            Write-Host "Webhook de Telegram actualizado: $baseUrl/webhook/$webhookPath" -ForegroundColor Green
            return $true
        }

        Write-Warning "Telegram rechazo el webhook: $($response.description)"
        return $false
    } catch {
        Write-Warning "No se pudo actualizar el webhook de Telegram: $($_.Exception.Message)"
        return $false
    }
}

function Write-Utf8NoBom {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string]$Content
    )

    $encoding = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($Path, $Content, $encoding)
}
