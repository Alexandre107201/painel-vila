param([switch]$Install,[switch]$Test,[switch]$Watch)
$ErrorActionPreference = 'Stop'
$root = 'C:\Users\CAMERA\VilaHands'
$main = 'Vila-Hands-CMV'
$name = 'Vila-Hands-CMV-Fiscal'
$target = Join-Path $root 'fiscal-cmv.ps1'
$log = Join-Path $root 'fiscal-cmv.log'
$stateFile = Join-Path $root 'fiscal-cmv-state.json'
if ($env:COMPUTERNAME -ne 'CAMERA-PC' -or $env:USERNAME -ne 'CAMERA') { throw 'Execute no CAMERA-PC como CAMERA.' }
function Log([string]$msg) {
    if ((Test-Path $log) -and (Get-Item $log).Length -gt 1MB) { Move-Item $log "$log.1" -Force }
    Add-Content -LiteralPath $log -Value ((Get-Date -Format o) + ' | ' + $msg) -Encoding UTF8
    Write-Host $msg
}
function Read-Cmv {
    $month = (Get-Date).ToString('yyyy-MM-01')
    $data = Invoke-RestMethod -Method Post -Uri 'https://bbhtrxuaumhpqtbcgewc.supabase.co/rest/v1/rpc/hands_cmv_month_v1' -Headers @{apikey='sb_publishable_VO0CBuxqDHhk3n5IwcFjBA_cDwfq0JK'} -ContentType 'application/json' -Body (@{p_competence=$month} | ConvertTo-Json -Compress) -TimeoutSec 20
    if ($null -eq $data -or $data -eq '') { return @{ key="$month|SEM_CAPTURA"; age=[double]::PositiveInfinity; description='Sem captura do mes atual' } }
    if ($data.competence -ne $month -or $data.operation -ne 'Vila Fit / Vila Gourmet' -or $null -eq $data.captured_at) { throw 'Resposta CMV inesperada.' }
    $at = [DateTimeOffset]::Parse([string]$data.captured_at)
    $age = ([DateTimeOffset]::UtcNow - $at.ToUniversalTime()).TotalMinutes
    if ($age -lt -1) { throw 'Horario da captura no futuro; confira o relogio.' }
    return @{ key="$month|$($at.ToUniversalTime().ToString('o'))"; age=$age; description=('CMV {0}% | atraso {1:N1} min' -f $data.cmv_percent,$age) }
}
function Watch-Cmv([bool]$simulate) {
    $reading = Read-Cmv
    if ($simulate) { Log "TESTE SOMENTE LEITURA | $($reading.description) | regra: disparar se atraso >=75 min, maximo 3 tentativas por captura; nenhuma tarefa iniciada"; return }
    if ($reading.age -lt 75) {
        if (Test-Path $stateFile) { Remove-Item -LiteralPath $stateFile -Force }
        Log "OK | $($reading.description)"
        return
    }
    $task = Get-ScheduledTask -TaskName $main
    if ($task.State -eq 'Running') { Log 'ATRASADO | robo principal em execucao; sem concorrencia'; return }
    if ($task.State -eq 'Disabled') { Log 'ALERTA | tarefa principal desativada; nenhuma alteracao automatica'; return }
    $attempts = 0
    if (Test-Path $stateFile) {
        $previous = Get-Content -LiteralPath $stateFile -Raw | ConvertFrom-Json
        if ($previous.key -eq $reading.key) {
            $attempts = [int]$previous.attempts
            if ($attempts -ge 3 -and $previous.last_attempt) {
                $last = [DateTimeOffset]::Parse([string]$previous.last_attempt)
                if (([DateTimeOffset]::UtcNow - $last).TotalMinutes -ge 120) {
                    $attempts = 0
                    Log 'RECUPERACAO | novo ciclo apos intervalo de seguranca'
                }
            } elseif ($attempts -ge 3) {
                # Legacy state: start a cooldown instead of remaining blocked forever.
                @{key=$reading.key;attempts=$attempts;last_attempt=[DateTimeOffset]::UtcNow.ToString('o')} | ConvertTo-Json -Compress | Set-Content -LiteralPath $stateFile -Encoding UTF8
            }
        }
    }
    if ($attempts -ge 3) { Log "ALERTA | tres tentativas sem nova captura; novo ciclo apos 120 min | $($reading.description)"; return }
    $attempts++
    @{key=$reading.key;attempts=$attempts;last_attempt=[DateTimeOffset]::UtcNow.ToString('o')} | ConvertTo-Json -Compress | Set-Content -LiteralPath $stateFile -Encoding UTF8
    Start-ScheduledTask -TaskName $main
    Log "RECUPERACAO SOLICITADA $attempts/3 | $($reading.description)"
}
if ($Install) {
    if (Get-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue) { throw 'Fiscal ja existe. Nenhuma tarefa foi substituida.' }
    $null = Get-ScheduledTask -TaskName $main
    Watch-Cmv $true
    $account = [Security.Principal.WindowsIdentity]::GetCurrent().Name
    $cred = Get-Credential -UserName $account -Message 'Senha da conta Windows CAMERA (nao use PIN, nem senha Hands).'
    if (!$cred -or $cred.UserName -ne $account) { throw 'Use a mesma conta Windows.' }
    if ($PSCommandPath -ne $target) { Copy-Item -LiteralPath $PSCommandPath -Destination $target -Force }
    $action = New-ScheduledTaskAction -Execute (Join-Path $PSHOME 'powershell.exe') -Argument ('-NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File "' + $target + '" -Watch') -WorkingDirectory $root
    $repeat = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Minutes 15) -RepetitionDuration (New-TimeSpan -Days 3650)
    $boot = New-ScheduledTaskTrigger -AtStartup
    $settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes 3) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
    try {
        Register-ScheduledTask -TaskName $name -Action $action -Trigger @($repeat,$boot) -Settings $settings -User $account -Password $cred.GetNetworkCredential().Password -RunLevel Limited -Description 'Verifica CMV a cada 15 min e solicita ate 3 recuperacoes por atraso de 75 min.' | Out-Null
    } finally { $cred = $null }
    Start-ScheduledTask -TaskName $name
    Write-Host 'FISCAL INSTALADO | tarefa principal preservada'
    Get-ScheduledTaskInfo -TaskName $name | Select-Object LastRunTime,NextRunTime,LastTaskResult
} elseif ($Test) {
    Watch-Cmv $true
} elseif ($Watch) {
    try { Watch-Cmv $false } catch { Log ('ERRO DO FISCAL | ' + $_.Exception.GetType().Name); exit 1 }
} else { throw 'Informe -Install, -Test ou -Watch.' }
