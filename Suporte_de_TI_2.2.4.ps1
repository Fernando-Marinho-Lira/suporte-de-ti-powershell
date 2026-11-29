#Requires -Version 5.1
<#
    SUPORTE DE TI v2.2.4 - Central de diagnóstico, manutenção e suporte
    - Diagnóstico completo com relatório HTML (para anexar em chamados)
    - Limpeza de todos os perfis de usuário, otimização para trabalho, rede, atualizações, reparo
    - Toda alteração de registro tem backup e pode ser desfeita (opção 10)

    Uso:
      Interativo  : INICIAR_EMPRESA.bat
      Automático  : MANUTENCAO_AUTOMATICA.bat  (limpeza segura + relatório, sem perguntas)
      Parâmetros  : -Automatico  -PastaRelatorio "\\servidor\ti\relatorios"
#>
param(
    [switch]$Automatico,
    [string]$PastaRelatorio
)

# ---------- Autoelevação para Administrador ----------
$principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    $argumentos = "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`""
    if ($Automatico) { $argumentos += ' -Automatico' }
    if ($PastaRelatorio) { $argumentos += " -PastaRelatorio `"$PastaRelatorio`"" }
    Start-Process powershell.exe -Verb RunAs -ArgumentList $argumentos
    exit
}

$ErrorActionPreference = 'Continue'
$Base       = Split-Path -Parent $PSCommandPath
$BackupDir  = Join-Path (Join-Path $Base 'backup_suporte_ti_v22') (Join-Path $env:COMPUTERNAME ([Security.Principal.WindowsIdentity]::GetCurrent().User.Value))
$LogDir     = Join-Path $Base 'logs'
if (-not $PastaRelatorio) { $PastaRelatorio = Join-Path $Base 'relatorios' }
$BackupFile = Join-Path $BackupDir 'registro.json'
New-Item -ItemType Directory -Force -Path $BackupDir, $LogDir, $PastaRelatorio | Out-Null
$LogFile = Join-Path $LogDir ("{0}_{1:yyyy-MM-dd_HH-mm}.txt" -f $env:COMPUTERNAME, (Get-Date))

function Log($msg, $cor = 'Gray') {
    if (-not $Automatico) { Write-Host $msg -ForegroundColor $cor }
    Add-Content -Path $LogFile -Value ("[{0:HH:mm:ss}] {1}" -f (Get-Date), $msg) -Encoding UTF8
}
function Titulo($t) { if (-not $Automatico) { Write-Host "" }; Log "=== $t ===" 'Cyan' }
function Pergunta($t, [bool]$padraoAutomatico = $false) {
    if ($Automatico) { return $padraoAutomatico }
    $r = Read-Host "$t (S/N)"; return ($r -match '^[sSyY]')
}
function Pausa { if (-not $Automatico) { Write-Host ""; Read-Host "Pressione ENTER para voltar ao menu" | Out-Null } }
function FormatTam([double]$b) {
    if ($b -ge 1GB) { return "{0:N2} GB" -f ($b / 1GB) }
    if ($b -ge 1MB) { return "{0:N1} MB" -f ($b / 1MB) }
    return "{0:N0} KB" -f ($b / 1KB)
}

# ---------- Registro com backup ----------
function Get-Backup {
    if (Test-Path $BackupFile) { return @(Get-Content $BackupFile -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop) }
    return @()
}
function Set-RegSeguro($Path, $Name, $Value, $Type = 'DWord') {
    $backup = @(Get-Backup)
    if (-not ($backup | Where-Object { $_.Path -eq $Path -and $_.Name -eq $Name })) {
        $existe = $false; $antigo = $null; $tipoAntigo = $null
        if (Test-Path $Path) {
            $item = Get-Item $Path
            if ($item.GetValueNames() -contains $Name) {
                $existe = $true; $antigo = $item.GetValue($Name); $tipoAntigo = $item.GetValueKind($Name).ToString()
            }
        }
        $backup += [pscustomobject]@{ Path = $Path; Name = $Name; Existed = $existe; Value = $antigo; Type = $tipoAntigo }
        ConvertTo-Json -InputObject $backup -Depth 4 | Set-Content $BackupFile -Encoding UTF8 -ErrorAction Stop
    }
    if (-not (Test-Path $Path)) { New-Item -Path $Path -Force | Out-Null }
    New-ItemProperty -Path $Path -Name $Name -Value $Value -PropertyType $Type -Force -ErrorAction Stop | Out-Null
    Log "  [reg] $Path\$Name = $Value" 'DarkGray'
}

function Novo-PontoRestauracao {
    Log "Criando ponto de restauração do sistema..." 'Yellow'
    Enable-ComputerRestore -Drive "$env:SystemDrive\"
    try {
        Checkpoint-Computer -Description "Suporte de TI" -RestorePointType MODIFY_SETTINGS -ErrorAction Stop
        Log "  Ponto de restauração criado." 'Green'
    } catch {
        Log "  Não foi possível criar agora (limite de 1 a cada 24h ou proteção desativada por política)." 'DarkYellow'
    }
}

# ---------- Status: ligado desde, último desligamento e memória RAM ----------
# Consultas opcionais: ausência de dados não equivale a defeito.
function Get-BatteryCapacity {
    try {
        $full = @(Get-CimInstance -Namespace root\wmi -ClassName BatteryFullChargedCapacity -ErrorAction Stop)
        $design = @(Get-CimInstance -Namespace root\wmi -ClassName BatteryStaticData -ErrorAction Stop)
        if ($full.Count -ne 1 -or $design.Count -ne 1 -or
            $full[0].InstanceName -ne $design[0].InstanceName -or
            $full[0].FullChargedCapacity -le 0 -or $design[0].DesignedCapacity -le 0) {
            Log '  [info] Capacidade da bateria indisponível ou não comparável.' 'DarkGray'
            return $null
        }
        return [pscustomobject]@{ Full = $full[0].FullChargedCapacity; Design = $design[0].DesignedCapacity }
    } catch {
        Log ("  [info] Capacidade da bateria indisponível: {0}" -f $_.Exception.Message) 'DarkGray'
        return $null
    }
}
function Get-OptionalRegProperties([string]$Path) {
    try {
        if (Test-Path -LiteralPath $Path -ErrorAction Stop) {
            return Get-ItemProperty -LiteralPath $Path -ErrorAction Stop
        }
    } catch {
        Log ("  [info] Consulta de registro indisponível ({0}): {1}" -f $Path, $_.Exception.Message) 'DarkGray'
    }
    return $null
}

function Get-FastStartupStatus {
    $path = 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power'
    $power = Get-ItemProperty $path -ErrorAction SilentlyContinue
    $hib = Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Power' -ErrorAction SilentlyContinue
    $policy = Get-ItemProperty 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\System' -ErrorAction SilentlyContinue
    if ($hib.HibernateEnabled -eq 0) { return 'Desativada (hibernação desligada)' }
    if ($policy.HiberbootEnabled -eq 1) { return 'Ativa por política (verificar GPO)' }
    if ($power.HiberbootEnabled -eq 0) { return 'Desativada (registro)' }
    if ($power.HiberbootEnabled -eq 1) { return 'Ativa (registro; disponibilidade depende da hibernação)' }
    return 'Indeterminada (consultar powercfg /a)'
}
function Desativar-FastStartup {
    $policy = Get-ItemProperty 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\System' -ErrorAction SilentlyContinue
    if ($policy.HiberbootEnabled -eq 1) { Log 'Política exige Inicialização Rápida; nenhuma alteração feita.' 'Yellow'; return }
    try {
        Set-RegSeguro 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power' 'HiberbootEnabled' 0
        Log ('Inicialização Rápida: ' + (Get-FastStartupStatus) + '. Hibernação preservada.') 'Green'
    } catch { Log "Falha ao alterar Inicialização Rápida: $_" 'Red' }
}

function Get-StatusPC {
    $os = Get-CimInstance Win32_OperatingSystem
    $uptime = (Get-Date) - $os.LastBootUpTime

    # Último desligamento: 1074 = desligar/reiniciar iniciado por usuário/programa, 6008 = inesperado, 6006 = normal
    $ultUsuario = Get-WinEvent -FilterHashtable @{ LogName = 'System'; Id = 1074 } -MaxEvents 1 -ErrorAction SilentlyContinue
    $ultInesp   = Get-WinEvent -FilterHashtable @{ LogName = 'System'; Id = 6008 } -MaxEvents 1 -ErrorAction SilentlyContinue
    $ultNormal  = Get-WinEvent -FilterHashtable @{ LogName = 'System'; Id = 6006 } -MaxEvents 1 -ErrorAction SilentlyContinue
    $desligamento = 'sem registro'; $inesperado = $false
    if ($ultInesp -and (-not $ultUsuario -or $ultInesp.TimeCreated -gt $ultUsuario.TimeCreated)) {
        $quando = ("{0} {1}" -f "$($ultInesp.Properties[1].Value)", "$($ultInesp.Properties[0].Value)") -replace '[^\d:/\.\- ]', ''
        $desligamento = "$($quando.Trim()) - INESPERADO (queda de energia, botão ou travamento)"
        $inesperado = $true
    } elseif ($ultUsuario) {
        $tipo = "$($ultUsuario.Properties[4].Value)".ToLower()
        $quem = "$($ultUsuario.Properties[6].Value)"
        $prog = (Split-Path -Leaf "$($ultUsuario.Properties[0].Value)") -replace '\s*\(.*$', ''
        $desligamento = "{0:dd/MM/yyyy HH:mm} - {1} por {2} ({3})" -f $ultUsuario.TimeCreated, $tipo, $quem, $prog
    } elseif ($ultNormal) {
        $desligamento = "{0:dd/MM/yyyy HH:mm} - desligamento normal" -f $ultNormal.TimeCreated
    }

    $ramTotal = $os.TotalVisibleMemorySize * 1KB
    $ramLivre = $os.FreePhysicalMemory * 1KB
    $pentes = @(Get-CimInstance Win32_PhysicalMemory)
    $velocidade = ($pentes | Measure-Object ConfiguredClockSpeed -Maximum).Maximum
    $slots = (Get-CimInstance Win32_PhysicalMemoryArray | Measure-Object MemoryDevices -Sum).Sum

    return [pscustomobject]@{
        LigadoDesde   = $os.LastBootUpTime
        Uptime        = $uptime
        Desligamento  = $desligamento
        Inesperado    = $inesperado
        FastStartup   = Get-FastStartupStatus
        RamTotal      = $ramTotal
        RamUsada      = $ramTotal - $ramLivre
        RamLivre      = $ramLivre
        RamPct        = ($ramTotal - $ramLivre) / $ramTotal * 100
        Pentes        = ("{0} pente(s): {1}{2}{3}" -f $pentes.Count,
                            (($pentes | ForEach-Object { FormatTam $_.Capacity }) -join ' + '),
                            $(if ($velocidade) { " a $velocidade MHz" } else { '' }),
                            $(if ($slots) { " ($slots slots na placa)" } else { '' }))
        UmPente       = ($pentes.Count -eq 1)
    }
}

function Barra([double]$pct, [int]$largura = 20) {
    $cheio = [math]::Round($pct / 100 * $largura)
    return ('█' * $cheio) + ('░' * ($largura - $cheio))
}

function Get-PerfisUsuarios {
    Get-ChildItem "$env:SystemDrive\Users" -Directory -Force -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -notin 'Public', 'Default', 'Default User', 'All Users', 'defaultuser0', 'Usuário Padrão', 'Usuário Público', 'Todos os Usuários' -and
            -not ($_.Attributes -band [IO.FileAttributes]::ReparsePoint) -and
            (Test-Path -LiteralPath (Join-Path $_.FullName 'AppData') -PathType Container) }
}

# =====================================================================
# 1. DIAGNÓSTICO + RELATÓRIO HTML
# =====================================================================
$Script:Relatorio = New-Object System.Collections.ArrayList
function Item($secao, $nome, $valor, $status = 'ok') {
    [void]$Script:Relatorio.Add([pscustomobject]@{ Secao = $secao; Nome = $nome; Valor = "$valor"; Status = $status })
    $cor = switch ($status) { 'erro' { 'Red' } 'aviso' { 'Yellow' } default { 'Gray' } }
    Log ("  {0,-34} {1}" -f $nome, $valor) $cor
}

function Diagnostico {
    $Script:Relatorio.Clear()
    Titulo "DIAGNÓSTICO DA ESTAÇÃO $env:COMPUTERNAME"
    $os  = Get-CimInstance Win32_OperatingSystem
    $cs  = Get-CimInstance Win32_ComputerSystem
    $bios = Get-CimInstance Win32_BIOS
    $cpu = Get-CimInstance Win32_Processor | Select-Object -First 1

    # --- Identificação
    $s = 'Identificação'
    Log "$s" 'White'
    Item $s 'Nome do computador' $env:COMPUTERNAME
    Item $s 'Domínio / grupo de trabalho' $cs.Domain
    Item $s 'Usuário logado' $cs.UserName
    Item $s 'Fabricante / modelo' ("{0} {1}" -f $cs.Manufacturer, $cs.Model)
    Item $s 'Número de série' $bios.SerialNumber
    Item $s 'Sistema' ("{0} (build {1})" -f $os.Caption, $os.BuildNumber)
    $st = Get-StatusPC
    Item $s 'Ligado desde (último boot)' ("{0:dd/MM/yyyy HH:mm} - há {1} dia(s) e {2} h" -f $st.LigadoDesde, $st.Uptime.Days, $st.Uptime.Hours) $(if ($st.Uptime.TotalDays -gt 7) { 'aviso' } else { 'ok' })
    Item $s 'Último desligamento' $st.Desligamento $(if ($st.Inesperado) { 'erro' } else { 'ok' })
    Item $s 'Inicialização Rápida' $st.FastStartup $(if ($st.FastStartup -like 'Ativa*') { 'aviso' } elseif ($st.FastStartup -like 'Desativada*') { 'ok' } else { 'info' })

    # --- Hardware
    $s = 'Hardware'
    Log "$s" 'White'
    Item $s 'Processador' ("{0} ({1} núcleos)" -f $cpu.Name.Trim(), $cpu.NumberOfCores)
    $cargaCpu = (Get-CimInstance Win32_Processor | Measure-Object LoadPercentage -Average).Average
    Item $s 'Uso de CPU agora' ("{0:N0}%" -f $cargaCpu) $(if ($cargaCpu -gt 85) { 'aviso' } else { 'ok' })
    $ramTotal = $os.TotalVisibleMemorySize * 1KB; $ramLivre = $os.FreePhysicalMemory * 1KB
    $usoRam = 100 - $ramLivre / $ramTotal * 100
    $stRam = 'ok'; if ($ramTotal -lt 7.5GB) { $stRam = 'aviso' }; if ($usoRam -gt 90) { $stRam = 'aviso' }
    Item $s 'Memória RAM' ("{0} {1:N0}% - {2} em uso de {3}, {4} livre" -f (Barra $usoRam), $usoRam, (FormatTam ($ramTotal - $ramLivre)), (FormatTam $ramTotal), (FormatTam $ramLivre)) $stRam
    Item $s 'Pentes de memória' ($st.Pentes + $(if ($st.UmPente) { ' - pente único: adicionar outro igual ativa o dual channel (mais rápido)' } else { '' })) $(if ($st.UmPente) { 'aviso' } else { 'ok' })
    foreach ($d in Get-PhysicalDisk) {
        $rel = $d | Get-StorageReliabilityCounter -ErrorAction SilentlyContinue
        $extra = " | barramento: $($d.BusType) | ID físico: $($d.DeviceId)"
        $extra += if ($null -ne $rel.Wear) { " | desgaste informado: $($rel.Wear)%" } else { ' | desgaste indisponível' }
        $extra += if ($null -ne $rel.Temperature -and $rel.Temperature -ge 5 -and $rel.Temperature -le 110) { " | $($rel.Temperature) °C" } else { ' | temperatura indisponível/suspeita' }
        foreach ($prop in 'ReadErrorsCorrected','ReadErrorsUncorrected','WriteErrorsCorrected','WriteErrorsUncorrected') {
            $valor = $rel.$prop
            $extra += if ($null -ne $valor) { " | ${prop}: $valor" } else { " | ${prop}: N/D" }
        }
        $status = if ($d.HealthStatus -eq 'Unhealthy') { 'erro' } elseif ($d.HealthStatus -ne 'Healthy' -or $rel.Wear -ge 80 -or $rel.ReadErrorsUncorrected -gt 0 -or $rel.WriteErrorsUncorrected -gt 0 -or $rel.Temperature -ge 70) { 'aviso' } else { 'ok' }
        if ($status -eq 'ok' -and ($null -eq $rel.ReadErrorsUncorrected -or $null -eq $rel.WriteErrorsUncorrected)) { $status = 'info' }
        Item $s ("Disco: {0}" -f $d.FriendlyName) ("{0} {1} - saúde Windows: {2}{3}" -f $d.MediaType, (FormatTam $d.Size), $d.HealthStatus, $extra) $status
    }
    foreach ($v in Get-Volume | Where-Object { $_.DriveLetter -and $_.Size -gt 0 -and $_.DriveType -eq 'Fixed' }) {
        $pct = $v.SizeRemaining / $v.Size * 100
        $st = 'ok'; if ($pct -lt 15) { $st = 'aviso' }; if ($pct -lt 5) { $st = 'erro' }
        Item $s ("Unidade {0}:" -f $v.DriveLetter) ("{0} livres de {1} ({2:N0}%)" -f (FormatTam $v.SizeRemaining), (FormatTam $v.Size), $pct) $st
    }
    $bat = Get-CimInstance Win32_Battery
    if ($bat) {
        $cap = Get-BatteryCapacity
        if ($cap) {
            $saude = $cap.Full / $cap.Design * 100
            Item $s 'Saúde da bateria' ("{0:N0}% da capacidade original" -f $saude) $(if ($saude -lt 60) { 'aviso' } else { 'ok' })
        } else {
            Item $s 'Saúde da bateria' 'Capacidade indisponível via WMI; não foi possível avaliar o desgaste.' 'info'
        }
    }

    # --- Segurança
    $s = 'Segurança'
    Log "$s" 'White'
    $avs = Get-CimInstance -Namespace root\SecurityCenter2 -ClassName AntiVirusProduct
    if ($avs) {
        foreach ($av in $avs) {
            $hex = '{0:X6}' -f [int]$av.productState
            $ativo = $hex.Substring(2, 2) -in '10', '11'
            $atual = $hex.Substring(4, 2) -eq '00'
            $st = if ($ativo -and $atual) { 'ok' } elseif ($ativo) { 'aviso' } else { 'erro' }
            Item $s ("Antivírus: {0}" -f $av.displayName) ("{0}, {1}" -f $(if ($ativo) { 'ativo' } else { 'DESATIVADO' }), $(if ($atual) { 'atualizado' } else { 'DESATUALIZADO' })) $st
        }
    } else { Item $s 'Antivírus' 'nenhum detectado' 'erro' }
    foreach ($fw in Get-NetFirewallProfile) {
        Item $s ("Firewall ({0})" -f $fw.Name) $(if ($fw.Enabled) { 'ativo' } else { 'DESATIVADO' }) $(if ($fw.Enabled) { 'ok' } else { 'erro' })
    }
    $bl = Get-BitLockerVolume -MountPoint $env:SystemDrive
    if ($bl) {
        Item $s ("BitLocker ({0})" -f $env:SystemDrive) $bl.ProtectionStatus $(if ("$($bl.ProtectionStatus)" -eq 'On') { 'ok' } else { 'aviso' })
    }

    # --- Atualizações
    $s = 'Atualizações'
    Log "$s" 'White'
    $ultima = Get-HotFix | Where-Object InstalledOn | Sort-Object InstalledOn -Descending | Select-Object -First 1
    if ($ultima) {
        $dias = [int]((Get-Date) - $ultima.InstalledOn).TotalDays
        Item $s 'Última atualização instalada' ("{0} em {1:dd/MM/yyyy} ({2} dias)" -f $ultima.HotFixID, $ultima.InstalledOn, $dias) $(if ($dias -gt 45) { 'erro' } elseif ($dias -gt 30) { 'aviso' } else { 'ok' })
    }
    $pend = (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending') -or
            (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired')
    Item $s 'Reinicialização pendente' $(if ($pend) { 'SIM - reinicie para concluir atualizações' } else { 'não' }) $(if ($pend) { 'aviso' } else { 'ok' })
    # 22 = desativado pelo usuário, 24/45 = dispositivo desconectado (não é problema)
    $prob = @(Get-CimInstance Win32_PnPEntity | Where-Object { $_.ConfigManagerErrorCode -and $_.ConfigManagerErrorCode -notin 22, 24, 45 })
    Item $s 'Dispositivos com problema' $(if ($prob) { ($prob | ForEach-Object { $_.Name }) -join '; ' } else { 'nenhum' }) $(if ($prob) { 'aviso' } else { 'ok' })

    # --- Rede
    $s = 'Rede'
    Log "$s" 'White'
    foreach ($n in Get-NetIPConfiguration | Where-Object { $_.IPv4DefaultGateway }) {
        Item $s ("Adaptador: {0}" -f $n.InterfaceAlias) ("IP {0} | gateway {1} | DNS {2}" -f ($n.IPv4Address.IPAddress -join ', '), $n.IPv4DefaultGateway.NextHop, (($n.DNSServer.ServerAddresses | Select-Object -Unique) -join ', '))
    }
    $internet = Test-NetConnection -ComputerName 'www.microsoft.com' -Port 443 -InformationLevel Quiet -WarningAction SilentlyContinue
    Item $s 'Acesso à internet (HTTPS)' $(if ($internet) { 'OK' } else { 'FALHOU' }) $(if ($internet) { 'ok' } else { 'erro' })

    # --- Desempenho
    $s = 'Desempenho'
    Log "$s" 'White'
    $startup = @(Get-ProgramasInicializacao)
    $ativos = @($startup | Where-Object Estado -eq 'Habilitado').Count
    $inativos = @($startup | Where-Object Estado -eq 'Desabilitado').Count
    $incertos = @($startup | Where-Object Estado -eq 'Indeterminado').Count
    Item $s 'Inicialização clássica (usuário atual + máquina)' ("$ativos habilitados | $inativos desabilitados | $incertos indeterminados") $(if ($ativos -gt 12) { 'aviso' } else { 'info' })
    $plano = (powercfg /getactivescheme) -replace '.*\((.*)\).*', '$1'
    Item $s 'Plano de energia' $plano
    $tempUsuarios = 0
    foreach ($p in Get-PerfisUsuarios) { $tempUsuarios += (Get-ChildItem (Join-Path $p.FullName 'AppData\Local\Temp') -Recurse -Force -File | Measure-Object Length -Sum).Sum }
    Item $s 'Temporários (todos os usuários)' (FormatTam $tempUsuarios) $(if ($tempUsuarios -gt 2GB) { 'aviso' } else { 'ok' })
    $top = Get-Process | Sort-Object WorkingSet64 -Descending | Select-Object -First 5 | ForEach-Object { "{0} ({1})" -f $_.ProcessName, (FormatTam $_.WorkingSet64) }
    Item $s 'Maiores consumidores de memória' ($top -join '; ')

    Titulo "POSSÍVEIS PROBLEMAS E CAUSAS"
    Analisar-Problemas
    Mostrar-Achados

    $arq = Exportar-Relatorio
    Write-Host ""
    $erros = @($Script:Relatorio | Where-Object Status -eq 'erro').Count + @($Script:Achados | Where-Object Gravidade -eq 'erro').Count
    $avisos = @($Script:Relatorio | Where-Object Status -eq 'aviso').Count + @($Script:Achados | Where-Object Gravidade -eq 'aviso').Count
    Log ("Resumo: {0} problema(s) crítico(s), {1} aviso(s)" -f $erros, $avisos) $(if ($erros) { 'Red' } elseif ($avisos) { 'Yellow' } else { 'Green' })
    Log "Relatório salvo em: $arq" 'Cyan'
    if (Pergunta "Abrir o relatório agora?") { Start-Process $arq }
    Pausa
}

function Exportar-Relatorio {
    $arq = Join-Path $PastaRelatorio ("{0}_{1:yyyy-MM-dd_HH-mm-ss}.html" -f $env:COMPUTERNAME, (Get-Date))
    $esc = { param($t) [System.Net.WebUtility]::HtmlEncode($t) }
    $erros = @($Script:Relatorio | Where-Object Status -eq 'erro').Count + @($Script:Achados | Where-Object Gravidade -eq 'erro').Count
    $avisos = @($Script:Relatorio | Where-Object Status -eq 'aviso').Count + @($Script:Achados | Where-Object Gravidade -eq 'aviso').Count
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append(@"
<!doctype html><html lang="pt-BR"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>Relatório $env:COMPUTERNAME</title><style>
body{font-family:Segoe UI,Arial,sans-serif;background:#f4f6f8;color:#1f2933;margin:0;padding:24px}
.wrap{max-width:960px;margin:auto}h1{margin:0 0 4px;font-size:24px}.sub{color:#52606d;margin-bottom:20px}
.resumo{display:flex;gap:12px;margin-bottom:20px;flex-wrap:wrap}.card{background:#fff;border-radius:8px;padding:12px 18px;box-shadow:0 1px 3px rgba(0,0,0,.08)}
.card b{font-size:22px;display:block}h2{font-size:16px;margin:24px 0 8px;color:#323f4b}
table{width:100%;border-collapse:collapse;background:#fff;border-radius:8px;overflow:hidden;box-shadow:0 1px 3px rgba(0,0,0,.08)}
td{padding:8px 12px;border-bottom:1px solid #e4e7eb;vertical-align:top;font-size:14px}td:first-child{width:34%;color:#52606d}
.st{width:14px}.ok{color:#2f8132}.aviso{color:#b7791f}.erro{color:#c53030;font-weight:600}.info{color:#526b85}
</style></head><body><div class="wrap">
<h1>Relatório de manutenção v2.2.4 - $env:COMPUTERNAME</h1>
<div class="sub">Gerado em $(Get-Date -Format 'dd/MM/yyyy HH:mm') por $env:USERNAME</div>
<div class="resumo"><div class="card"><b class="erro">$erros</b>problemas críticos</div><div class="card"><b class="aviso">$avisos</b>avisos</div>
<div class="card"><b class="ok">$(@($Script:Relatorio | Where-Object Status -eq 'ok').Count)</b>itens OK</div><div class="card"><b class="info">$(@($Script:Relatorio | Where-Object Status -eq 'info').Count + @($Script:Achados | Where-Object Gravidade -eq 'info').Count)</b>informativos</div></div>
"@)
    if ($Script:Achados.Count) {
        $ordem = @{ erro = 0; aviso = 1; info = 2 }
        [void]$sb.Append("<h2>Possíveis problemas e causas</h2><table>")
        foreach ($a in $Script:Achados | Sort-Object { $ordem[$_.Gravidade] }) {
            $icone = switch ($a.Gravidade) { 'erro' { '&#10006;' } 'aviso' { '&#9888;' } default { '&#8505;' } }
            $classe = if ($a.Gravidade -eq 'info') { '' } else { $a.Gravidade }
            [void]$sb.Append("<tr><td class='$classe'>$icone $(& $esc $a.Categoria)<br><b>$(& $esc $a.Problema)</b></td>")
            [void]$sb.Append("<td>$(& $esc $a.Evidencia)<br><b>O que fazer:</b> $(& $esc $a.Solucao)</td></tr>")
        }
        [void]$sb.Append("</table>")
    }
    foreach ($g in $Script:Relatorio | Group-Object Secao) {
        [void]$sb.Append("<h2>$(& $esc $g.Name)</h2><table>")
        foreach ($i in $g.Group) {
            $icone = switch ($i.Status) { 'erro' { '&#10006;' } 'aviso' { '&#9888;' } 'info' { '&#8505;' } default { '&#10004;' } }
            [void]$sb.Append("<tr><td>$(& $esc $i.Nome)</td><td class='$($i.Status)'>$icone $(& $esc $i.Valor)</td></tr>")
        }
        [void]$sb.Append("</table>")
    }
    [void]$sb.Append("</div></body></html>")
    [IO.File]::WriteAllText($arq, $sb.ToString(), (New-Object Text.UTF8Encoding $true))
    return $arq
}

# =====================================================================
# 2. ANÁLISE DE PROBLEMAS - identifica sintomas e aponta causas prováveis
# =====================================================================
$Script:Achados   = New-Object System.Collections.ArrayList
$Script:Correcoes = New-Object System.Collections.ArrayList

function Achado($categoria, $problema, $evidencia, $solucao, $gravidade = 'aviso', $correcao = $null, $descCorrecao = $null) {
    [void]$Script:Achados.Add([pscustomobject]@{
        Categoria = $categoria; Problema = $problema; Evidencia = $evidencia; Solucao = $solucao; Gravidade = $gravidade })
    if ($correcao -and -not ($Script:Correcoes | Where-Object Descricao -eq $descCorrecao)) {
        [void]$Script:Correcoes.Add([pscustomobject]@{ Descricao = $descCorrecao; Acao = $correcao })
    }
}

# Processos que costumam aparecer como "vilões" e o que significam
$ProcessosConhecidos = @{
    'MsMpEng' = 'antivírus Defender verificando'; 'NisSrv' = 'antivírus Defender'
    'TiWorker' = 'Windows Update instalando'; 'TrustedInstaller' = 'Windows Update instalando'
    'MoUsoCoreWorker' = 'Windows Update procurando atualizações'; 'wuauserv' = 'Windows Update'
    'SearchIndexer' = 'indexação da pesquisa'; 'SearchProtocolHost' = 'indexação da pesquisa'
    'OneDrive' = 'OneDrive sincronizando'; 'ms-teams' = 'Microsoft Teams'; 'Teams' = 'Microsoft Teams'
    'chrome' = 'Chrome: muitas abas/extensões'; 'msedge' = 'Edge: muitas abas/extensões'; 'firefox' = 'Firefox: muitas abas/extensões'
    'OUTLOOK' = 'Outlook: caixa grande ou indexando'; 'CompatTelRunner' = 'telemetria do Windows'
    'WmiPrvSE' = 'consultas WMI de software de gestão/antivírus'; 'dwm' = 'gerenciador de janelas/driver de vídeo'
    'Memory Compression' = 'Windows comprimindo memória por falta de RAM'
}
function Nome-Amigavel($proc) { $d = $ProcessosConhecidos[$proc]; if ($d) { "$proc ($d)" } else { $proc } }

function Eventos([hashtable]$filtro, [int]$dias) {
    $filtro.StartTime = (Get-Date).AddDays(-$dias)
    return @(Get-WinEvent -FilterHashtable $filtro -ErrorAction SilentlyContinue)
}
function DadoEvento($evento, $nome) {
    return (([xml]$evento.ToXml()).Event.EventData.Data | Where-Object { $_.Name -eq $nome } | Select-Object -First 1).'#text'
}

function Analisar-Problemas {
    $Script:Achados.Clear(); $Script:Correcoes.Clear()
    $os = Get-CimInstance Win32_OperatingSystem
    $nucleos = [Environment]::ProcessorCount
    $reiniciar = { shutdown.exe /r /t 120 /c "Reinicio agendado pela equipe de TI (Suporte de TI). Salve seus arquivos." }

    # ---------- Medição em tempo real (5 s) ----------
    Log "  Medindo CPU, memória e disco por 5 segundos..." 'Yellow'
    $antes = @{}
    Get-Process | ForEach-Object { if ($_.TotalProcessorTime) { $antes[$_.Id] = $_.TotalProcessorTime.TotalMilliseconds } }
    $inicio = Get-Date
    $amostras = for ($i = 0; $i -lt 5; $i++) {
        Start-Sleep -Seconds 1
        $mem = Get-CimInstance Win32_PerfFormattedData_PerfOS_Memory -ErrorAction SilentlyContinue
        $dsk = Get-CimInstance Win32_PerfFormattedData_PerfDisk_PhysicalDisk -Filter "Name='_Total'"
        $cpu = Get-CimInstance Win32_PerfFormattedData_Counters_ProcessorInformation -Filter "Name='_Total'"
        [pscustomobject]@{
            Cpu = [double]$cpu.PercentProcessorTime; Perf = [double]$cpu.PercentProcessorPerformance
            Pages = $mem.PagesPersec; Commit = $mem.PercentCommittedBytesInUse; AvailableMB = $mem.AvailableMBytes
            Ocioso = [double]$dsk.PercentIdleTime; Fila = [double]$dsk.CurrentDiskQueueLength
        }
    }
    $ms = ((Get-Date) - $inicio).TotalMilliseconds
    $media = { param($p) ($amostras | Measure-Object $p -Average).Average }
    $cpuMedia = & $media 'Cpu'; $perfMedia = & $media 'Perf'; $pages = & $media 'Pages'
    $commit = & $media 'Commit'; $ocioso = & $media 'Ocioso'; $fila = & $media 'Fila'

    $topCpu = Get-Process | Where-Object { $antes.ContainsKey($_.Id) -and $_.TotalProcessorTime -and $_.ProcessName -ne 'Idle' } | ForEach-Object {
        [pscustomobject]@{ Nome = $_.ProcessName; Cpu = ($_.TotalProcessorTime.TotalMilliseconds - $antes[$_.Id]) / $ms / $nucleos * 100 }
    } | Group-Object Nome | ForEach-Object { [pscustomobject]@{ Nome = $_.Name; Cpu = ($_.Group | Measure-Object Cpu -Sum).Sum } } |
        Sort-Object Cpu -Descending | Select-Object -First 4
    $txtCpu = ($topCpu | Where-Object { $_.Cpu -ge 2 } | ForEach-Object { "{0} {1:N0}%" -f (Nome-Amigavel $_.Nome), $_.Cpu }) -join '; '
    $topMem = Get-Process | Group-Object ProcessName | ForEach-Object {
        [pscustomobject]@{ Nome = $_.Name; Mem = ($_.Group | Measure-Object WorkingSet64 -Sum).Sum } } | Sort-Object Mem -Descending | Select-Object -First 4
    $txtMem = ($topMem | ForEach-Object { "{0} {1}" -f (Nome-Amigavel $_.Nome), (FormatTam $_.Mem) }) -join '; '

    # ---------- LENTIDÃO: reinício ----------
    Log "  Verificando lentidão..." 'Yellow'
    $uptime = (Get-Date) - $os.LastBootUpTime
    $fastStartup = Get-FastStartupStatus
    if ($uptime.TotalDays -ge 5) {
        $sol = 'Reiniciar o computador. Oriente o usuário a usar "Reiniciar" pelo menos 1x por semana'
        if ($fastStartup -like 'Ativa*') { $sol += ' (a Inicialização Rápida está ativa: "Desligar" NÃO limpa a memória, só o "Reiniciar")' }
        Achado 'Lentidão' 'Computador sem reiniciar há muito tempo' ("Ligado há {0} dias" -f [int]$uptime.TotalDays) $sol `
            'info' $reiniciar 'Reiniciar o computador em 2 minutos'
    }
    if ((Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending') -or
        (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired')) {
        Achado 'Lentidão' 'Atualizações aguardando reinicialização' 'O Windows instalou atualizações e precisa reiniciar para concluir' `
            'Reiniciar o computador; atualizações pendentes deixam o sistema mais lento e instável' 'aviso' $reiniciar 'Reiniciar o computador em 2 minutos'
    }

    # ---------- LENTIDÃO: memória RAM ----------
    $ramTotal = $os.TotalVisibleMemorySize * 1KB
    $ramUso = if ($os.TotalVisibleMemorySize -gt 0) { 100 - $os.FreePhysicalMemory / $os.TotalVisibleMemorySize * 100 } else { 0 }
    $validas = @($amostras | Where-Object { $null -ne $_.AvailableMB -and $null -ne $_.Commit })
    $baixa = @($validas | Where-Object { $_.AvailableMB -lt [math]::Max(512, ($ramTotal / 1MB * 0.1)) }).Count
    $critica = @($validas | Where-Object { $_.AvailableMB -lt 256 -and $_.Commit -ge 95 }).Count
    if ($validas.Count -ge 4 -and $baixa -ge 4) {
        Achado 'Memória' 'Pressão de memória durante a amostragem' ("RAM em uso: {0:N0}%; páginas/s lidas + gravadas: {1:N0}; commit: {2:N0}%; {3}" -f $ramUso,$pages,$commit,$txtMem) `
            'Repetir a medição sob carga habitual antes de recomendar expansão de RAM.' $(if ($critica -ge 4) { 'erro' } else { 'aviso' })
    } elseif ($validas.Count -ge 4 -and $commit -ge 90) {
        Achado 'Memória' 'Limite de memória comprometida próximo' ("Commit médio: {0:N0}%; RAM em uso: {1:N0}%" -f $commit,$ramUso) 'Verificar limite de commit e arquivo de paginação; não implica falta de RAM física.' 'aviso'
    } elseif ($validas.Count -lt 4) {
        Achado 'Memória' 'Contadores insuficientes' 'Não foi possível obter pelo menos quatro amostras válidas.' 'Verificar no Gerenciador de Tarefas.' 'info'
    } elseif ($pages -gt 1500) {
        Achado 'Memória' 'Atividade de paginação observada' ("{0:N0} páginas/s lidas + gravadas; RAM em uso: {1:N0}%" -f $pages,$ramUso) 'Paginação isolada não comprova falta de RAM; acompanhar se houver lentidão.' 'info'
    }
    if ($ramTotal -lt 7.5GB) {
        Achado 'Lentidão' 'Pouca memória RAM instalada' ("{0} instalados" -f (FormatTam $ramTotal)) `
            'Para uso corporativo (navegador, Office, Teams) o mínimo é 8 GB; o ideal é 16 GB' 'aviso'
    }

    # ---------- LENTIDÃO: processador ----------
    if ($cpuMedia -ge 50) {
        Achado 'Lentidão' 'Processador sobrecarregado' ("Uso médio de {0:N0}% durante a medição. Maiores consumidores: {1}" -f $cpuMedia, $txtCpu) `
            'Verificar os programas listados. Se for antivírus ou Windows Update, é temporário: aguarde terminar' $(if ($cpuMedia -ge 80) { 'erro' } else { 'aviso' })
    }
    $limitacao = Eventos @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-Kernel-Processor-Power'; Id = 37 } 7
    if ($limitacao.Count -gt 0 -or ($cpuMedia -ge 50 -and $perfMedia -gt 0 -and $perfMedia -lt 60)) {
        Achado 'Lentidão' 'Limitação de frequência registrada (causa não confirmada)' `
            ("{0} avisos de velocidade limitada nos últimos 7 dias; desempenho atual {1:N0}% do nominal" -f $limitacao.Count, $perfMedia) `
            'Limpar poeira das ventoinhas, verificar pasta térmica e, em notebooks, usar o carregador original' 'aviso'
    }

    # ---------- LENTIDÃO: disco ----------
    if ($ocioso -lt 10 -and $fila -ge 2) {
        Achado 'Lentidão' 'Disco sobrecarregado' ("Disco ocupado {0:N0}% do tempo, {1:N1} operações na fila" -f (100 - $ocioso), $fila) `
            'Normal por alguns minutos após ligar ou durante atualizações. Se for constante, o disco é o gargalo (ver troca por SSD)' 'aviso'
    }
    $partSistema = Get-Partition -DriveLetter $env:SystemDrive[0]
    $discoSistema = if ($partSistema) { $gd = Get-Disk -Number $partSistema.DiskNumber -ErrorAction SilentlyContinue; if ($gd.UniqueId) { Get-PhysicalDisk | Where-Object { $_.UniqueId -eq $gd.UniqueId } } }
    if ($discoSistema.MediaType -eq 'HDD') {
        Achado 'Lentidão' 'Windows instalado em HD mecânico' ("{0} ({1})" -f $discoSistema.FriendlyName, $discoSistema.MediaType) `
            'Trocar por SSD: é a melhoria de velocidade mais perceptível em computadores antigos' 'aviso'
    }
    $volSistema = Get-Volume -DriveLetter $env:SystemDrive[0]
    $livre = $volSistema.SizeRemaining / $volSistema.Size * 100
    if ($livre -lt 10) {
        Achado 'Lentidão' "Pouco espaço livre no disco $env:SystemDrive" ("{0} livres ({1:N0}%)" -f (FormatTam $volSistema.SizeRemaining), $livre) `
            'Rodar a limpeza e mover arquivos grandes para a rede/nuvem. Com menos de 10% livre o Windows fica lento' `
            $(if ($livre -lt 5) { 'erro' } else { 'aviso' }) { Limpeza } 'Executar a limpeza de arquivos'
    }
    # Preservar histórico; não confundir avisos com falha física atual.
    $providers = 'disk','Ntfs','Microsoft-Windows-Ntfs','stornvme','storahci','iaStorA','iaStorAC','Microsoft-Windows-StorPort'
    $errosDisco = @(foreach ($provider in $providers) {
        if (-not (Get-WinEvent -ListProvider $provider -ErrorAction SilentlyContinue)) { continue }
        try { Get-WinEvent -FilterHashtable @{ LogName = 'System'; ProviderName = $provider; Level = 1,2,3; StartTime = (Get-Date).AddDays(-30) } -ErrorAction Stop }
        catch { if ($_.FullyQualifiedErrorId -notlike 'NoMatchingEventsFound*') { Achado 'Armazenamento' "Consulta incompleta: $provider" $_.Exception.Message 'Verificar acesso ao log System.' 'info' } }
    })
    $agora = Get-Date
    foreach ($g in ($errosDisco | Group-Object ProviderName,Id)) {
        $e = $g.Group | Sort-Object TimeCreated -Descending | Select-Object -First 1
        $recentes = @($g.Group | Where-Object { $_.TimeCreated -ge $agora.AddHours(-24) }).Count
        $graves = @($g.Group | Where-Object { $_.Level -in 1,2 }).Count
        $msg = ("$($e.Message)" -replace '\s+',' ').Trim()
        if ($msg.Length -gt 350) { $msg = $msg.Substring(0,350) + '...' }
        $alvo = if ($msg -match '\\Device\\Harddisk\d+(?:\\DR\d+)?') { $matches[0] + ' (identificador histórico; não associar automaticamente ao disco atual)' } else { 'Dispositivo não identificado com segurança' }
        $classe = if ($e.ProviderName -eq 'disk' -and $e.Id -eq 7) { 'Bloco defeituoso reportado' } elseif ($e.Id -eq 157 -and $e.ProviderName -eq 'disk') { 'Remoção inesperada' } elseif ($e.Id -in 129,153) { 'Reset ou repetição de I/O (confirmar mensagem)' } else { 'Evento de armazenamento' }
        $nivel = if ($recentes -gt 0) { 'aviso' } elseif ($e.ProviderName -eq 'disk' -and $e.Id -eq 7) { 'aviso' } else { 'info' }
        Achado 'Armazenamento' "$classe — $($e.ProviderName) ID $($e.Id)" `
            ("30 dias: $($g.Count) eventos ($graves críticos/erros); 24h: $recentes; último: $($e.TimeCreated); $alvo. $msg") `
            'Preservar backup; comparar SMART/NVMe, CHKDSK /scan e novos eventos. Histórico não comprova defeito físico nem correção.' $nivel
    }
    foreach ($d in Get-PhysicalDisk) {
        if ($d.HealthStatus -eq 'Unhealthy') {
            Achado 'Hardware' "Disco com saúde comprometida: $($d.FriendlyName)" "Status Windows: $($d.HealthStatus)" 'Fazer backup imediatamente e confirmar com ferramenta SMART do fabricante.' 'erro'
        } elseif ($d.HealthStatus -ne 'Healthy') {
            Achado 'Hardware' "Saúde do disco requer verificação: $($d.FriendlyName)" "Status Windows: $($d.HealthStatus)" 'Consultar SMART do fabricante; não concluir falha física somente por status desconhecido.' 'aviso'
        }
    }
    if ($fastStartup -like 'Ativa*') {
        Achado 'Configuração' 'Inicialização Rápida ativa' $fastStartup 'Desativar no registro se autorizado; manter hibernação disponível.' 'aviso' { Desativar-FastStartup } 'Desativar Inicialização Rápida (com backup do registro)'
    }

    # ---------- LENTIDÃO: inicialização ----------
    $boots = Eventos @{ LogName = 'Microsoft-Windows-Diagnostics-Performance/Operational'; Id = 100 } 30 | Select-Object -First 5
    if ($boots) {
        $bootSeg = ($boots | ForEach-Object { [double](DadoEvento $_ 'BootTime') } | Measure-Object -Average).Average / 1000
        if ($bootSeg -gt 90) {
            $lentos = Eventos @{ LogName = 'Microsoft-Windows-Diagnostics-Performance/Operational'; Id = 101, 102, 103, 106, 109 } 30 | ForEach-Object {
                $n = DadoEvento $_ 'FriendlyName'; if (-not $n) { $n = DadoEvento $_ 'Name' }; $n
            } | Where-Object { $_ } | Group-Object | Sort-Object Count -Descending | Select-Object -First 5 | ForEach-Object { $_.Name }
            $ev = "Tempo médio para ligar: {0:N0} segundos" -f $bootSeg
            if ($lentos) { $ev += ". Itens que mais atrasam: " + ($lentos -join '; ') }
            Achado 'Lentidão' 'Windows demora para iniciar' $ev 'Desativar programas desnecessários na inicialização (opção 9) e atualizar os drivers listados' `
                $(if ($bootSeg -gt 180) { 'erro' } else { 'aviso' })
        }
    }
    $qtdStartup = @(Get-ProgramasInicializacao | Where-Object Estado -eq 'Habilitado').Count
    if ($qtdStartup -gt 12) {
        Achado 'Lentidão' 'Muitos programas abrindo com o Windows' "$qtdStartup programas clássicos habilitados na inicialização" `
            'Desativar os que não são necessários (opção 9)' 'aviso' { Inicializacao } 'Ver e desativar programas da inicialização'
    }

    # ---------- LENTIDÃO: energia ----------
    $plano = (powercfg /getactivescheme) -replace '.*\((.*)\).*', '$1'
    if ($plano -match 'Economia|Power saver') {
        Achado 'Lentidão' 'Plano de energia em modo Economia' "Plano ativo: $plano" 'Usar o plano Equilibrado ou Alto desempenho' 'aviso' `
            { powercfg /setactive 381b4222-f694-41f0-9685-ff5bb260df2e | Out-Null } 'Ativar o plano de energia Equilibrado'
    }
    $bat = Get-CimInstance Win32_Battery
    if ($bat) {
        if ($bat.BatteryStatus -eq 1) {
            Achado 'Lentidão' 'Notebook funcionando na bateria' 'Fora da tomada o Windows reduz o desempenho para economizar energia' `
                'Ligar na tomada com o carregador original' 'info'
        }
        $cap = Get-BatteryCapacity
        if ($cap -and ($cap.Full / $cap.Design) -lt 0.6) {
            Achado 'Hardware' 'Bateria desgastada' ("Capacidade estimada: {0:N0}% da original" -f ($cap.Full / $cap.Design * 100)) `
                'Avaliar a autonomia antes de decidir pela troca da bateria' 'aviso'
        }
    }

    # ---------- TRAVAMENTOS E ESTABILIDADE ----------
    Log "  Verificando travamentos e erros de hardware..." 'Yellow'
    $bsod = Eventos @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-WER-SystemErrorReporting'; Id = 1001 } 30
    if ($bsod.Count) {
        $causasBsod = @{
            0x0A = 'IRQL_NOT_LESS_OR_EQUAL: driver com defeito ou memória RAM'
            0x1A = 'MEMORY_MANAGEMENT: provável problema na memória RAM'
            0x3B = 'SYSTEM_SERVICE_EXCEPTION: driver com defeito'
            0x50 = 'PAGE_FAULT_IN_NONPAGED_AREA: memória RAM ou driver'
            0x7A = 'KERNEL_DATA_INPAGE_ERROR: falha ao ler o disco (disco/cabo)'
            0x7E = 'SYSTEM_THREAD_EXCEPTION_NOT_HANDLED: driver com defeito'
            0x9F = 'DRIVER_POWER_STATE_FAILURE: driver falhou ao suspender/retomar'
            0xD1 = 'DRIVER_IRQL_NOT_LESS_OR_EQUAL: driver com defeito (comum em placa de rede)'
            0xEF = 'CRITICAL_PROCESS_DIED: arquivos do Windows corrompidos (rodar opção 7)'
            0xF4 = 'CRITICAL_OBJECT_TERMINATION: falha no disco/SSD'
            0x116 = 'VIDEO_TDR_FAILURE: driver ou placa de vídeo'
            0x124 = 'WHEA_UNCORRECTABLE_ERROR: falha de hardware (processador, fonte, superaquecimento)'
            0x133 = 'DPC_WATCHDOG_VIOLATION: driver travado (geralmente SSD/armazenamento, chipset ou rede; atualizar firmware do SSD e drivers do chipset)'
            0x139 = 'KERNEL_SECURITY_CHECK_FAILURE: driver incompatível ou memória RAM'
            0x154 = 'UNEXPECTED_STORE_EXCEPTION: falha no disco/SSD'
        }
        $codigos = $bsod | ForEach-Object {
            if ("$($_.Properties[0].Value)" -match '0x[0-9a-fA-F]+') { [Convert]::ToInt64($matches[0], 16) }
        } | Group-Object | Sort-Object Count -Descending | ForEach-Object {
            $cod = [int64]$_.Name
            $desc = $causasBsod[[int]$cod]; if (-not $desc) { $desc = 'código não catalogado' }
            "0x{0:X} ({1}x) = {2}" -f $cod, $_.Count, $desc
        }
        Achado 'Travamentos' 'Telas azuis (o Windows travou e reiniciou)' ("{0} nos últimos 30 dias. {1}" -f $bsod.Count, ($codigos -join ' | ')) `
            'Atualizar drivers e Windows (opção 8). Se continuar, testar a memória RAM com o Diagnóstico de Memória' 'erro' `
            { Start-Process mdsched.exe } 'Abrir o Diagnóstico de Memória do Windows (testa a RAM ao reiniciar)'
    }
    $quedas = Eventos @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-Kernel-Power'; Id = 41 } 30
    if ($quedas.Count) {
        Achado 'Travamentos' 'Desligamentos inesperados' ("{0} vezes nos últimos 30 dias o PC desligou sem encerrar o Windows" -f $quedas.Count) `
            'Causas comuns: queda de energia, botão desligar pressionado, fonte de alimentação ou superaquecimento. Verificar nobreak, fonte e ventilação' `
            $(if ($quedas.Count -ge 3) { 'erro' } else { 'aviso' })
    }
    $whea = Eventos @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-WHEA-Logger' } 30
    if ($whea.Count) {
        $graves = @($whea | Where-Object { $_.Level -le 2 }).Count
        Achado 'Hardware' 'Erros de hardware registrados pelo Windows' ("{0} eventos ({1} graves) nos últimos 30 dias" -f $whea.Count, $graves) `
            'Indica falha de processador, memória RAM ou placa-mãe. Testar a memória e acionar a garantia/fabricante se persistir' `
            $(if ($graves) { 'erro' } else { 'aviso' }) { Start-Process mdsched.exe } 'Abrir o Diagnóstico de Memória do Windows (testa a RAM ao reiniciar)'
    }
    $falhasApp = Eventos @{ LogName = 'Application'; ProviderName = 'Application Error', 'Application Hang'; Id = 1000, 1002 } 7
    $piores = $falhasApp | ForEach-Object { "$($_.Properties[0].Value)" } | Group-Object | Where-Object Count -ge 3 | Sort-Object Count -Descending | Select-Object -First 4
    if ($piores) {
        Achado 'Travamentos' 'Programas travando ou fechando sozinhos' (($piores | ForEach-Object { "{0} ({1}x)" -f $_.Name, $_.Count }) -join '; ') `
            'Atualizar ou reparar o programa (Configurações > Aplicativos > Modificar/Reparar). No Office, usar "Reparo Rápido"' 'aviso'
    }

    # ---------- DISPOSITIVOS ----------
    Log "  Verificando dispositivos (câmera, áudio, USB...)..." 'Yellow'
    $significado = @{
        1 = 'não configurado corretamente'; 3 = 'driver corrompido ou falta de memória'; 10 = 'o dispositivo não consegue iniciar'
        12 = 'conflito de recursos'; 14 = 'precisa reiniciar o computador'; 18 = 'driver precisa ser reinstalado'; 19 = 'configuração corrompida'
        28 = 'driver não instalado'; 31 = 'driver não carregou'; 32 = 'driver desativado'; 39 = 'driver corrompido ou ausente'
        43 = 'o dispositivo relatou falha (hardware ou driver)'; 48 = 'driver bloqueado por incompatibilidade'; 52 = 'driver sem assinatura válida'
    }
    $tipos = @{
        Camera = 'Câmera'; Image = 'Câmera'; AudioEndpoint = 'Áudio'; MEDIA = 'Áudio'; Net = 'Rede'; Bluetooth = 'Bluetooth'; USB = 'USB'
        Display = 'Vídeo'; Monitor = 'Monitor'; Printer = 'Impressora'; Keyboard = 'Teclado'; Mouse = 'Mouse'; HIDClass = 'Dispositivo USB'
        Biometric = 'Leitor biométrico'; SmartCardReader = 'Leitor de cartão/certificado'; DiskDrive = 'Disco'; Ports = 'Porta serial/USB'
    }
    foreach ($d in Get-CimInstance Win32_PnPEntity | Where-Object { $_.ConfigManagerErrorCode -and $_.ConfigManagerErrorCode -notin 22, 24, 45 }) {
        $cat = $tipos["$($d.PNPClass)"]; if (-not $cat) { $cat = 'Dispositivo' }
        $desc = $significado[[int]$d.ConfigManagerErrorCode]; if (-not $desc) { $desc = 'erro desconhecido' }
        $nome = if ($d.Name) { $d.Name } else { $d.PNPDeviceID }
        Achado $cat "$nome não está funcionando" ("Erro {0}: {1}" -f $d.ConfigManagerErrorCode, $desc) `
            'Reiniciar o dispositivo; se persistir, reinstalar o driver pelo site do fabricante ou pelo Windows Update (opção 8)' 'erro' `
            ([scriptblock]::Create("pnputil.exe /restart-device '$($d.PNPDeviceID)' | Out-Null")) "Reiniciar o dispositivo: $nome"
    }

    # Câmera
    $cams = @(Get-CimInstance Win32_PnPEntity | Where-Object { $_.PNPClass -in 'Camera', 'Image' -and $_.Present })
    if (-not $cams) {
        Achado 'Câmera' 'Nenhuma câmera detectada' 'O Windows não encontrou nenhuma câmera conectada' `
            'Se a máquina deveria ter câmera: verificar cabo/porta USB, tampa ou tecla de privacidade do notebook e se não foi desativada na BIOS' 'info'
    }
    foreach ($c in $cams | Where-Object { $_.ConfigManagerErrorCode -eq 22 }) {
        Achado 'Câmera' "Câmera desativada: $($c.Name)" 'A câmera foi desativada no Gerenciador de Dispositivos' 'Reativar a câmera' 'erro' `
            ([scriptblock]::Create("Enable-PnpDevice -InstanceId '$($c.PNPDeviceID)' -Confirm:`$false")) "Reativar a câmera: $($c.Name)"
    }
    foreach ($rec in @(@{ Chave = 'webcam'; Nome = 'câmera'; Cat = 'Câmera' }, @{ Chave = 'microphone'; Nome = 'microfone'; Cat = 'Áudio' })) {
        $politicas = Get-OptionalRegProperties 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\AppPrivacy'
        $politica = $politicas."LetAppsAccess$(if ($rec.Chave -eq 'webcam') { 'Camera' } else { 'Microphone' })"
        if ($politica -eq 2) {
            Achado $rec.Cat "Acesso à $($rec.Nome) bloqueado por política" 'Uma política de grupo (GPO/Intune) impede os apps de usar o dispositivo' `
                'Verificar a política com a equipe de TI responsável pelo domínio' 'erro'
        }
        foreach ($hive in 'HKLM', 'HKCU') {
            $chave = "$($hive):\Software\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\$($rec.Chave)"
            if ((Get-OptionalRegProperties $chave).Value -eq 'Deny') {
                $escopo = if ($hive -eq 'HKLM') { 'para todos os usuários' } else { 'para este usuário' }
                Achado $rec.Cat "Acesso à $($rec.Nome) bloqueado nas configurações de privacidade" "Bloqueado $escopo em Configurações > Privacidade" `
                    "Liberar o acesso à $($rec.Nome)" 'erro' ([scriptblock]::Create("Set-RegSeguro '$chave' 'Value' 'Allow' 'String'")) "Liberar o acesso à $($rec.Nome) ($escopo)"
            }
        }
        $consentPath = "HKCU:\Software\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\$($rec.Chave)"
        $emUso = @()
        try {
            if (Test-Path -LiteralPath $consentPath -ErrorAction Stop) {
                $emUso = @(Get-ChildItem -LiteralPath $consentPath -Recurse -ErrorAction Stop | ForEach-Object {
                    $p = Get-OptionalRegProperties $_.PSPath
                    if ($p.LastUsedTimeStart -and $p.LastUsedTimeStop -eq 0) { Split-Path -Leaf ($_.PSChildName -replace '#', '\') }
                })
            }
        } catch {
            Log ("  [info] Histórico de uso de {0} indisponível: {1}" -f $rec.Nome, $_.Exception.Message) 'DarkGray'
        }
        if ($emUso) {
            Achado $rec.Cat "A $($rec.Nome) está sendo usada por outro programa" ("Em uso agora por: {0}" -f (($emUso | Select-Object -Unique) -join ', ')) `
                "Se a $($rec.Nome) não funciona no Teams/Zoom/Meet, feche o programa listado: só um app por vez consegue usá-la" 'info'
        }
    }

    # Áudio
    foreach ($svc in 'Audiosrv', 'AudioEndpointBuilder') {
        $s = Get-Service $svc
        if ($s -and $s.Status -ne 'Running') {
            Achado 'Áudio' "Serviço de áudio parado ($svc)" 'Sem esse serviço não há som nem microfone' 'Iniciar o serviço' 'erro' `
                ([scriptblock]::Create("Start-Service '$svc'")) "Iniciar o serviço de áudio $svc"
        }
    }
    if (-not (Get-PnpDevice -Class AudioEndpoint -PresentOnly | Where-Object Status -eq 'OK')) {
        Achado 'Áudio' 'Nenhum dispositivo de som ativo' 'Não há alto-falante, fone ou microfone funcionando' `
            'Verificar se o fone/caixa está conectado e o driver de áudio instalado' 'aviso'
    }

    # ---------- REDE ----------
    Log "  Verificando rede..." 'Yellow'
    $conexoes = @(Get-NetIPConfiguration | Where-Object { $_.NetAdapter.Status -eq 'Up' })
    foreach ($n in $conexoes | Where-Object { $_.IPv4Address.IPAddress -like '169.254.*' }) {
        Achado 'Rede' "Sem endereço IP em $($n.InterfaceAlias)" 'O computador não recebeu IP do servidor DHCP (endereço 169.254.x.x)' `
            'Verificar cabo/Wi-Fi e o roteador/servidor DHCP' 'erro' { ipconfig /release | Out-Null; ipconfig /renew | Out-Null } 'Renovar o endereço IP'
    }
    if (-not ($conexoes | Where-Object IPv4DefaultGateway)) {
        Achado 'Rede' 'Sem conexão de rede' 'Nenhum adaptador conectado com acesso a gateway' 'Verificar cabo de rede ou conexão Wi-Fi (opção 6 para diagnóstico)' 'erro'
    } else {
        if (-not (Resolve-DnsName 'www.microsoft.com' -DnsOnly)) {
            Achado 'Rede' 'Falha na resolução de nomes (DNS)' 'Os sites não são encontrados pelo nome' `
                'Limpar o cache DNS; se persistir, verificar o servidor DNS da empresa' 'erro' { Clear-DnsClientCache } 'Limpar o cache DNS'
        }
    }
    $sinal = (netsh wlan show interfaces) | Select-String '^\s*(Sinal|Signal)\s*:\s*(\d+)\s*%' | Select-Object -First 1
    if ($sinal -and [int]$sinal.Matches[0].Groups[2].Value -lt 50) {
        Achado 'Rede' 'Sinal de Wi-Fi fraco' ("Intensidade do sinal: {0}%" -f $sinal.Matches[0].Groups[2].Value) `
            'Aproximar do roteador, instalar repetidor/access point ou usar cabo de rede' 'aviso'
    }
    foreach ($a in Get-NetAdapter -Physical | Where-Object { $_.Status -eq 'Up' -and $_.MediaType -eq '802.3' -and $_.ReceiveLinkSpeed -gt 0 -and $_.ReceiveLinkSpeed -lt 1e9 }) {
        Achado 'Rede' "Rede cabeada lenta ($($a.LinkSpeed))" "O adaptador $($a.Name) conectou a $($a.LinkSpeed) em vez de 1 Gbps" `
            'Possível cabo danificado, conector ruim ou porta do switch limitada. Testar outro cabo/porta' 'aviso'
    }

    # ---------- IMPRESSÃO ----------
    $spooler = Get-Service Spooler
    if ($spooler.Status -ne 'Running') {
        Achado 'Impressora' 'Serviço de impressão parado' 'Nenhuma impressora vai funcionar' 'Iniciar o serviço de impressão' 'erro' `
            { Start-Service Spooler } 'Iniciar o serviço de impressão'
    } else {
        $presos = @(Get-Printer | ForEach-Object { Get-PrintJob -PrinterName $_.Name } |
            Where-Object { "$($_.JobStatus)" -match 'Error|Blocked|Deleting' -or $_.SubmittedTime -lt (Get-Date).AddMinutes(-30) })
        if ($presos) {
            Achado 'Impressora' 'Fila de impressão travada' ("{0} documento(s) parado(s) na fila" -f $presos.Count) `
                'Reiniciar o serviço de impressão e reenviar os documentos' 'aviso' { Restart-Service Spooler -Force } 'Reiniciar o serviço de impressão'
        }
        foreach ($p in Get-Printer | Where-Object { $_.Name -notmatch 'PDF|XPS|OneNote|Fax' -and "$($_.PrinterStatus)" -match 'Offline|Error|PaperJam|PaperOut|NoToner|TonerLow|DoorOpen' }) {
            Achado 'Impressora' "Impressora com problema: $($p.Name)" "Status: $($p.PrinterStatus)" `
                'Verificar se está ligada, conectada à rede e com papel/toner' 'aviso'
        }
    }
}

function Mostrar-Achados {
    $ordem = @{ erro = 0; aviso = 1; info = 2 }
    if (-not $Script:Achados.Count) { Log "Nenhum problema encontrado." 'Green'; return }
    foreach ($a in $Script:Achados | Sort-Object { $ordem[$_.Gravidade] }) {
        $cor = switch ($a.Gravidade) { 'erro' { 'Red' } 'aviso' { 'Yellow' } default { 'Gray' } }
        $rot = switch ($a.Gravidade) { 'erro' { '[CRÍTICO]' } 'aviso' { '[ATENÇÃO]' } default { '[INFO]   ' } }
        Log ""
        Log ("{0} {1}: {2}" -f $rot, $a.Categoria, $a.Problema) $cor
        Log ("          Evidência   : {0}" -f $a.Evidencia)
        Log ("          O que fazer : {0}" -f $a.Solucao) 'White'
    }
}

function AnaliseProblemas {
    Titulo "ANÁLISE DE PROBLEMAS - CAUSAS PROVÁVEIS"
    Analisar-Problemas
    Mostrar-Achados
    if ($Script:Correcoes.Count -and -not $Automatico) {
        Write-Host ""
        Log "CORREÇÕES DISPONÍVEIS:" 'Cyan'
        $i = 0
        foreach ($c in $Script:Correcoes) { $i++; Write-Host ("  {0}. {1}" -f $i, $c.Descricao) }
        $r = Read-Host "Digite os números separados por vírgula, T para todas ou ENTER para nenhuma"
        $escolha = if ($r -match '^\s*[tT]') { 1..$i } else { $r -split '[,; ]+' | Where-Object { $_ -match '^\d+$' } | ForEach-Object { [int]$_ } }
        # reinício sempre por último
        $escolha = $escolha | Where-Object { $_ -ge 1 -and $_ -le $i } | Select-Object -Unique |
            Sort-Object { $Script:Correcoes[$_ - 1].Descricao -like 'Reiniciar o computador*' }
        foreach ($n in $escolha) {
            $c = $Script:Correcoes[$n - 1]
            Log "Executando: $($c.Descricao)" 'Yellow'
            try { & $c.Acao; Log "  ação solicitada; confira mensagens e faça novo diagnóstico" 'Cyan' } catch { Log "  falha: $_" 'Red' }
        }
    }
    $Script:Relatorio.Clear()
    $arq = Exportar-Relatorio
    Log "Relatório salvo em: $arq" 'Cyan'
    if (Pergunta "Abrir o relatório agora?") { Start-Process $arq }
    Pausa
}

# =====================================================================
# 3. LIMPEZA (todos os perfis de usuário)
# =====================================================================
function Limpar-Pasta($caminho, [int]$diasMin = 0) {
    if (-not (Test-Path -LiteralPath $caminho -PathType Container)) { return 0 }
    $raiz = Get-Item -LiteralPath $caminho -Force -ErrorAction SilentlyContinue
    if (-not $raiz) { return 0 }
    for ($pai = $raiz; $null -ne $pai; $pai = $pai.Parent) {
        if ($pai.Attributes -band [IO.FileAttributes]::ReparsePoint) { Log "Pasta redirecionada ignorada: $caminho" 'Yellow'; return 0 }
    }
    $limite = (Get-Date).AddDays(-$diasMin)
    $liberado = 0L
    $pilha = New-Object 'System.Collections.Generic.Stack[string]'
    $pilha.Push($raiz.FullName)
    while ($pilha.Count -gt 0) {
        $dir = $pilha.Pop()
        foreach ($a in Get-ChildItem -LiteralPath $dir -Force -ErrorAction SilentlyContinue) {
            if ($a.Attributes -band [IO.FileAttributes]::ReparsePoint) { continue }
            if ($a.PSIsContainer) { $pilha.Push($a.FullName); continue }
            if ($diasMin -gt 0 -and $a.LastWriteTime -ge $limite) { continue }
            try { Remove-Item -LiteralPath $a.FullName -Force -ErrorAction Stop; $liberado += $a.Length } catch { }
        }
    }
    return $liberado
}
function Linha($descricao, $bytes) { Log ("  {0,-46} {1}" -f $descricao, (FormatTam $bytes)) 'Green' }

$Navegadores = @(
    @{ Nome = 'Google Chrome';  Proc = 'chrome';  Tipo = 'Chromium'; Rel = 'AppData\Local\Google\Chrome\User Data' }
    @{ Nome = 'Microsoft Edge'; Proc = 'msedge';  Tipo = 'Chromium'; Rel = 'AppData\Local\Microsoft\Edge\User Data' }
    @{ Nome = 'Brave';          Proc = 'brave';   Tipo = 'Chromium'; Rel = 'AppData\Local\BraveSoftware\Brave-Browser\User Data' }
    @{ Nome = 'Firefox';        Proc = 'firefox'; Tipo = 'Firefox';  Rel = 'AppData\Local\Mozilla\Firefox\Profiles' }
)
# Verifica todos os ancestrais antes de enumerar ou apagar dados de navegador.
function Test-PastaNavegadorSegura($caminho) {
    $raiz = Get-Item -LiteralPath $caminho -Force -ErrorAction SilentlyContinue
    if (-not $raiz -or -not $raiz.PSIsContainer) { return $false }
    for ($pai = $raiz; $null -ne $pai; $pai = $pai.Parent) {
        if ($pai.Attributes -band [IO.FileAttributes]::ReparsePoint) { return $false }
    }
    return $true
}
function Remover-ArquivoNavegador($caminho) {
    if (-not (Test-PastaNavegadorSegura (Split-Path -Parent $caminho))) { return 0L }
    $arquivo = Get-Item -LiteralPath $caminho -Force -ErrorAction SilentlyContinue
    if (-not $arquivo -or $arquivo.PSIsContainer -or ($arquivo.Attributes -band [IO.FileAttributes]::ReparsePoint)) { return 0L }
    try {
        $tam = $arquivo.Length
        Remove-Item -LiteralPath $arquivo.FullName -Force -ErrorAction Stop
        return $tam
    } catch {
        Log "  Arquivo preservado (em uso ou sem acesso): $caminho" 'DarkYellow'
        return 0L
    }
}
function Remover-BancoNavegador($caminho) {
    $bytes = Remover-ArquivoNavegador $caminho
    # Não remover arquivos auxiliares de um banco que não pôde ser excluído.
    if (-not (Test-Path -LiteralPath $caminho)) {
        foreach ($sufixo in '-wal', '-shm', '-journal') {
            $bytes += Remover-ArquivoNavegador ($caminho + $sufixo)
        }
    }
    return $bytes
}
function Limpar-CacheNavegadores([bool]$cache = $true, [bool]$senhas = $false, [bool]$logins = $false) {
    if ($Automatico) { $senhas = $false; $logins = $false }
    if (-not ($cache -or $senhas -or $logins)) { return 0L }
    $total = 0L
    foreach ($nav in $Navegadores) {
        if (Get-Process -Name $nav.Proc -ErrorAction SilentlyContinue) {
            if (Pergunta "  $($nav.Nome) está aberto. Fechar agora para limpar? Salve seu trabalho antes") {
                Get-Process -Name $nav.Proc -ErrorAction SilentlyContinue | ForEach-Object { [void]$_.CloseMainWindow() }
                Start-Sleep -Seconds 4
            }
            if (Get-Process -Name $nav.Proc -ErrorAction SilentlyContinue) { Log "  $($nav.Nome): ignorado (em uso)" 'DarkYellow'; continue }
        }
        $bc = 0L; $bs = 0L; $bl = 0L
        foreach ($perfil in Get-PerfisUsuarios) {
            if (Get-Process -Name $nav.Proc -ErrorAction SilentlyContinue) { Log "  $($nav.Nome): processamento interrompido (aberto novamente)" 'DarkYellow'; break }
            $raiz = Join-Path $perfil.FullName $nav.Rel
            if ($nav.Tipo -eq 'Chromium') {
                if (-not (Test-PastaNavegadorSegura $raiz)) { continue }
                if ($cache) {
                    foreach ($x in 'ShaderCache', 'GrShaderCache', 'GraphiteDawnCache') { $bc += Limpar-Pasta (Join-Path $raiz $x) }
                }
                foreach ($p in Get-ChildItem -LiteralPath $raiz -Directory -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -eq 'Default' -or $_.Name -like 'Profile *' }) {
                    if (-not (Test-PastaNavegadorSegura $p.FullName)) { continue }
                    if ($cache) {
                        foreach ($x in 'Cache', 'Code Cache', 'GPUCache') { $bc += Limpar-Pasta (Join-Path $p.FullName $x) }
                    }
                    if ($senhas) {
                        foreach ($x in 'Login Data', 'Login Data For Account') { $bs += Remover-BancoNavegador (Join-Path $p.FullName $x) }
                    }
                    if ($logins) {
                        foreach ($x in 'Network\Cookies', 'Cookies') { $bl += Remover-BancoNavegador (Join-Path $p.FullName $x) }
                        $bl += Limpar-Pasta (Join-Path $p.FullName 'Session Storage')
                    }
                }
            } else {
                # Firefox: cache em Local, credenciais e cookies em Roaming.
                if ($cache -and (Test-PastaNavegadorSegura $raiz)) {
                    foreach ($p in Get-ChildItem -LiteralPath $raiz -Directory -Force -ErrorAction SilentlyContinue) {
                        if (-not (Test-PastaNavegadorSegura $p.FullName)) { continue }
                        foreach ($x in 'cache2', 'startupCache') { $bc += Limpar-Pasta (Join-Path $p.FullName $x) }
                    }
                }
                $roaming = Join-Path $perfil.FullName 'AppData\Roaming\Mozilla\Firefox\Profiles'
                if (($senhas -or $logins) -and (Test-PastaNavegadorSegura $roaming)) {
                    foreach ($p in Get-ChildItem -LiteralPath $roaming -Directory -Force -ErrorAction SilentlyContinue) {
                        if (-not (Test-PastaNavegadorSegura $p.FullName)) { continue }
                        if ($senhas) {
                            foreach ($x in 'logins.json', 'logins-backup.json') { $bs += Remover-ArquivoNavegador (Join-Path $p.FullName $x) }
                        }
                        if ($logins) { $bl += Remover-BancoNavegador (Join-Path $p.FullName 'cookies.sqlite') }
                    }
                }
            }
        }
        if ($cache) { Linha "Cache do $($nav.Nome) (todos os usuários)" $bc }
        if ($senhas) { Linha "Arquivos de senhas do $($nav.Nome)" $bs }
        if ($logins) { Linha "Cookies/sessões do $($nav.Nome)" $bl }
        $total += $bc + $bs + $bl
    }
    return $total
}

function Limpeza {
    Titulo "LIMPEZA DE ARQUIVOS DESNECESSÁRIOS"
    $antes = (Get-Volume -DriveLetter $env:SystemDrive[0]).SizeRemaining

    Titulo "LIMPEZA DE ARQUIVOS TEMPORÁRIOS"
    if (-not $Automatico) {
        Log "  Feche os aplicativos e instaladores antes de limpar as pastas TEMP." 'Yellow'
    }
    $limparTempWindows = Pergunta "1. Limpar a pasta TEMP do Windows?" $true
    $limparTempUsuarios = Pergunta "2. Limpar a pasta %TEMP% dos usuários?" $true
    $limparPrefetch = $false
    if (-not $Automatico) {
        Log "  PREFETCH: ajuda a acelerar a abertura dos programas." 'Yellow'
        Log "  Limpe somente em caso de necessidade; a abertura pode ficar mais lenta temporariamente." 'Yellow'
        $limparPrefetch = Pergunta "3. Limpar os arquivos PREFETCH (.pf)?" $false
    }
    $diasTemp = if ($Automatico) { 1 } else { 0 }
    $sufixoTemp = if ($Automatico) { ' (> 1 dia)' } else { ' (sem limite de idade)' }
    $t = 0L; $m = 0L; $w = 0L
    foreach ($p in Get-PerfisUsuarios) {
        if ($limparTempUsuarios) { $t += Limpar-Pasta (Join-Path $p.FullName 'AppData\Local\Temp') $diasTemp }
        # Preservar CrashDumps para diagnóstico.
        $w += Limpar-Pasta (Join-Path $p.FullName 'AppData\Local\Microsoft\Windows\INetCache')
        $explorerPath = Join-Path $p.FullName 'AppData\Local\Microsoft\Windows\Explorer'
        $raiz = Get-Item -LiteralPath $explorerPath -Force -ErrorAction SilentlyContinue
        if (-not $raiz -or -not $raiz.PSIsContainer) { continue }
        $redirecionada = $false
        for ($pai = $raiz; $null -ne $pai; $pai = $pai.Parent) {
            if ($pai.Attributes -band [IO.FileAttributes]::ReparsePoint) { $redirecionada = $true; break }
        }
        if ($redirecionada) { Log "Pasta redirecionada ignorada: $explorerPath" 'Yellow'; continue }
        foreach ($arquivo in Get-ChildItem -LiteralPath $explorerPath -Filter 'thumbcache_*.db' -File -Force -ErrorAction SilentlyContinue) {
            if ($arquivo.Attributes -band [IO.FileAttributes]::ReparsePoint) { continue }
            try {
                $tam = $arquivo.Length
                Remove-Item -LiteralPath $arquivo.FullName -Force -ErrorAction Stop
                $m += $tam
            } catch { Log "Miniatura preservada (em uso ou sem acesso): $($arquivo.Name)" 'DarkYellow' }
        }
    }
    if ($limparTempUsuarios) { Linha "Temporários dos usuários$sufixoTemp" $t }
    else { Log "  %TEMP% dos usuários preservado por escolha." 'Gray' }
    Log "  Despejos de travamento preservados" 'Gray'
    Linha "Cache de internet do sistema" $w
    Linha "Cache de miniaturas" $m
    if ($limparTempWindows) {
        Linha "Temporários do Windows$sufixoTemp" (Limpar-Pasta (Join-Path $env:SystemRoot 'Temp') $diasTemp)
    } else { Log "  TEMP do Windows preservado por escolha." 'Gray' }
    if ($limparPrefetch -and -not $Automatico) {
        $prefetchPath = Join-Path $env:SystemRoot 'Prefetch'
        $pfBytes = 0L
        if (Test-PastaNavegadorSegura $prefetchPath) {
            foreach ($pf in Get-ChildItem -LiteralPath $prefetchPath -Filter '*.pf' -File -Force -ErrorAction SilentlyContinue) {
                if ($pf.Attributes -band [IO.FileAttributes]::ReparsePoint) { continue }
                try {
                    $tam = $pf.Length
                    Remove-Item -LiteralPath $pf.FullName -Force -ErrorAction Stop
                    $pfBytes += $tam
                } catch { Log "  Prefetch preservado (em uso ou sem acesso): $($pf.Name)" 'DarkYellow' }
            }
            Linha "Prefetch (arquivos .pf)" $pfBytes
        } else { Log "  Pasta Prefetch inexistente ou redirecionada; ignorada." 'Yellow' }
    } else { Log "  Prefetch preservado (limpeza opcional e somente manual)." 'Gray' }
    Log 'Relatórios WER, logs CBS e cache do Windows Update preservados.' 'Gray'

    if (Get-Command Delete-DeliveryOptimizationCache -ErrorAction SilentlyContinue) {
        $do = (Get-DeliveryOptimizationStatus | Measure-Object -Property FileSize -Sum).Sum
        Delete-DeliveryOptimizationCache -Force
        Linha "Cache de Otimização de Entrega" $do
    }
    Clear-DnsClientCache
    Log "  Cache DNS limpo" 'Green'

    if (-not $Automatico) { Write-Host "" }
    # No modo automático: apenas cache; senhas e logins nunca são excluídos.
    Titulo "LIMPEZA DOS NAVEGADORES"
    Log "  Histórico e favoritos serão preservados. A exclusão de senhas locais é permanente." 'Yellow'
    Log "  A limpeza de cookies pode desconectar os usuários dos sites. A sincronização pode restaurar dados." 'Yellow'
    $apagarSenhas = Pergunta "1. Apagar senhas salvas dos navegadores de todos os usuários?" $false
    $apagarLogins = Pergunta "2. Apagar cookies e sessões de login dos navegadores de todos os usuários?" $false
    $apagarCache = Pergunta "3. Limpar cache e arquivos temporários dos navegadores de todos os usuários?" $true
    if ($apagarSenhas -or $apagarLogins -or $apagarCache) {
        [void](Limpar-CacheNavegadores $apagarCache $apagarSenhas $apagarLogins)
    }
    if (Pergunta "Esvaziar a Lixeira de todos os usuários? (exclusão PERMANENTE)") {
        Clear-RecycleBin -Force -ErrorAction SilentlyContinue
        Log "  Lixeira esvaziada" 'Green'
    }
    if (Pergunta "Limpar componentes antigos do Windows (DISM)? Libera vários GB, leva de 5 a 20 min") {
        Log "  Executando DISM /StartComponentCleanup..." 'Yellow'
        Dism.exe /Online /Cleanup-Image /StartComponentCleanup | Out-Null
        Log "  Componentes antigos removidos" 'Green'
    }

    $depois = (Get-Volume -DriveLetter $env:SystemDrive[0]).SizeRemaining
    Log ("ESPAÇO LIBERADO NO DISCO {0}: {1}" -f $env:SystemDrive, (FormatTam ([math]::Max([long]0, ([long]$depois - [long]$antes))))) 'Cyan'
    Pausa
}

# =====================================================================
# 4. OTIMIZAÇÃO PARA TRABALHO
# =====================================================================
function Otimizar {
    Titulo "OTIMIZAÇÃO DE DESEMPENHO PARA TRABALHO"
    Novo-PontoRestauracao
    if (Pergunta "Desativar Inicialização Rápida pelo registro?") { Desativar-FastStartup }
    $notebook = [bool](Get-CimInstance Win32_Battery)

    # Plano de energia
    $planoFile = Join-Path $BackupDir 'plano_energia.txt'
    $atual = ((powercfg /getactivescheme) -split '\s+') | Where-Object { $_ -match '^[0-9a-f-]{36}$' } | Select-Object -First 1
    if ($notebook) {
        Log "  Notebook: plano de energia mantido (Equilibrado preserva a bateria)" 'Gray'
    } else {
        if (-not (Test-Path $planoFile)) { Set-Content $planoFile $atual }
        $alto = '8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c'
        powercfg /setactive $alto | Out-Null
        if ($LASTEXITCODE -ne 0) {
            $novo = ((powercfg -duplicatescheme $alto) -split '\s+') | Where-Object { $_ -match '^[0-9a-f-]{36}$' } | Select-Object -First 1
            powercfg /setactive $novo | Out-Null
        }
        Log "  Plano de energia: Alto desempenho" 'Green'
    }

    # Sugestões, propagandas e instalação silenciosa de apps
    $cdm = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager'
    foreach ($v in 'SilentInstalledAppsEnabled', 'SystemPaneSuggestionsEnabled', 'SoftLandingEnabled',
                   'SubscribedContent-338388Enabled', 'SubscribedContent-338389Enabled', 'SubscribedContent-353694Enabled', 'SubscribedContent-353696Enabled') {
        Set-RegSeguro $cdm $v 0
    }
    Log "  Dicas, sugestões e instalação automática de apps patrocinados desativadas" 'Green'

    # Programas da inicialização abrem sem atraso
    Set-RegSeguro 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Serialize' 'StartupDelayInMSec' 0
    Log "  Atraso artificial na inicialização removido" 'Green'

    if (Pergunta "Reduzir animações e transparência do Windows? (sistema mais ágil em máquinas modestas)") {
        Set-RegSeguro 'HKCU:\Control Panel\Desktop\WindowMetrics' 'MinAnimate' '0' 'String'
        Set-RegSeguro 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'TaskbarAnimations' 0
        Set-RegSeguro 'HKCU:\Control Panel\Desktop' 'MenuShowDelay' '50' 'String'
        Set-RegSeguro 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' 'EnableTransparency' 0
        Log "  Animações e transparência reduzidas" 'Green'
    }
    if (Pergunta "Impedir que apps da Microsoft Store rodem em segundo plano?") {
        Set-RegSeguro 'HKCU:\Software\Microsoft\Windows\CurrentVersion\BackgroundAccessApplications' 'GlobalUserDisabled' 1
        Set-RegSeguro 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Search' 'BackgroundAppGlobalToggle' 0
        Log "  Apps da Store em segundo plano bloqueados" 'Green'
    }

    Log "Otimizando unidades (TRIM em SSD / desfragmentação em HD)..." 'Yellow'
    Get-Volume | Where-Object { $_.DriveLetter -and $_.DriveType -eq 'Fixed' } | ForEach-Object { Optimize-Volume -DriveLetter $_.DriveLetter }
    Log "  Solicitações de otimização encerradas; confira eventuais erros." 'Cyan'
    Log "Concluído. Reinicie o computador. Para desfazer: opção 10." 'Cyan'
    Pausa
}

# =====================================================================
# 5. INICIALIZAÇÃO
# =====================================================================
# Inventário de inicialização clássica do usuário que executa a ferramenta.
# StartupApproved complementa as entradas Run e os atalhos da pasta Startup.
function Get-EstadoInicializacao {
    param([string]$Hive, [string]$Tipo, [string]$Nome)
    $base = "$Hive\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved"
    try {
        $root = Get-Item -LiteralPath $Hive -ErrorAction Stop
        $key = Get-Item -LiteralPath "$base\$Tipo" -ErrorAction Stop
        $bytes = $key.GetValue($Nome, $null)
        if ($null -eq $bytes) { return 'Habilitado' }
        if ($bytes -isnot [byte[]] -or $bytes.Length -lt 1) { return 'Indeterminado' }
        switch ([int]$bytes[0]) {
            2 { return 'Habilitado' }
            3 { return 'Desabilitado' }
            6 { return 'Habilitado' }
            7 { return 'Desabilitado' }
            default { return 'Indeterminado' }
        }
    } catch {
        if ($_.CategoryInfo.Category -eq 'ObjectNotFound') { return 'Habilitado' }
        return 'Indeterminado'
    }
}

function Get-ProgramasInicializacao {
    $locais = @(
        @{ Hive='HKCU:'; Path='HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'; Tipo='Run'; Usuario='Usuário atual' },
        @{ Hive='HKLM:'; Path='HKLM:\Software\Microsoft\Windows\CurrentVersion\Run'; Tipo='Run'; Usuario='Todos os usuários' }
    )
    if ([Environment]::Is64BitOperatingSystem -and [Environment]::Is64BitProcess) {
        $locais += @{ Hive='HKLM:'; Path='HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Run'; Tipo='Run32'; Usuario='Todos os usuários' }
    }
    foreach ($loc in $locais) {
        try { $key = Get-Item -LiteralPath $loc.Path -ErrorAction Stop } catch { continue }
        foreach ($nome in $key.GetValueNames()) {
            if (-not $nome) { continue }
            $estado = Get-EstadoInicializacao -Hive $loc.Hive -Tipo $loc.Tipo -Nome $nome
            [pscustomobject]@{ Name=$nome; Location=$loc.Path; User=$loc.Usuario; Estado=$estado }
        }
    }
    $pastas = @(
        @{ Hive='HKCU:'; Path=[Environment]::GetFolderPath('Startup'); Usuario='Usuário atual' },
        @{ Hive='HKLM:'; Path=[Environment]::GetFolderPath('CommonStartup'); Usuario='Todos os usuários' }
    )
    foreach ($loc in $pastas) {
        if (-not $loc.Path) { continue }
        foreach ($arq in Get-ChildItem -LiteralPath $loc.Path -File -ErrorAction SilentlyContinue) {
            if ($arq.Name -eq 'desktop.ini') { continue }
            $estado = Get-EstadoInicializacao -Hive $loc.Hive -Tipo 'StartupFolder' -Nome $arq.Name
            [pscustomobject]@{ Name=$arq.Name; Location=$loc.Path; User=$loc.Usuario; Estado=$estado }
        }
    }
}

function Inicializacao {
    Titulo "PROGRAMAS QUE ABREM COM O WINDOWS"
    $itens = @(Get-ProgramasInicializacao | Sort-Object Name)
    $i = 0
    foreach ($s in $itens) {
        $i++
        $cor = if ($s.Estado -eq 'Habilitado') { 'Green' } elseif ($s.Estado -eq 'Desabilitado') { 'Gray' } else { 'Yellow' }
        Log ("  {0,2}. [{1}] {2} | {3}" -f $i, $s.Estado, $s.Name, $s.User) $cor
    }
    Log ("Habilitados: {0} | Desabilitados: {1} | Indeterminados: {2}" -f @($itens | Where-Object Estado -eq 'Habilitado').Count, @($itens | Where-Object Estado -eq 'Desabilitado').Count, @($itens | Where-Object Estado -eq 'Indeterminado').Count) 'Cyan'
    Log 'Escopo: entradas Run e pastas de inicialização; aplicativos empacotados, serviços e tarefas agendadas não incluídos.' 'Gray' 
    if ($Automatico) { return }
    Write-Host ""
    Write-Host "Mantenha: antivírus, VPN corporativa, agentes de gestão/inventário e drivers." -ForegroundColor Yellow
    Write-Host "Desative somente aplicativos reconhecidos e dispensáveis." -ForegroundColor Yellow
    do {
        Write-Host ""
        Write-Host '  1 - Desativar ou reativar programas (Configurações do Windows)' -ForegroundColor White
        Write-Host '  2 - Gerenciador de Tarefas (aba Inicializar aplicativos)' -ForegroundColor White
        Write-Host '  3 - Desativar Inicialização Rápida (preserva hibernação)' -ForegroundColor White
        Write-Host '  0 - Voltar ao menu' -ForegroundColor White
        $op = Read-Host 'Escolha uma opção'
        switch ($op) {
            '1' { try { Start-Process 'ms-settings:startupapps' -ErrorAction Stop; Log 'Configurações abertas: use os interruptores para desativar ou reativar aplicativos.' 'Cyan' } catch { Log 'Configurações indisponíveis. Use a opção 2.' 'Yellow' } }
            '2' { try { Start-Process taskmgr.exe -ArgumentList '/0 /startup' -ErrorAction Stop; Log 'Selecione Inicializar aplicativos e use Habilitar ou Desabilitar.' 'Cyan' } catch { Log "Falha ao abrir Gerenciador de Tarefas: $_" 'Yellow' } }
            '3' { if (Pergunta 'Desativar Inicialização Rápida pelo registro?') { Desativar-FastStartup } }
            '0' { }
            default { Log 'Opção inválida.' 'Yellow' }
        }
    } while ($op -ne '0')
}

# =====================================================================
# 6. REDE
# =====================================================================
function Rede {
    Titulo "DIAGNÓSTICO AVANÇADO DE REDE"
    try {
        foreach ($n in Get-NetIPConfiguration -ErrorAction Stop | Where-Object { $_.NetAdapter.Status -eq 'Up' }) {
            $tipo = if ($n.NetAdapter.HardwareInterface -eq $true) { 'físico' } else { 'virtual ou lógico' }
            Log ("Adaptador {0} ({1}): IP {2}" -f $n.InterfaceAlias, $tipo, ($n.IPv4Address.IPAddress -join ', ')) 'White'
            $gateways = @($n.IPv4DefaultGateway | ForEach-Object { $_.NextHop } | Where-Object { $_ -and $_ -ne '0.0.0.0' } | Select-Object -Unique)
            if (-not $gateways.Count) { Log '  Sem gateway IPv4 válido; teste ICMP ignorado.' 'Yellow' }
            foreach ($gw in $gateways) {
                try {
                    $okGw = Test-Connection -ComputerName $gw -Count 2 -Quiet -ErrorAction Stop
                    if ($okGw) { Log "  Gateway ${gw}: responde ao ICMP." 'Green' }
                    else { Log "  Gateway ${gw}: sem resposta ICMP (possível bloqueio por firewall)." 'Yellow' }
                } catch { Log "  Gateway ${gw}: teste ICMP indisponível ($($_.Exception.Message))." 'Yellow' }
            }
            Log ("  DNS: {0}" -f (($n.DNSServer.ServerAddresses | Select-Object -Unique) -join ', '))
        }
    } catch { Log "Falha ao consultar adaptadores: $($_.Exception.Message)" 'Red' }
    $dns = $false
    try { $dns = [bool](Resolve-DnsName 'www.microsoft.com' -DnsOnly -ErrorAction Stop) } catch { Log "Detalhe DNS: $($_.Exception.Message)" 'Yellow' }
    Log ("Resolução de nomes (DNS): {0}" -f $(if ($dns) { 'OK' } else { 'FALHOU' })) $(if ($dns) { 'Green' } else { 'Red' })
    $web = $false
    try { $web = Test-NetConnection -ComputerName 'www.microsoft.com' -Port 443 -InformationLevel Quiet -WarningAction SilentlyContinue -ErrorAction Stop } catch { Log "Detalhe TCP: $($_.Exception.Message)" 'Yellow' }
    Log ("Conectividade TCP/443 (Microsoft): {0}" -f $(if ($web) { 'OK' } else { 'FALHOU' })) $(if ($web) { 'Green' } else { 'Red' })
    if ($dns -and $web) { Log 'DNS e TCP/443 funcionam. A ausência de resposta ICMP, isoladamente, não indica falha de conexão.' 'Green' }
    else { Log 'Verifique DNS, rotas, firewall e conectividade; o teste usa um destino específico.' 'Yellow' }
    Log 'Diagnóstico sem alterações na rede. Para reparos, utilize a opção 21.' 'Cyan'
    Pausa
}

function Reparar-ConexaoRede {
    if ($Automatico) { return }
    while ($true) {
        Titulo 'REPARO DA CONEXÃO DE REDE'
        Write-Host '   01 - Limpar cache DNS'
        Write-Host '   02 - Resetar Winsock'
        Write-Host '   03 - Resetar pilha TCP/IP'
        Write-Host '   04 - Resetar Winsock e TCP/IP'
        Write-Host '   05 - Executar diagnóstico de rede'
        Write-Host '   00 - Voltar ao menu principal'
        $op = (Read-Host 'Escolha uma opção').Trim()
        if ($op -in '0','00') { return }
        try {
            switch ($op) {
                {$_ -in '1','01'} {
                    if (Pergunta 'Limpar cache DNS?') { Clear-DnsClientCache -ErrorAction Stop; Log 'Cache DNS limpo.' 'Green' }
                    Pausa
                }
                {$_ -in '2','02','3','03','4','04'} {
                    Log 'ATENÇÃO: o reset pode interromper a rede, alterar configurações IP estáticas e exigir reinicialização. Não execute por acesso remoto.' 'Yellow'
                    if (Pergunta 'Confirma o reset selecionado?') {
                        $falha = $false
                        if ($op -in '2','02','4','04') {
                            $saida = & netsh.exe winsock reset 2>&1
                            $rc = $LASTEXITCODE
                            foreach ($linha in $saida) { Log ([string]$linha) }
                            if ($rc -ne 0) { $falha = $true; Log "Falha no reset Winsock (código $rc)." 'Red' }
                        }
                        if ($op -in '3','03','4','04') {
                            $saida = & netsh.exe int ip reset 2>&1
                            $rc = $LASTEXITCODE
                            foreach ($linha in $saida) { Log ([string]$linha) }
                            if ($rc -ne 0) { $falha = $true; Log "Falha no reset TCP/IP (código $rc)." 'Red' }
                        }
                        if ($falha) { Log 'Reset com falhas; confira o log antes de prosseguir.' 'Red' }
                        else { Log 'Comandos finalizados. Confira as mensagens acima e reinicie o computador quando possível.' 'Cyan' }
                    }
                    Pausa
                }
                {$_ -in '5','05'} { Rede }
                default { Log 'Opção inválida.' 'Yellow' }
            }
        } catch { Log "Falha no reparo: $($_.Exception.Message)" 'Red'; Pausa }
    }
}

# =====================================================================
# 7. REPARO DO WINDOWS
# =====================================================================
function Reparo {
    Titulo "VERIFICAÇÃO E REPARO DO WINDOWS"
    Write-Host "Corrige arquivos de sistema corrompidos e verifica o disco. Leva de 10 a 30 minutos." -ForegroundColor Yellow
    if (-not (Pergunta "Continuar?")) { return }
    Log "Etapa 1/3: DISM RestoreHealth..." 'Yellow'; Dism.exe /Online /Cleanup-Image /RestoreHealth
    Log "DISM: código de saída $LASTEXITCODE"
    Log "Etapa 2/3: SFC /scannow..." 'Yellow'; sfc.exe /scannow
    Log "SFC: código de saída $LASTEXITCODE"
    Log "Etapa 3/3: verificação do disco (online, sem reiniciar)..." 'Yellow'; chkdsk.exe $env:SystemDrive /scan
    Log "CHKDSK: código de saída $LASTEXITCODE"
    Log "Etapas encerradas; confira os códigos de saída e mensagens acima." 'Cyan'
    Pausa
}

# =====================================================================
# 8. ATUALIZAÇÕES DO WINDOWS E DRIVERS
# =====================================================================
function Atualizacoes-Gerais {
    Titulo "ATUALIZAÇÕES DO WINDOWS E DRIVERS"
    Log "Procurando atualizações (usa o servidor configurado na empresa, ex.: WSUS/Intune)..." 'Yellow'
    try {
        $sessao = New-Object -ComObject Microsoft.Update.Session
        $res = $sessao.CreateUpdateSearcher().Search("IsInstalled=0 and IsHidden=0")
    } catch { Log "Não foi possível consultar o Windows Update: $($_.Exception.Message)" 'Red'; Pausa; return }

    if ($res.Updates.Count -eq 0) { Log "O computador está em dia." 'Green'; Pausa; return }
    $lista = @(); for ($i = 0; $i -lt $res.Updates.Count; $i++) { $lista += $res.Updates.Item($i) }
    $i = 0
    foreach ($u in $lista) {
        $i++
        $tipo = if ($u.Type -eq 2) { "Driver/$($u.DriverClass)" } else { 'Windows' }
        Log ("  {0,2}. [{1}] {2}" -f $i, $tipo, $u.Title)
    }
    Write-Host ""
    if (-not (Pergunta "Instalar estas $($lista.Count) atualizações?")) { return }
    Novo-PontoRestauracao
    $col = New-Object -ComObject Microsoft.Update.UpdateColl
    foreach ($u in $lista) { if (-not $u.EulaAccepted) { $u.AcceptEula() }; [void]$col.Add($u) }
    try {
        Log "Baixando..." 'Yellow'
        $dl = $sessao.CreateUpdateDownloader(); $dl.Updates = $col; [void]$dl.Download()
        Log "Instalando (não desligue o computador)..." 'Yellow'
        $inst = $sessao.CreateUpdateInstaller(); $inst.Updates = $col
        $r = $inst.Install()
        for ($i = 0; $i -lt $col.Count; $i++) {
            $cod = $r.GetUpdateResult($i).ResultCode
            $txt = switch ($cod) { 2 { 'OK' } 3 { 'OK com avisos' } 4 { 'FALHOU' } 5 { 'cancelado' } default { "código $cod" } }
            Log ("  [{0}] {1}" -f $txt, $col.Item($i).Title) $(if ($cod -in 2, 3) { 'Green' } else { 'Red' })
        }
        if ($r.RebootRequired) { Log "Reinicie o computador para concluir." 'Cyan' }
    } catch { Log "Erro na instalação: $($_.Exception.Message)" 'Red' }
    Pausa
}


function Get-DispositivosDriverProblema {
    $presentes = @(Get-CimInstance Win32_PnPEntity -ErrorAction Stop | Where-Object { $_.Present -ne $false -and $_.ConfigManagerErrorCode -ne 0 -and $_.ConfigManagerErrorCode -ne 22 })
    foreach ($d in $presentes) {
        [pscustomobject]@{ Nome = $d.Name; Codigo = $d.ConfigManagerErrorCode; IDs = @($d.HardwareID | Where-Object { $_ }); Compativeis = @($d.CompatibleID | Where-Object { $_ }); Instancia = $d.PNPDeviceID }
    }
}
function Mostrar-DispositivosDriver($lista) {
    for ($i=0; $i -lt $lista.Count; $i++) {
        $d=$lista[$i]
        Log ('[{0}] {1} - código {2}' -f ($i+1),$d.Nome,$d.Codigo) 'Yellow'
        foreach ($id in $d.IDs) { Log "    Hardware ID: $id" 'Gray' }
    }
}
function Buscar-DriversWU {
    Titulo 'DRIVERS AUSENTES OU COM FALHAS - WINDOWS UPDATE'
    try {
        $disp=@(Get-DispositivosDriverProblema)
        if (-not $disp.Count) { Log 'Nenhum dispositivo com problema detectado.' 'Green'; Pausa; return }
        Mostrar-DispositivosDriver $disp
        $ids=@($disp | ForEach-Object { $_.IDs; $_.Compativeis } | Where-Object { $_ })
        $sessao=New-Object -ComObject Microsoft.Update.Session
        Log 'Consultando serviço de atualização configurado no Windows...' 'Yellow'
        $res=$sessao.CreateUpdateSearcher().Search("IsInstalled=0 and IsHidden=0 and Type='Driver'")
        $lista=@()
        for ($i=0; $i -lt $res.Updates.Count; $i++) {
            $u=$res.Updates.Item($i)
            if ($u.DriverHardwareID -and $ids -contains $u.DriverHardwareID) { $lista += $u }
        }
        if (-not $lista.Count) { Log 'Nenhum driver correspondente localizado. Use as opções 02, 03 ou 04.' 'Yellow'; Pausa; return }
        for ($i=0; $i -lt $lista.Count; $i++) { Log ('[{0}] {1} - {2}' -f ($i+1),$lista[$i].Title,$lista[$i].DriverHardwareID) 'Green' }
        $escolha=Read-Host 'Número de um driver para instalar (0 cancela)'
        $n=0
        if (-not [int]::TryParse($escolha,[ref]$n) -or $n -lt 1 -or $n -gt $lista.Count) { return }
        $u=$lista[$n-1]
        if (-not (Pergunta "Instalar $($u.Title)?")) { return }
        Novo-PontoRestauracao
        if (-not $u.EulaAccepted) { $u.AcceptEula() }
        $col=New-Object -ComObject Microsoft.Update.UpdateColl
        [void]$col.Add($u)
        $dl=$sessao.CreateUpdateDownloader(); $dl.Updates=$col; $r=$dl.Download()
        if (-not $u.IsDownloaded) { throw "Download não concluído (código $($r.ResultCode))." }
        $inst=$sessao.CreateUpdateInstaller(); $inst.Updates=$col; $r=$inst.Install()
        Log "Resultado da instalação: $($r.ResultCode) (2=sucesso, 3=avisos, 4=falha, 5=cancelado)" 'Cyan'
        if ($r.RebootRequired) { Log 'Reinicie antes de confirmar a correção.' 'Yellow' }
        else { $restantes=@(Get-DispositivosDriverProblema); if ($restantes.Count) { Mostrar-DispositivosDriver $restantes } else { Log 'Nenhum dispositivo com problema detectado após instalação.' 'Green' } }
    } catch { Log "Falha: $($_.Exception.Message)" 'Red' }
    Pausa
}
function Buscar-DriverNavegador([string]$modo) {
    Titulo 'PESQUISA DE DRIVERS POR HARDWARE ID'
    try {
        $disp=@(Get-DispositivosDriverProblema)
        if (-not $disp.Count) { Log 'Nenhum dispositivo com problema detectado.' 'Green'; Pausa; return }
        Mostrar-DispositivosDriver $disp
        $n=0; $entrada=Read-Host 'Número do dispositivo (0 cancela)'
        if (-not [int]::TryParse($entrada,[ref]$n) -or $n -lt 1 -or $n -gt $disp.Count) { return }
        $d=$disp[$n-1]; if (-not $d.IDs.Count) { Log 'Hardware ID indisponível.' 'Yellow'; Pausa; return }
        $id=[string]$d.IDs[0]
        for ($i=0; $i -lt $d.IDs.Count; $i++) { Log ('[{0}] {1}' -f ($i+1),$d.IDs[$i]) }
        $entrada=Read-Host 'Selecione o ID (ENTER = primeiro)'
        if ($entrada) { $n=0; if (-not [int]::TryParse($entrada,[ref]$n) -or $n -lt 1 -or $n -gt $d.IDs.Count) { return }; $id=[string]$d.IDs[$n-1] }
        $q=[uri]::EscapeDataString($id)
        if ($modo -eq 'catalogo') { $url="https://www.catalog.update.microsoft.com/Search.aspx?q=$q" }
        elseif ($modo -eq 'fabricante') {
            $pc=Get-CimInstance Win32_ComputerSystem -ErrorAction Stop
            $fabricante=[string]$pc.Manufacturer
            $dominios=@{'Dell'='dell.com';'HP'='hp.com';'Hewlett-Packard'='hp.com';'Lenovo'='lenovo.com';'ASUS'='asus.com';'Acer'='acer.com';'Gigabyte'='gigabyte.com';'MSI'='msi.com';'Intel'='intel.com';'Realtek'='realtek.com';'NVIDIA'='nvidia.com';'AMD'='amd.com'}
            $dom=''; foreach ($marca in $dominios.Keys) { if ($fabricante -like "*$marca*") { $dom=$dominios[$marca]; break } }
            Log "Fabricante/modelo do computador: $fabricante / $($pc.Model)" 'Cyan'
            $termo=if ($dom) { "site:$dom $($pc.Model) drivers $id" } else { "$fabricante $($pc.Model) official support drivers $id" }
            $url='https://www.google.com/search?q='+[uri]::EscapeDataString($termo)
            Log 'Pesquisa direcionada ao suporte do fabricante; confirme o domínio oficial.' 'Yellow'
        } else { $url='https://www.google.com/search?q='+[uri]::EscapeDataString('"'+$id+'" driver') }
        Log "Abrir: $url" 'Cyan'
        Log 'Confira modelo, versão e arquitetura do Windows. Não instale drivers de fontes desconhecidas.' 'Yellow'
        if (Pergunta 'Abrir pesquisa no navegador?') { Start-Process $url -ErrorAction Stop }
    } catch { Log "Falha: $($_.Exception.Message)" 'Red' }
    Pausa
}
function Atualizacoes {
    if ($Automatico) { return }
    while ($true) {
        Titulo 'ATUALIZAÇÕES DO WINDOWS E DRIVERS'
        Write-Host '   01 - Buscar drivers pelo Windows Update'
        Write-Host '   02 - Buscar pelo Microsoft Update Catalog'
        Write-Host '   03 - Buscar no site oficial do fabricante'
        Write-Host '   04 - Pesquisar na internet pelo Hardware ID'
        Write-Host '   05 - Identificar dispositivos com problemas'
        Write-Host '   06 - Atualizações gerais do Windows'
        Write-Host '   00 - Voltar ao menu principal'
        $op=(Read-Host 'Escolha uma opção').Trim()
        switch ($op) {
            {$_ -in '1','01'} { Buscar-DriversWU }
            {$_ -in '2','02'} { Buscar-DriverNavegador 'catalogo' }
            {$_ -in '3','03'} { Buscar-DriverNavegador 'fabricante' }
            {$_ -in '4','04'} { Buscar-DriverNavegador 'internet' }
            {$_ -in '5','05'} { try { $d=@(Get-DispositivosDriverProblema); if ($d.Count) { Mostrar-DispositivosDriver $d } else { Log 'Nenhum dispositivo com problema detectado.' 'Green' } } catch { Log $_.Exception.Message 'Red' }; Pausa }
            {$_ -in '6','06'} { Atualizacoes-Gerais }
            {$_ -in '0','00'} { return }
        }
    }
}

# =====================================================================
# 9. MANUTENÇÃO COMPLETA
# =====================================================================
function ManutencaoCompleta {
    Limpeza
    if (-not $Automatico) { Otimizar }
    Diagnostico
}

# =====================================================================
# 10. DESFAZER
# =====================================================================
function Desfazer {
    Titulo "DESFAZER OTIMIZAÇÕES"
    $backup = @(Get-Backup)
    $planoFile = Join-Path $BackupDir 'plano_energia.txt'
    if (-not $backup -and -not (Test-Path $planoFile)) { Log "Nenhum backup encontrado. Nada a desfazer." 'Yellow'; Pausa; return }
    if (-not (Pergunta "Restaurar as configurações originais?")) { return }
    try {
    foreach ($b in $backup) {
        if ($b.Existed) {
            $valor = $b.Value
            if ($b.Type -eq 'DWord') { $valor = [int64]$b.Value; if ($valor -gt [int32]::MaxValue) { $valor = [int32]($valor - 4294967296) } }
            New-ItemProperty -Path $b.Path -Name $b.Name -Value $valor -PropertyType $b.Type -Force -ErrorAction Stop | Out-Null
        } else {
            if ((Test-Path $b.Path) -and ((Get-Item $b.Path -ErrorAction Stop).GetValueNames() -contains $b.Name)) { Remove-ItemProperty -Path $b.Path -Name $b.Name -Force -ErrorAction Stop }
        }
        Log "  restaurado: $($b.Path)\$($b.Name)" 'Green'
    }
    if (Test-Path $planoFile) {
        powercfg /setactive (Get-Content $planoFile).Trim()
        if ($LASTEXITCODE -ne 0) { throw "Falha ao restaurar plano de energia" }
        Remove-Item $planoFile -Force -ErrorAction Stop
        Log "  Plano de energia original restaurado" 'Green'
    }
    if (Test-Path $BackupFile) { Move-Item $BackupFile (Join-Path $BackupDir ("registro_restaurado_{0:yyyyMMdd_HHmm}.json" -f (Get-Date))) -Force }
    } catch { Log "Restauração incompleta; backup mantido: $_" 'Red'; Pausa; return }
    Log "Restauração solicitada; confira eventuais erros. Reinicie o computador." 'Cyan'
    Pausa
}

# =====================================================================
# MODO AUTOMÁTICO (sem perguntas - para tarefa agendada / GPO / RMM)

# =====================================================================
# FUNÇÕES ADICIONAIS v2.2.4
# =====================================================================
# Tema local da janela: não altera perfil do Terminal nem registro do Windows.
function Aplicar-TemaConsole {
    if (-not $script:TemaInicializado) {
        $script:TemaInicializado = $true
        try {
            if (-not ('SuporteTI.ConsoleTheme' -as [type])) {
                Add-Type -ErrorAction Stop -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
namespace SuporteTI {
 public static class ConsoleTheme {
  [StructLayout(LayoutKind.Sequential)] public struct Coord { public short X,Y; }
  [StructLayout(LayoutKind.Sequential)] public struct Rect { public short Left,Top,Right,Bottom; }
  [StructLayout(LayoutKind.Sequential)] public struct Info {
   public uint cbSize; public Coord Size,Cursor; public ushort Attributes;
   public Rect Window; public Coord MaxWindow; public ushort PopupAttributes;
   [MarshalAs(UnmanagedType.Bool)] public bool Fullscreen;
   [MarshalAs(UnmanagedType.ByValArray,SizeConst=16)] public uint[] Colors;
  }
  [StructLayout(LayoutKind.Sequential,CharSet=CharSet.Unicode)] public struct Font {
   public uint cbSize,Index; public Coord Size; public uint Family,Weight;
   [MarshalAs(UnmanagedType.ByValTStr,SizeConst=32)] public string Face;
  }
  [DllImport("kernel32.dll")] static extern IntPtr GetStdHandle(int n);
  [DllImport("kernel32.dll",SetLastError=true)] static extern bool GetConsoleScreenBufferInfoEx(IntPtr h,ref Info i);
  [DllImport("kernel32.dll",SetLastError=true)] static extern bool SetConsoleScreenBufferInfoEx(IntPtr h,ref Info i);
  [DllImport("kernel32.dll",SetLastError=true,CharSet=CharSet.Unicode)] static extern bool GetCurrentConsoleFontEx(IntPtr h,bool max,ref Font f);
  [DllImport("kernel32.dll",SetLastError=true,CharSet=CharSet.Unicode)] static extern bool SetCurrentConsoleFontEx(IntPtr h,bool max,ref Font f);
  static uint RGB(uint r,uint g,uint b) { return r|(g<<8)|(b<<16); }
  public static bool Apply() {
   IntPtr h=GetStdHandle(-11);
   Info i=new Info(); i.cbSize=(uint)Marshal.SizeOf(typeof(Info)); i.Colors=new uint[16];
   bool palette=false;
   if(GetConsoleScreenBufferInfoEx(h,ref i)) {
    i.Colors[1]=RGB(0,2,104); i.Colors[11]=RGB(0,250,253);
    i.Colors[10]=RGB(0,255,0); i.Colors[14]=RGB(255,255,0);
    i.Colors[15]=RGB(255,255,255); i.Colors[7]=RGB(238,238,238);
    i.Colors[12]=RGB(255,90,90); i.Colors[3]=RGB(0,205,230);
    i.Window.Right++; i.Window.Bottom++;
    palette=SetConsoleScreenBufferInfoEx(h,ref i);
   }
   Font f=new Font(); f.cbSize=(uint)Marshal.SizeOf(typeof(Font));
   if(GetCurrentConsoleFontEx(h,false,ref f)) {
    f.Face="Consolas"; f.Size.X=0; f.Size.Y=22; f.Weight=700; f.Family=54;
    SetCurrentConsoleFontEx(h,false,ref f);
   }
   return palette;
  }
 }
}
'@
            }
            [void][SuporteTI.ConsoleTheme]::Apply()
        } catch { }
    }
    try {
        $Host.UI.RawUI.BackgroundColor = [ConsoleColor]::DarkBlue
        $Host.UI.RawUI.ForegroundColor = [ConsoleColor]::White
        $Host.UI.RawUI.WindowTitle = 'SUPORTE DE TI - v2.2.4'
        [Console]::BackgroundColor = [ConsoleColor]::DarkBlue
        [Console]::ForegroundColor = [ConsoleColor]::White
    } catch { }
    Clear-Host
}

function Mostrar-Logo {
    Write-Host "" 
    Write-Host "   ███████╗██╗   ██╗██████╗  ██████╗ ██████╗ ████████╗███████╗    ██████╗ ███████╗    ████████╗██╗" -ForegroundColor Cyan
    Write-Host "   ██╔════╝██║   ██║██╔══██╗██╔═══██╗██╔══██╗╚══██╔══╝██╔════╝    ██╔══██╗██╔════╝    ╚══██╔══╝██║" -ForegroundColor Cyan
    Write-Host "   ███████╗██║   ██║██████╔╝██║   ██║██████╔╝   ██║   █████╗      ██║  ██║█████╗         ██║   ██║" -ForegroundColor Cyan
    Write-Host "   ╚════██║██║   ██║██╔═══╝ ██║   ██║██╔══██╗   ██║   ██╔══╝      ██║  ██║██╔══╝         ██║   ██║" -ForegroundColor Cyan
    Write-Host "   ███████║╚██████╔╝██║     ╚██████╔╝██║  ██║   ██║   ███████╗    ██████╔╝███████╗       ██║   ██║" -ForegroundColor Cyan
    Write-Host "   ╚══════╝ ╚═════╝ ╚═╝      ╚═════╝ ╚═╝  ╚═╝   ╚═╝   ╚══════╝    ╚═════╝ ╚══════╝       ╚═╝   ╚═╝" -ForegroundColor Cyan
    Write-Host "                                 Central de Diagnóstico, Reparo e Manutenção  v2.2.4" -ForegroundColor Cyan
    Write-Host ('─' * 96) -ForegroundColor Cyan
}

function Abrir-FerramentaAdmin([string]$Arquivo,[string]$Args='') {
    try {
        if ($Args) { Start-Process -FilePath $Arquivo -ArgumentList $Args | Out-Null }
        else { Start-Process -FilePath $Arquivo | Out-Null }
        Log "Ferramenta aberta: $Arquivo $Args" 'Green'
    } catch {
        Log "Falha ao abrir ${Arquivo}: $($_.Exception.Message)" 'Red'
    }
    Pausa
}

function Diagnostico-ArmazenamentoAvancado {
    Titulo 'DIAGNÓSTICO AVANÇADO DE ARMAZENAMENTO'
    try {
        $disks = @(Get-Disk -ErrorAction Stop)
        foreach ($d in $disks) {
            Log ("Disco {0}: {1} | {2} | {3:N2} GB | Saúde: {4} | Operação: {5}" -f $d.Number, $d.FriendlyName, $d.BusType, ($d.Size/1GB), $d.HealthStatus, $d.OperationalStatus) 'Gray'
        }
    } catch { Log "Get-Disk indisponível: $($_.Exception.Message)" 'Yellow' }
    try {
        $pd = @(Get-PhysicalDisk -ErrorAction Stop)
        foreach ($p in $pd) {
            Log ("PhysicalDisk {0}: mídia={1} saúde={2} operação={3}" -f $p.FriendlyName, $p.MediaType, $p.HealthStatus, $p.OperationalStatus) 'Gray'
            try {
                $rel = $p | Get-StorageReliabilityCounter -ErrorAction Stop
                Log ("  Temperatura={0} | Wear={1} | ReadErrorsUncorrected={2} | WriteErrorsUncorrected={3}" -f $rel.Temperature, $rel.Wear, $rel.ReadErrorsUncorrected, $rel.WriteErrorsUncorrected) 'DarkGray'
            } catch { Log "  Contadores SMART/Storage indisponíveis para este disco." 'DarkYellow' }
        }
    } catch { Log "Get-PhysicalDisk indisponível: $($_.Exception.Message)" 'Yellow' }
    try {
        Get-Volume | Sort-Object DriveLetter | ForEach-Object {
            if ($_.DriveLetter) {
                Log ("Volume {0}: {1} | Sistema={2} | Livre={3} de {4}" -f $_.DriveLetter, $_.FileSystemLabel, $_.FileSystem, (FormatTam $_.SizeRemaining), (FormatTam $_.Size)) 'Gray'
            }
        }
    } catch {}
    if (Pergunta 'Deseja executar CHKDSK /scan em uma unidade agora?') {
        $drv = Read-Host 'Digite a letra da unidade (ex.: C)'
        if ($drv) {
            if ($drv -match "^[A-Za-z]$") { & chkdsk.exe "${drv}:" /scan } else { Log "Unidade inválida." "Yellow" }
        }
    }
    Pausa
}

function Inventario-HardwareSoftware {
    Titulo 'INVENTÁRIO DE HARDWARE E SOFTWARE'
    $arquivoTxt = Join-Path $PastaRelatorio ("Inventario_{0}_{1:yyyy-MM-dd_HH-mm}.txt" -f $env:COMPUTERNAME,(Get-Date))
    $arquivoCsv = Join-Path $PastaRelatorio ("Softwares_{0}_{1:yyyy-MM-dd_HH-mm}.csv" -f $env:COMPUTERNAME,(Get-Date))
    $cs = Get-CimInstance Win32_ComputerSystem
    $os = Get-CimInstance Win32_OperatingSystem
    $bios = Get-CimInstance Win32_BIOS
    $cpu = Get-CimInstance Win32_Processor | Select-Object -First 1
    $gpu = @(Get-CimInstance Win32_VideoController | Select-Object -ExpandProperty Name)
    $lines = @(
        "Computador: $env:COMPUTERNAME",
        "Fabricante/Modelo: $($cs.Manufacturer) $($cs.Model)",
        "Sistema: $($os.Caption) build $($os.BuildNumber)",
        "BIOS: $($bios.Manufacturer) $($bios.SMBIOSBIOSVersion)",
        "Processador: $($cpu.Name)",
        "RAM instalada: $([math]::Round($cs.TotalPhysicalMemory/1GB,2)) GB",
        "Vídeo: $($gpu -join '; ')",
        "Data do inventário: $(Get-Date)"
    )
    $lines | Set-Content -Path $arquivoTxt -Encoding UTF8
    Log "Inventário salvo em: $arquivoTxt" 'Green'
    $apps = @()
    foreach ($path in 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*','HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*') {
        try {
            $apps += Get-ItemProperty $path -ErrorAction Stop | Where-Object { $_.DisplayName } |
                Select-Object DisplayName, DisplayVersion, Publisher, InstallDate
        } catch {}
    }
    $apps | Sort-Object DisplayName -Unique | Export-Csv -NoTypeInformation -Encoding UTF8 -Path $arquivoCsv
    Log "Lista de softwares salva em: $arquivoCsv" 'Green'
    Pausa
}

function Historico-ErrosBSOD {
    Titulo 'HISTÓRICO DE ERROS E TELAS AZUIS'
    try {
        $eventos = Get-WinEvent -FilterHashtable @{LogName='System'; Id=41,6008,1001; StartTime=(Get-Date).AddDays(-30)} -ErrorAction Stop |
            Select-Object TimeCreated, Id, ProviderName, LevelDisplayName, Message -First 20
        if (-not $eventos) { Log 'Nenhum evento relevante (41, 6008, 1001) encontrado nos últimos 30 dias.' 'Green' }
        else {
            foreach ($e in $eventos) {
                $msg = ($e.Message -replace '\s+', ' ')
                if ($msg.Length -gt 180) { $msg = $msg.Substring(0,180) + '...' }
                Log ("[{0:dd/MM HH:mm}] ID {1} {2} - {3}" -f $e.TimeCreated, $e.Id, $e.ProviderName, $msg) 'Gray'
            }
        }
    } catch { Log "Falha ao consultar histórico: $($_.Exception.Message)" 'Red' }
    Pausa
}

function Diagnostico-BateriaEnergia {
    Titulo 'DIAGNÓSTICO DE BATERIA E ENERGIA'
    try {
        $plan = powercfg /getactivescheme
        Log "$plan" 'Gray'
    } catch {}
    $bat = Get-BatteryCapacity
    if ($bat) {
        $saude = [math]::Round(($bat.Full / $bat.Design) * 100, 1)
        Log ("Capacidade da bateria: cheia={0} | projeto={1} | saúde estimada={2}%" -f $bat.Full, $bat.Design, $saude) 'Gray'
    } else {
        Log 'Capacidade da bateria indisponível via WMI.' 'DarkYellow'
    }
    if (Pergunta 'Deseja gerar batteryreport.html?') {
        $dest = Join-Path $PastaRelatorio ("batteryreport_{0}_{1:yyyy-MM-dd_HH-mm}.html" -f $env:COMPUTERNAME,(Get-Date))
        try {
            powercfg /batteryreport /output "$dest" | Out-Null
            Log "Relatório de bateria salvo em: $dest" 'Green'
        } catch { Log "Falha ao gerar batteryreport: $($_.Exception.Message)" 'Red' }
    }
    Pausa
}

function Reparar-WindowsUpdate {
    Titulo 'REPARO DO WINDOWS UPDATE'
    if (-not (Pergunta 'Deseja resetar os componentes do Windows Update?')) { return }
    try {
        foreach ($svc in 'wuauserv','bits','cryptsvc','msiserver') {
            Stop-Service $svc -Force -ErrorAction SilentlyContinue
        }
        $sd = Join-Path $env:SystemRoot 'SoftwareDistribution'
        $cr = Join-Path $env:SystemRoot 'System32\catroot2'
        if (Test-Path $sd) { Rename-Item $sd ($sd + '.old_' + (Get-Date -Format yyyyMMdd_HHmmss)) -ErrorAction SilentlyContinue }
        if (Test-Path $cr) { Rename-Item $cr ($cr + '.old_' + (Get-Date -Format yyyyMMdd_HHmmss)) -ErrorAction SilentlyContinue }
        foreach ($svc in 'cryptsvc','bits','wuauserv','msiserver') {
            Start-Service $svc -ErrorAction SilentlyContinue
        }
        Log 'Componentes do Windows Update redefinidos com sucesso.' 'Green'
    } catch {
        Log "Falha ao reparar Windows Update: $($_.Exception.Message)" 'Red'
    }
    Pausa
}

function Get-App14Travados {
    $sessao = (Get-Process -Id $PID).SessionId
    Get-Process -ErrorAction SilentlyContinue | Where-Object {
        $_.SessionId -eq $sessao -and $_.Id -ne $PID -and $_.MainWindowHandle -ne 0 -and -not $_.Responding
    }
}

function Mostrar-App14Processos($lista) {
    foreach ($p in $lista) {
        Log ('  PID {0,6} | {1,-28} | RAM {2,8:N1} MB | {3}' -f $p.Id, $p.ProcessName, ($p.WorkingSet64/1MB), $p.MainWindowTitle)
    }
}

function Historico-App14 {
    Titulo 'HISTÓRICO DE FALHAS NOS ÚLTIMOS 7 DIAS'
    try {
        $apps = @(Get-WinEvent -FilterHashtable @{LogName='Application'; ProviderName='Application Error','Application Hang'; Id=1000,1002; StartTime=(Get-Date).AddDays(-7)} -MaxEvents 50 -ErrorAction Stop | Where-Object {
            ($_.ProviderName -eq 'Application Error' -and $_.Id -eq 1000) -or ($_.ProviderName -eq 'Application Hang' -and $_.Id -eq 1002)
        })
        foreach ($a in $apps) {
            $msg = ($a.Message -replace '\s+', ' ')
            if ($msg.Length -gt 350) { $msg = $msg.Substring(0,350) + '...' }
            Log ('[{0:dd/MM HH:mm}] ID {1} | {2} | {3}' -f $a.TimeCreated,$a.Id,$a.ProviderName,$msg) 'Yellow'
        }
        if (-not $apps.Count) { Log 'Nenhuma falha encontrada no filtro.' 'Green' }
    } catch {
        if ($_.FullyQualifiedErrorId -like 'NoMatchingEventsFound*') { Log 'Nenhuma falha encontrada nos últimos 7 dias.' 'Green' }
        else { Log "Falha ao consultar eventos: $($_.Exception.Message)" 'Red' }
    }
}

function CPU-App14 {
    Titulo 'PROCESSOS COM MAIOR CONSUMO DE CPU'
    Log 'Medindo a utilização de CPU durante 2 segundos...' 'Yellow'
    $antes = @{}
    foreach ($p in (Get-Process -ErrorAction SilentlyContinue)) {
        try { if ($null -ne $p.CPU) { $antes[$p.Id] = @($p.StartTime, [double]$p.CPU) } } catch {}
    }
    $relogio = [Diagnostics.Stopwatch]::StartNew()
    Start-Sleep -Seconds 2
    $depois = @(Get-Process -ErrorAction SilentlyContinue)
    $relogio.Stop()
    $dados = @(foreach ($p in $depois) {
        try {
            if ($antes.ContainsKey($p.Id) -and $p.StartTime -eq $antes[$p.Id][0] -and $null -ne $p.CPU) {
                $pct = 100 * ([double]$p.CPU - $antes[$p.Id][1]) / ($relogio.Elapsed.TotalSeconds * [Environment]::ProcessorCount)
                if ($pct -ge 0) { [pscustomobject]@{ Id=$p.Id; Nome=$p.ProcessName; CPU=$pct; RAM=$p.WorkingSet64/1MB } }
            }
        } catch {}
    })
    foreach ($d in ($dados | Sort-Object CPU -Descending | Select-Object -First 15)) {
        Log ('  PID {0,6} | {1,-28} | CPU {2,6:N1}% | RAM {3,8:N1} MB' -f $d.Id,$d.Nome,$d.CPU,$d.RAM)
    }
    if (-not $dados.Count) { Log 'Não foi possível obter amostras comparáveis.' 'Yellow' }
    Log 'CPU estimada no intervalo, normalizada pelo total de processadores lógicos; processos inacessíveis são omitidos.' 'Gray'
}

function Encerrar-App14 {
    Titulo 'FINALIZAR APLICATIVO PELO PID'
    $sessao = (Get-Process -Id $PID).SessionId
    $protegidos = @('System','Idle','Registry','smss','csrss','wininit','winlogon','services','lsass','svchost','dwm','fontdrvhost','conhost','powershell','powershell_ise','pwsh','cmd','WindowsTerminal','explorer','MsMpEng','SecurityHealthService','SecurityHealthSystray','winlogon','LogonUI','Taskmgr')
    $lista = @(Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.SessionId -eq $sessao -and $_.Id -ne $PID -and $_.MainWindowHandle -ne 0 -and $_.ProcessName -notin $protegidos } | Sort-Object ProcessName)
    if (-not $lista.Count) { Log 'Nenhum aplicativo elegível nesta sessão.' 'Yellow'; return }
    Mostrar-App14Processos $lista
    $entrada = Read-Host 'Digite o PID do aplicativo (0 cancela)'
    $alvoId = 0
    if (-not [int]::TryParse($entrada,[ref]$alvoId) -or $alvoId -le 0) { return }
    $alvo = $lista | Where-Object Id -eq $alvoId | Select-Object -First 1
    if (-not $alvo) { Log 'PID fora da lista de aplicativos permitidos.' 'Yellow'; return }
    try {
        $inicio = $alvo.StartTime
        Log 'ATENÇÃO: finalizar um aplicativo pode causar perda de arquivos não salvos.' 'Yellow'
        if (-not (Pergunta "Tentar fechar $($alvo.ProcessName) (PID $alvoId)?")) { return }
        $atual = Get-Process -Id $alvoId -ErrorAction Stop
        if ($atual.StartTime -ne $inicio -or $atual.SessionId -ne $sessao -or $atual.ProcessName -in $protegidos -or $atual.Id -eq $PID) { throw 'O processo mudou ou está protegido.' }
        if ($atual.CloseMainWindow()) {
            if ($atual.WaitForExit(5000)) { Log 'Aplicativo encerrado normalmente.' 'Green'; return }
        }
        if ($atual.HasExited) { Log 'Aplicativo encerrado.' 'Green'; return }
        if (-not (Pergunta "Forçar encerramento de $($alvo.ProcessName)? Dados não salvos podem ser perdidos")) { return }
        $atual = Get-Process -Id $alvoId -ErrorAction Stop
        if ($atual.StartTime -ne $inicio -or $atual.SessionId -ne $sessao -or $atual.ProcessName -in $protegidos) { throw 'O processo mudou ou está protegido.' }
        Stop-Process -InputObject $atual -Force -ErrorAction Stop
        if ($atual.WaitForExit(5000)) { Log 'Aplicativo finalizado.' 'Green' } else { Log 'Encerramento solicitado; confira novamente a lista.' 'Yellow' }
    } catch { Log "Não foi possível encerrar o aplicativo: $($_.Exception.Message)" 'Red' }
}

function Reiniciar-App14Explorer {
    Titulo 'REINICIAR WINDOWS EXPLORER'
    Log 'A barra de tarefas e as janelas do Explorer podem desaparecer temporariamente. Termine as cópias de arquivos antes de continuar.' 'Yellow'
    if (-not (Pergunta 'Reiniciar o Explorer da sessão atual?')) { return }
    try {
        $sessao = (Get-Process -Id $PID).SessionId
        $explorers = @(Get-Process -Name explorer -ErrorAction SilentlyContinue | Where-Object SessionId -eq $sessao)
        foreach ($p in $explorers) { Stop-Process -InputObject $p -Force -ErrorAction Stop }
        Start-Sleep -Seconds 2
        if (-not (Get-Process -Name explorer -ErrorAction SilentlyContinue | Where-Object SessionId -eq $sessao)) {
            Start-Process -FilePath (Join-Path $env:WINDIR 'explorer.exe') -ErrorAction Stop
            Start-Sleep -Seconds 2
        }
        if (Get-Process -Name explorer -ErrorAction SilentlyContinue | Where-Object SessionId -eq $sessao) { Log 'Explorer em execução.' 'Green' }
        else { Log 'Explorer ainda não identificado; execute explorer.exe para tentar iniciá-lo.' 'Yellow' }
    } catch { Log "Falha ao reiniciar Explorer: $($_.Exception.Message)" 'Red' }
}

function Diagnostico-AppsTravando {
    if ($Automatico) { Historico-App14; return }
    while ($true) {
        Titulo 'DIAGNÓSTICO DE APLICATIVOS TRAVANDO'
        Write-Host '   01 - Histórico de aplicativos com falhas'
        Write-Host '   02 - Identificar aplicativos que não respondem'
        Write-Host '   03 - Identificar processos com alto consumo de CPU'
        Write-Host '   04 - Identificar processos com alto consumo de RAM'
        Write-Host '   05 - Finalizar aplicativos pelo PID'
        Write-Host '   06 - Reiniciar o Windows Explorer'
        Write-Host '   07 - Abrir Gerenciador de Tarefas (opcional)'
        Write-Host '   00 - Voltar ao menu principal'
        $op = (Read-Host 'Escolha uma opção').Trim()
        try {
            switch ($op) {
                {$_ -in '1','01'} { Historico-App14; Pausa }
                {$_ -in '2','02'} { $travados = @(Get-App14Travados); if ($travados.Count) { Mostrar-App14Processos $travados } else { Log 'Nenhum aplicativo com janela sem resposta nesta sessão.' 'Green' }; Pausa }
                {$_ -in '3','03'} { CPU-App14; Pausa }
                {$_ -in '4','04'} { Titulo 'PROCESSOS COM MAIOR CONSUMO DE RAM'; Mostrar-App14Processos @(Get-Process -ErrorAction SilentlyContinue | Sort-Object WorkingSet64 -Descending | Select-Object -First 15); Pausa }
                {$_ -in '5','05'} { Encerrar-App14; Pausa }
                {$_ -in '6','06'} { Reiniciar-App14Explorer; Pausa }
                {$_ -in '7','07'} { Start-Process taskmgr -ErrorAction Stop; Pausa }
                {$_ -in '0','00'} { return }
                default { Log 'Opção inválida.' 'Yellow' }
            }
        } catch { Log "Falha na opção: $($_.Exception.Message)" 'Red'; Pausa }
    }
}

function Verificacao-Malware {
    Titulo 'VERIFICAÇÃO DE MALWARE'
    try {
        $st = Get-MpComputerStatus -ErrorAction Stop
        Log ("Defender ativo: {0} | Assinaturas atualizadas: {1}" -f $st.AntivirusEnabled, $st.AntivirusSignatureLastUpdated) 'Gray'
        if (Pergunta 'Iniciar verificação rápida do Microsoft Defender agora?') {
            Start-MpScan -ScanType QuickScan -ErrorAction Stop
            Log 'Verificação rápida iniciada.' 'Green'
        }
    } catch {
        Log 'Microsoft Defender não disponível ou módulo inacessível nesta estação.' 'Yellow'
    }
    Pausa
}

function Teste-LatenciaPerdaPacotes {
    Titulo 'TESTE DE LATÊNCIA E PERDA DE PACOTES'
    $hostAlvo = Read-Host 'Digite o IP ou domínio para teste (padrão: 8.8.8.8)'
    if (-not $hostAlvo) { $hostAlvo = '8.8.8.8' }
    ping $hostAlvo -n 10
    Pausa
}

function Diagnostico-DNSPortasTCP {
    Titulo 'DIAGNÓSTICO DE DNS E PORTAS TCP'
    $dom = Read-Host 'Digite o domínio ou host para consulta DNS/Test-NetConnection'
    if (-not $dom) { $dom = 'www.microsoft.com' }
    nslookup $dom
    $porta = Read-Host 'Digite a porta TCP para testar (ex.: 443; ENTER para pular)'
    if ($porta) {
        try {
            Test-NetConnection -ComputerName $dom -Port ([int]$porta)
        } catch {
            Log "Falha no Test-NetConnection: $($_.Exception.Message)" 'Red'
        }
    }
    Pausa
}

function Traceroute-DiagnosticoRotas {
    Titulo 'TRACEROUTE E DIAGNÓSTICO DE ROTAS'
    $dest = Read-Host 'Digite o domínio ou IP (padrão: 8.8.8.8)'
    if (-not $dest) { $dest = '8.8.8.8' }
    tracert $dest
    Pausa
}

function Diagnostico-DominioAD {
    Titulo 'DIAGNÓSTICO DE DOMÍNIO / ACTIVE DIRECTORY'
    $cs = Get-CimInstance Win32_ComputerSystem
    Log ("Domínio/Workgroup: {0}" -f $cs.Domain) 'Gray'
    Log ("Parte de domínio: {0}" -f $cs.PartOfDomain) 'Gray'
    if ($cs.PartOfDomain) {
        try {
            $ok = Test-ComputerSecureChannel -Verbose -ErrorAction Stop
            Log ("Canal seguro do domínio: {0}" -f $ok) 'Green'
        } catch {
            Log "Falha no canal seguro do domínio: $($_.Exception.Message)" 'Yellow'
        }
    } else {
        Log 'A estação não está em domínio. Diagnóstico AD não se aplica.' 'DarkYellow'
    }
    Pausa
}

function Gerenciar-UsuariosLocais {
    Titulo 'GERENCIAMENTO DE USUÁRIOS LOCAIS'
    try {
        Get-LocalUser | Select-Object Name, Enabled, LastLogon | Format-Table -AutoSize
    } catch {
        Log 'Get-LocalUser indisponível. Tentando abrir lusrmgr.msc...' 'Yellow'
    }
    if (Pergunta 'Abrir o gerenciador de usuários locais (lusrmgr.msc)?') {
        try { Start-Process lusrmgr.msc } catch { Log 'lusrmgr.msc indisponível nesta edição do Windows.' 'Yellow' }
    }
    Pausa
}

function Gerenciar-PerfisUsuarios {
    Titulo 'GERENCIAMENTO DE PERFIS DE USUÁRIO'
    try {
        $perfis = @(Get-CimInstance Win32_UserProfile -ErrorAction Stop | Where-Object { -not $_.Special -and $_.LocalPath -like "$env:SystemDrive\Users\*" } | Sort-Object LocalPath)
        if (-not $perfis) { Log 'Nenhum perfil de usuário local encontrado.' 'Yellow'; Pausa; return }
        $i = 1
        foreach ($p in $perfis) {
            Log (("[{0}] {1} | Carregado={2} | Último uso={3}" -f $i, $p.LocalPath, $p.Loaded, $p.LastUseTime)) 'Gray'
            $i++
        }
        if (Pergunta 'Deseja remover um perfil listado?') {
            $idx = [int](Read-Host 'Digite o número do perfil')
            if ($idx -ge 1 -and $idx -le $perfis.Count) {
                $sel = $perfis[$idx-1]
                if ($sel.Loaded) {
                    Log 'O perfil selecionado está carregado. Efetue logoff do usuário antes de remover.' 'Yellow'
                } elseif (Pergunta ("Confirmar exclusão do perfil {0}?" -f $sel.LocalPath)) {
                    Remove-CimInstance -InputObject $sel -ErrorAction Stop
                    Log 'Perfil removido com sucesso.' 'Green'
                }
            }
        }
        if (Pergunta 'Abrir sysdm.cpl (Perfis de Usuário)?') { Start-Process sysdm.cpl }
    } catch {
        Log "Falha ao gerenciar perfis: $($_.Exception.Message)" 'Red'
    }
    Pausa
}

# ---------- Backup e restauração de arquivos pessoais ----------
function Select-PerfilBackup {
    $perfis = @(Get-PerfisUsuarios)
    if (-not $perfis.Count) { Log 'Nenhum perfil elegível encontrado.' 'Yellow'; return $null }
    for ($i=0; $i -lt $perfis.Count; $i++) { Log ('[{0}] {1}' -f ($i+1), $perfis[$i].FullName) }
    $n = 0
    if (-not [int]::TryParse((Read-Host 'Número do perfil (0 cancela)'), [ref]$n) -or $n -lt 1 -or $n -gt $perfis.Count) { return $null }
    return $perfis[$n-1].FullName
}
function Get-PastasBackup([string]$Raiz) {
    $nomes = [ordered]@{ Desktop='Área de trabalho'; Documents='Documentos'; Downloads='Downloads'; Pictures='Imagens'; Videos='Vídeos'; Music='Músicas'; Favorites='Favoritos do Windows' }
    foreach ($nome in $nomes.Keys) {
        $path = Join-Path $Raiz $nome
        if (Test-Path -LiteralPath $path -PathType Container) {
            $item = Get-Item -LiteralPath $path -Force -ErrorAction Stop
            if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { Log "Pasta redirecionada ignorada: $path" 'Yellow'; continue }
            [pscustomobject]@{ Nome=$nome; Rotulo=$nomes[$nome]; Caminho=$path }
        }
    }
}
function Select-PastasBackup([string]$Raiz) {
    $pastas = @(Get-PastasBackup $Raiz)
    if (-not $pastas.Count) { Log 'Nenhuma pasta compatível encontrada.' 'Yellow'; return }
    for ($i=0; $i -lt $pastas.Count; $i++) { Log ('[{0}] {1}' -f ($i+1), $pastas[$i].Rotulo) }
    $r = (Read-Host 'Escolha os números separados por vírgula, T para todas ou 0 para cancelar').Trim()
    if ($r -eq 'T') { return $pastas }
    if ($r -eq '0') { return }
    $indices = @()
    foreach ($parte in ($r -split ',')) {
        $n = 0
        if (-not [int]::TryParse($parte.Trim(), [ref]$n) -or $n -lt 1 -or $n -gt $pastas.Count) { Log 'Seleção inválida.' 'Yellow'; return }
        $indices += ($n-1)
    }
    foreach ($i in ($indices | Sort-Object -Unique)) { $pastas[$i] }
}
function Get-MedidaBackup($Pastas) {
    [long]$bytes=0; [long]$arquivos=0; [long]$ignorados=0; $falhas=0
    $fila = New-Object 'System.Collections.Generic.Stack[string]'
    foreach ($p in $Pastas) { $fila.Push($p.Caminho) }
    while ($fila.Count -gt 0) {
        $dir = $fila.Pop()
        try {
            foreach ($item in (Get-ChildItem -LiteralPath $dir -Force -ErrorAction Stop)) {
                if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { $ignorados++; continue }
                if ($item.PSIsContainer) { $fila.Push($item.FullName) }
                else { $bytes += $item.Length; $arquivos++ }
            }
        } catch { $falhas++; Log "Não foi possível medir: $dir" 'Yellow' }
    }
    [pscustomobject]@{ Bytes=$bytes; Arquivos=$arquivos; Ignorados=$ignorados; Falhas=$falhas }
}
function Get-EspacoLivreBackup([string]$Caminho) {
    if (-not ('SuporteTI.DiscoBackup' -as [type])) {
        Add-Type -ErrorAction Stop -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
namespace SuporteTI {
 public static class DiscoBackup {
  [DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true)]
  public static extern bool GetDiskFreeSpaceEx(string path, out ulong available, out ulong total, out ulong free);
 }
}
'@
    }
    $p = $Caminho
    while (-not (Test-Path -LiteralPath $p -PathType Container)) {
        $pai = [IO.Path]::GetDirectoryName($p)
        if (-not $pai -or $pai -eq $p) { throw 'Destino inacessível.' }
        $p = $pai
    }
    [uint64]$disponivel=0; [uint64]$total=0; [uint64]$livre=0
    if (-not [SuporteTI.DiscoBackup]::GetDiskFreeSpaceEx(($p.TrimEnd('\') + '\'), [ref]$disponivel, [ref]$total, [ref]$livre)) { throw 'Não foi possível verificar o espaço livre do destino.' }
    return $disponivel
}
function Test-CaminhosBackup([string]$Origem,[string]$Destino) {
    $a = [IO.Path]::GetFullPath($Origem).TrimEnd('\') + '\'
    $b = [IO.Path]::GetFullPath($Destino).TrimEnd('\') + '\'
    if ($a.StartsWith($b,[StringComparison]::OrdinalIgnoreCase) -or $b.StartsWith($a,[StringComparison]::OrdinalIgnoreCase)) { throw 'Origem e destino não podem estar dentro um do outro.' }
    # Evita destinos redirecionados por junções ou links existentes.
    $p = $Destino
    while ($p) {
        if (Test-Path -LiteralPath $p) {
            $item = Get-Item -LiteralPath $p -Force -ErrorAction Stop
            if (-not $item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw "Destino inválido ou redirecionado: $p" }
        }
        $pai = [IO.Path]::GetDirectoryName($p)
        if (-not $pai -or $pai -eq $p) { break }; $p=$pai
    }
}
function Invoke-CopiaBackup($Pastas,[string]$Destino,[string]$Origem,[string]$Modo) {
    Test-CaminhosBackup $Origem $Destino
    $null = Get-Command robocopy.exe -ErrorAction Stop
    Log 'Calculando quantidade de arquivos e espaço necessário...' 'Cyan'
    $medida = Get-MedidaBackup $Pastas
    $livre = Get-EspacoLivreBackup $Destino
    Log ('Arquivos estimados: {0} | Dados: {1} | Livre: {2}' -f $medida.Arquivos,(FormatTam $medida.Bytes),(FormatTam $livre)) 'Cyan'
    if ($medida.Ignorados -or $medida.Falhas) { Log ('Links/itens redirecionados ignorados: {0} | Falhas de leitura na estimativa: {1}' -f $medida.Ignorados,$medida.Falhas) 'Yellow' }
    if ($livre -lt ($medida.Bytes + [Math]::Max(10MB, [Math]::Ceiling($medida.Bytes*0.05)))) { throw 'Espaço insuficiente (incluindo margem de segurança).' }
    Log "Destino: $Destino" 'Cyan'
    if (-not (Pergunta "Confirmar $Modo das pastas selecionadas?")) { return }
    if (Test-Path -LiteralPath $Destino) { throw 'A pasta final já existe. Nenhum arquivo foi sobrescrito.' }
    New-Item -ItemType Directory -Path $Destino -ErrorAction Stop | Out-Null
    $relatorio=Join-Path $Destino '_relatorio.txt'
    $logCopia=Join-Path $Destino '_robocopy.log'
    @("Operação: $Modo", "Data: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')", "Origem: $Origem", "Destino: $Destino", "Arquivos estimados: $($medida.Arquivos)", "Bytes estimados: $($medida.Bytes)", "Itens redirecionados ignorados: $($medida.Ignorados)", "Falhas na estimativa: $($medida.Falhas)", 'Status: EM ANDAMENTO (se interrompido, considerar incompleto)') | Set-Content -LiteralPath $relatorio -Encoding UTF8 -ErrorAction Stop
    $falhas=0; $avisos=0; $i=0
    try {
        foreach ($p in $Pastas) {
            Write-Progress -Activity $Modo -Status ('Pasta {0}/{1}: {2}' -f ($i+1),$Pastas.Count,$p.Rotulo) -PercentComplete ([int](100*$i/$Pastas.Count))
            Log "Copiando $($p.Rotulo)..." 'Cyan'
            $alvo=Join-Path $Destino $p.Nome
            # Sem /MIR, /PURGE, /MOVE ou cópia de ACLs. Exclui pontos de reanálise.
            & robocopy.exe $p.Caminho $alvo /E /XJ /R:1 /W:1 /COPY:DAT /DCOPY:DAT /ETA /TEE "/UNILOG+:$logCopia" | ForEach-Object { Write-Host $_ }
            $codigo=$LASTEXITCODE
            $status=if ($codigo -ge 8 -or $null -eq $codigo) { $falhas++; 'FALHA' } elseif ($codigo -ge 2) { $avisos++; 'AVISO - conferir log' } else { 'OK' }
            $linha='{0}: {1} (Robocopy={2})' -f $p.Rotulo,$status,$codigo
            Add-Content -LiteralPath $relatorio -Value $linha -Encoding UTF8 -ErrorAction Stop
            Log $linha $(if ($status -eq 'OK') {'Green'} elseif ($status -eq 'FALHA') {'Red'} else {'Yellow'})
            $i++
        }
    } finally { Write-Progress -Activity $Modo -Completed }
    $final=if ($falhas) {'INCOMPLETO - falhas de cópia'} elseif ($avisos -or $medida.Falhas -or $medida.Ignorados) {'CONCLUÍDO COM RESSALVAS - conferir relatórios'} else {'CONCLUÍDO SEM ERROS REPORTADOS PELO ROBOCOPY'}
    Add-Content -LiteralPath $relatorio -Value "Resultado final: $final" -Encoding UTF8 -ErrorAction Stop
    Log $final $(if ($falhas) {'Red'} elseif ($avisos -or $medida.Falhas -or $medida.Ignorados) {'Yellow'} else {'Green'})
    Log "Relatório: $relatorio" 'Cyan'; Log "Log detalhado: $logCopia" 'Cyan'
    Log 'Confira os arquivos no destino antes de formatar ou excluir os originais.' 'Yellow'
}
function Backup-ArquivosUsuario {
    while ($true) {
        Titulo 'BACKUP E RESTAURAÇÃO DE ARQUIVOS DO USUÁRIO'
        Write-Host '  1 - Criar backup de arquivos pessoais'
        Write-Host '  2 - Restaurar arquivos de um backup'
        Write-Host '  0 - Voltar ao menu'
        $op=Read-Host 'Escolha uma opção'
        if ($op -eq '0') { return }
        try {
            if ($op -eq '1') {
                $origem=Select-PerfilBackup
                if (-not $origem) { continue }
                Log 'Apenas pastas locais padrão. OneDrive, AppData, e-mails e favoritos de navegadores não são incluídos especificamente.' 'Yellow'
                $pastas=@(Select-PastasBackup $origem)
                if (-not $pastas.Count) { continue }
                $baseDestino=(Read-Host 'Pasta de destino (ex.: E:\Backup ou \\servidor\share)').Trim().Trim('"')
                if ($baseDestino -notmatch '^(?:[A-Za-z]:\\|\\\\[^\\]+\\[^\\]+)') { throw 'Informe um caminho absoluto de disco ou rede.' }
                $baseDestino=[IO.Path]::GetFullPath($baseDestino)
                $destino=Join-Path $baseDestino ('Backup_{0}_{1:yyyy-MM-dd_HH-mm-ss}' -f (Split-Path $origem -Leaf),(Get-Date))
                if ([IO.Path]::GetPathRoot($origem) -eq [IO.Path]::GetPathRoot($destino)) { Log 'ATENÇÃO: destino no mesmo volume. Prefira um disco externo ou rede.' 'Yellow' }
                Invoke-CopiaBackup $pastas $destino $origem 'Backup'
            } elseif ($op -eq '2') {
                $origem=(Read-Host 'Informe o caminho da pasta Backup_... que contém os arquivos').Trim().Trim('"')
                if ($origem -notmatch '^(?:[A-Za-z]:\\|\\\\[^\\]+\\[^\\]+)' -or -not (Test-Path -LiteralPath $origem -PathType Container)) { throw 'Pasta de backup inválida.' }
                $origem=[IO.Path]::GetFullPath($origem)
                $item=Get-Item -LiteralPath $origem -Force -ErrorAction Stop
                if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Pasta de backup redirecionada não permitida.' }
                $rel=Join-Path $origem '_relatorio.txt'
                if (-not (Test-Path -LiteralPath $rel -PathType Leaf) -or -not (Select-String -LiteralPath $rel -Pattern '^Resultado final: CONCLUÍDO SEM ERROS REPORTADOS PELO ROBOCOPY$' -Quiet)) {
                    Log 'Backup antigo, incompleto ou com ressalvas. Confira os arquivos disponíveis.' 'Yellow'
                    if (-not (Pergunta 'Continuar com a recuperação dos arquivos disponíveis?')) { continue }
                }
                $pastas=@(Select-PastasBackup $origem)
                if (-not $pastas.Count) { continue }
                $perfil=Select-PerfilBackup
                if (-not $perfil) { continue }
                $destino=Join-Path $perfil ('Restaurado_{0:yyyy-MM-dd_HH-mm-ss}' -f (Get-Date))
                Log 'Os arquivos serão restaurados em pasta separada. Nenhum arquivo atual será substituído.' 'Yellow'
                Invoke-CopiaBackup $pastas $destino $origem 'Restauração'
            } else { Log 'Opção inválida.' 'Yellow' }
        } catch { Log "Operação interrompida: $($_.Exception.Message)" 'Red' }
        Pausa
    }
}

function Diagnostico-ProblemasLogin {
    Titulo 'DIAGNÓSTICO DE PROBLEMAS DE LOGIN'
    $cs = Get-CimInstance Win32_ComputerSystem
    Log ("Domínio/Grupo: {0}" -f $cs.Domain) 'Gray'
    try {
        $svc = Get-Service ProfSvc -ErrorAction Stop
        Log ("User Profile Service: {0}" -f $svc.Status) 'Gray'
    } catch {}
    try {
        $eventos = Get-WinEvent -FilterHashtable @{LogName='Application'; ProviderName='Microsoft-Windows-User Profiles Service'; StartTime=(Get-Date).AddDays(-7)} -ErrorAction Stop | Select-Object -First 10 TimeCreated, Id, Message
        foreach ($e in $eventos) {
            $msg = ($e.Message -replace '\s+', ' ')
            if ($msg.Length -gt 160) { $msg = $msg.Substring(0,160) + '...' }
            Log ("[{0:dd/MM HH:mm}] ID {1} - {2}" -f $e.TimeCreated, $e.Id, $msg) 'Gray'
        }
    } catch { Log 'Nenhum evento recente do serviço de perfil encontrado ou log indisponível.' 'DarkYellow' }
    Pausa
}

function Auditoria-SegurancaWindows {
    Titulo 'AUDITORIA DE SEGURANÇA DO WINDOWS'
    try {
        $mp = Get-MpComputerStatus -ErrorAction Stop
        Log ("Defender: ativo={0} | versão de engine={1}" -f $mp.AntivirusEnabled, $mp.AMEngineVersion) 'Gray'
    } catch { Log 'Defender: indisponível para consulta.' 'Yellow' }
    try {
        Get-NetFirewallProfile | ForEach-Object { Log ("Firewall {0}: {1}" -f $_.Name, $_.Enabled) 'Gray' }
    } catch {}
    try {
        $bl = Get-BitLockerVolume -MountPoint $env:SystemDrive -ErrorAction Stop
        Log ("BitLocker $env:SystemDrive : {0}" -f $bl.ProtectionStatus) 'Gray'
    } catch { Log 'BitLocker não disponível para consulta nesta edição/estação.' 'DarkYellow' }
    Log ("Inicialização Rápida: {0}" -f (Get-FastStartupStatus)) 'Gray'
    Pausa
}

function Restauracao-Sistema {
    Titulo 'RESTAURAÇÃO DO SISTEMA'
    if (Pergunta 'Abrir o assistente de Restauração do Sistema (rstrui.exe)?') {
        Start-Process rstrui.exe
    }
    Pausa
}

function Recuperacao-Boot-Guia {
    Titulo 'GUIA DE RECUPERAÇÃO DE BOOT DO WINDOWS'
    Log 'Use este procedimento apenas com backup e, preferencialmente, em atendimento presencial.' 'Yellow'
    Log 'Comandos comuns (ambiente de recuperação):' 'Gray'
    Log '  bootrec /fixmbr' 'DarkGray'
    Log '  bootrec /fixboot' 'DarkGray'
    Log '  bootrec /scanos' 'DarkGray'
    Log '  bootrec /rebuildbcd' 'DarkGray'
    Log 'Em UEFI/GPT, pode ser necessário reconstruir a partição EFI com bcdboot.' 'Gray'
    Pausa
}

function Opcoes-ModoSeguranca {
    while ($true) {
        Aplicar-TemaConsole
        Mostrar-Logo
        Write-Host '  OPÇÕES DE MODO DE SEGURANÇA' -ForegroundColor Yellow
        Write-Host '   1. Habilitar Modo de Segurança (Minimal)'
        Write-Host '   2. Habilitar Modo de Segurança com Rede'
        Write-Host '   3. Desabilitar Modo de Segurança e voltar ao boot normal'
        Write-Host '   0. Voltar'
        switch ((Read-Host '  Escolha').Trim()) {
            '1' { if (Pergunta 'Confirmar alteração do boot para SAFEBOOT MINIMAL?') { bcdedit /set '{current}' safeboot minimal; Log 'Boot alterado para modo de segurança minimal.' 'Green' }; Pausa }
            '2' { if (Pergunta 'Confirmar alteração do boot para SAFEBOOT NETWORK?') { bcdedit /set '{current}' safeboot network; Log 'Boot alterado para modo de segurança com rede.' 'Green' }; Pausa }
            '3' { if (Pergunta 'Remover SAFEBOOT e retornar ao boot normal?') { bcdedit /deletevalue '{current}' safeboot; Log 'Boot normal restaurado.' 'Green' }; Pausa }
            '0' { return }
        }
    }
}

function Central-FerramentasAdministrativas {
    while ($true) {
        Aplicar-TemaConsole
        Mostrar-Logo
        Write-Host '  CENTRAL DE FERRAMENTAS ADMINISTRATIVAS' -ForegroundColor Yellow
        Write-Host '   01 - Gerenciador de Tarefas        (taskmgr)'
        Write-Host '   02 - Serviços                      (services.msc)'
        Write-Host '   03 - Gerenciador de Dispositivos   (devmgmt.msc)'
        Write-Host '   04 - Visualizador de Eventos       (eventvwr.msc)'
        Write-Host '   05 - Configuração do Sistema       (msconfig)'
        Write-Host '   06 - Programas e Recursos          (appwiz.cpl)'
        Write-Host '   07 - Propriedades do Sistema       (sysdm.cpl)'
        Write-Host '   08 - Política de Grupo             (gpedit.msc)'
        Write-Host '   09 - Editor do Registro            (regedit)'
        Write-Host '   10 - Gerenciamento de Disco        (diskmgmt.msc)'
        Write-Host '   11 - Gerenciamento do Computador   (compmgmt.msc)'
        Write-Host '   12 - Conexões de Rede              (ncpa.cpl)'
        Write-Host '   13 - Opções de Energia             (powercfg.cpl)'
        Write-Host '   14 - Diagnóstico de Memória        (mdsched.exe)'
        Write-Host '   15 - Monitor de Recursos           (resmon.exe)'
        Write-Host '   16 - Monitor de Desempenho         (perfmon.exe)'
        Write-Host '   17 - Versão do Windows             (winver.exe)'
        Write-Host '   00 - Voltar'
        $op = (Read-Host '  Escolha').Trim()
        switch ($op) {
            '1' { Abrir-FerramentaAdmin 'taskmgr.exe' }
            '01' { Abrir-FerramentaAdmin 'taskmgr.exe' }
            '2' { Abrir-FerramentaAdmin 'services.msc' }
            '02' { Abrir-FerramentaAdmin 'services.msc' }
            '3' { Abrir-FerramentaAdmin 'devmgmt.msc' }
            '03' { Abrir-FerramentaAdmin 'devmgmt.msc' }
            '4' { Abrir-FerramentaAdmin 'eventvwr.msc' }
            '04' { Abrir-FerramentaAdmin 'eventvwr.msc' }
            '5' { Abrir-FerramentaAdmin 'msconfig.exe' }
            '05' { Abrir-FerramentaAdmin 'msconfig.exe' }
            '6' { Abrir-FerramentaAdmin 'appwiz.cpl' }
            '06' { Abrir-FerramentaAdmin 'appwiz.cpl' }
            '7' { Abrir-FerramentaAdmin 'sysdm.cpl' }
            '07' { Abrir-FerramentaAdmin 'sysdm.cpl' }
            '8' { Abrir-FerramentaAdmin 'gpedit.msc' }
            '08' { Abrir-FerramentaAdmin 'gpedit.msc' }
            '9' { Abrir-FerramentaAdmin 'regedit.exe' }
            '09' { Abrir-FerramentaAdmin 'regedit.exe' }
            '10' { Abrir-FerramentaAdmin 'diskmgmt.msc' }
            '11' { Abrir-FerramentaAdmin 'compmgmt.msc' }
            '12' { Abrir-FerramentaAdmin 'ncpa.cpl' }
            '13' { Abrir-FerramentaAdmin 'powercfg.cpl' }
            '14' { Abrir-FerramentaAdmin 'mdsched.exe' }
            '15' { Abrir-FerramentaAdmin 'resmon.exe' }
            '16' { Abrir-FerramentaAdmin 'perfmon.exe' }
            '17' { Abrir-FerramentaAdmin 'winver.exe' }
            '0' { return }
            '00' { return }
        }
    }
}

function Central-ComandosIPConfig {
    while ($true) {
        Aplicar-TemaConsole
        Mostrar-Logo
        Write-Host '  CENTRAL DE COMANDOS IPCONFIG' -ForegroundColor Yellow
        Write-Host '   01 - Exibir configuração básica'
        Write-Host '   02 - Exibir configuração completa'
        Write-Host '   03 - Liberar endereço IP (release)'
        Write-Host '   04 - Renovar endereço IP (renew)'
        Write-Host '   05 - Limpar cache DNS (flushdns)'
        Write-Host '   06 - Exibir cache DNS (displaydns)'
        Write-Host '   07 - Registrar DNS (registerdns)'
        Write-Host '   08 - Release + Renew + FlushDNS'
        Write-Host '   09 - Resetar pilha TCP/IP'
        Write-Host '   10 - Resetar Winsock'
        Write-Host '   00 - Voltar'
        $op = (Read-Host '  Escolha').Trim()
        switch ($op) {
            '1' { ipconfig; Pausa }
            '01' { ipconfig; Pausa }
            '2' { ipconfig /all; Pausa }
            '02' { ipconfig /all; Pausa }
            '3' { ipconfig /release; Pausa }
            '03' { ipconfig /release; Pausa }
            '4' { ipconfig /renew; Pausa }
            '04' { ipconfig /renew; Pausa }
            '5' { ipconfig /flushdns; Pausa }
            '05' { ipconfig /flushdns; Pausa }
            '6' { ipconfig /displaydns; Pausa }
            '06' { ipconfig /displaydns; Pausa }
            '7' { ipconfig /registerdns; Pausa }
            '07' { ipconfig /registerdns; Pausa }
            '8' { ipconfig /release; ipconfig /renew; ipconfig /flushdns; Pausa }
            '08' { ipconfig /release; ipconfig /renew; ipconfig /flushdns; Pausa }
            '9' { netsh int ip reset; Pausa }
            '09' { netsh int ip reset; Pausa }
            '10' { netsh winsock reset; Pausa }
            '0' { return }
            '00' { return }
        }
    }
}

function Historico-Manutencao {
    Titulo 'HISTÓRICO DE MANUTENÇÃO'
    Log 'Últimos logs:' 'Gray'
    Get-ChildItem $LogDir -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 10 | ForEach-Object {
        Log (("  {0:dd/MM/yyyy HH:mm}  {1}  ({2})" -f $_.LastWriteTime, $_.Name, (FormatTam $_.Length))) 'Gray'
    }
    Log 'Últimos relatórios:' 'Gray'
    Get-ChildItem $PastaRelatorio -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 10 | ForEach-Object {
        Log (("  {0:dd/MM/yyyy HH:mm}  {1}  ({2})" -f $_.LastWriteTime, $_.Name, (FormatTam $_.Length))) 'Gray'
    }
    Pausa
}

function Comparar-Relatorios {
    Titulo 'COMPARAR RELATÓRIOS ANTERIORES'
    $files = @(Get-ChildItem $PastaRelatorio -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending)
    if ($files.Count -lt 2) {
        Log 'São necessários pelo menos dois relatórios/arquivos exportados na pasta de relatórios.' 'Yellow'
        Pausa
        return
    }
    $a = $files[0]; $b = $files[1]
    Log ("Mais recente : {0} | {1:dd/MM/yyyy HH:mm} | {2}" -f $a.Name, $a.LastWriteTime, (FormatTam $a.Length)) 'Gray'
    Log ("Anterior     : {0} | {1:dd/MM/yyyy HH:mm} | {2}" -f $b.Name, $b.LastWriteTime, (FormatTam $b.Length)) 'Gray'
    Log 'Comparação simplificada: data, nome e tamanho do arquivo. Para comparação de conteúdo, revisar os relatórios manualmente.' 'DarkYellow'
    Pausa
}

function Exportar-HTMLCSV {
    Titulo 'EXPORTAR RELATÓRIOS HTML / CSV'
    $opt = Read-Host 'Digite H para HTML, C para CSV ou A para ambos'
    if ($opt -match '^[hHaA]$') {
        Diagnostico
    }
    if ($opt -match '^[cCaA]$') {
        $st = Get-StatusPC
        $rows = @()
        $rows += [pscustomobject]@{
            Computador = $env:COMPUTERNAME
            Data = Get-Date
            Sistema = (Get-CimInstance Win32_OperatingSystem).Caption
            LigadoDesde = $st.LigadoDesde
            UptimeDias = $st.Uptime.Days
            RamUsoPct = [math]::Round($st.RamPct,2)
            RamLivre = [math]::Round($st.RamLivre/1GB,2)
            FastStartup = $st.FastStartup
        }
        $csv = Join-Path $PastaRelatorio ("Resumo_{0}_{1:yyyy-MM-dd_HH-mm}.csv" -f $env:COMPUTERNAME,(Get-Date))
        $rows | Export-Csv -NoTypeInformation -Encoding UTF8 -Path $csv
        Log "Resumo CSV salvo em: $csv" 'Green'
        Pausa
    }
}

# =====================================================================
if ($Automatico) {
    Log "Manutenção automática iniciada em $env:COMPUTERNAME" 'Cyan'
    ManutencaoCompleta
    Log "Manutenção automática concluída" 'Cyan'
    exit 0
}

# =====================================================================
# MENU PRINCIPAL v2.2.4
# =====================================================================
while ($true) {
    Aplicar-TemaConsole
    Mostrar-Logo
    $st = Get-StatusPC
    Write-Host ("   Estação ............ {0}" -f $env:COMPUTERNAME) -ForegroundColor White
    Write-Host ("   Inicialização Rápida  {0}" -f $st.FastStartup) -ForegroundColor White
    $corRam = if ($st.RamPct -ge 85) { 'Red' } elseif ($st.RamPct -ge 70) { 'Yellow' } else { 'Green' }
    $corUp  = if ($st.Uptime.TotalDays -ge 7) { 'Yellow' } else { 'White' }
    Write-Host ("   Ligado desde ....... {0:dd/MM/yyyy HH:mm}  (há {1} dia(s) e {2} h)" -f $st.LigadoDesde, $st.Uptime.Days, $st.Uptime.Hours) -ForegroundColor $corUp
    Write-Host ("   Último desligamento  {0}" -f $st.Desligamento) -ForegroundColor $(if ($st.Inesperado) { 'Red' } else { 'White' })
    Write-Host ("   Memória RAM ........ {0} {1:N0}%  ({2} de {3} em uso, {4} livre)" -f (Barra $st.RamPct), $st.RamPct, (FormatTam $st.RamUsada), (FormatTam $st.RamTotal), (FormatTam $st.RamLivre)) -ForegroundColor $corRam
    Write-Host ('─' * 96) -ForegroundColor Cyan
    Write-Host '   DIAGNÓSTICO E INVENTÁRIO' -ForegroundColor Yellow
    Write-Host '   01 - Diagnóstico completo + relatório HTML'
    Write-Host '   02 - Análise de problemas e possíveis causas'
    Write-Host '   03 - Diagnóstico avançado de HD / SSD (SMART)'
    Write-Host '   04 - Inventário de hardware e software'
    Write-Host '   05 - Histórico de erros e telas azuis'
    Write-Host '   06 - Diagnóstico de bateria e energia'
    Write-Host ''
    Write-Host '   MANUTENÇÃO E OTIMIZAÇÃO' -ForegroundColor Yellow
    Write-Host '   07 - Limpeza de arquivos temporários'
    Write-Host '   08 - Otimização de desempenho'
    Write-Host '   09 - Gerenciar programas de inicialização'
    Write-Host '   10 - Reparar Windows (DISM / SFC / CHKDSK)'
    Write-Host '   11 - Atualizações do Windows e drivers'
    Write-Host '   12 - Reparar Windows Update'
    Write-Host '   13 - Gerenciar Inicialização Rápida'
    Write-Host '   14 - Diagnóstico de aplicativos travando'
    Write-Host '   15 - Verificação de malware'
    Write-Host ''
    Write-Host '   REDES E CONECTIVIDADE' -ForegroundColor Yellow
    Write-Host '   16 - Diagnóstico avançado de rede'
    Write-Host '   17 - Teste de latência e perda de pacotes'
    Write-Host '   18 - Diagnóstico DNS e portas TCP'
    Write-Host '   19 - Central de comandos IPCONFIG'
    Write-Host '   20 - Traceroute e diagnóstico de rotas'
    Write-Host '   21 - Reparo da conexão de rede'
    Write-Host '   22 - Diagnóstico de domínio / Active Directory'
    Write-Host ''
    Write-Host '   USUÁRIOS E SEGURANÇA' -ForegroundColor Yellow
    Write-Host '   23 - Gerenciamento de usuários locais'
    Write-Host '   24 - Gerenciamento de perfis de usuários'
    Write-Host '   25 - Backup e restauração de arquivos do usuário'
    Write-Host '   26 - Diagnóstico de problemas de login'
    Write-Host '   27 - Auditoria de segurança do Windows'
    Write-Host ''
    Write-Host '   RECUPERAÇÃO E FERRAMENTAS' -ForegroundColor Yellow
    Write-Host '   28 - Criar ponto de restauração'
    Write-Host '   29 - Restauração do sistema'
    Write-Host '   30 - Recuperação de boot do Windows (guia)'
    Write-Host '   31 - Opções de Modo de Segurança'
    Write-Host '   32 - Central de ferramentas administrativas'
    Write-Host ''
    Write-Host '   GESTÃO E CONTROLE' -ForegroundColor Yellow
    Write-Host '   33 - Histórico de manutenção'
    Write-Host '   34 - Comparar relatórios anteriores'
    Write-Host '   35 - Exportar relatórios HTML / CSV'
    Write-Host '   36 - Manutenção preventiva completa'
    Write-Host '   37 - Desfazer otimizações'
    Write-Host ''
    Write-Host '   00 - Sair'
    Write-Host ''
    $escolha = (Read-Host '  Escolha uma opção').Trim()
    switch ($escolha) {
        '1' { Diagnostico }
        '01' { Diagnostico }
        '2' { AnaliseProblemas }
        '02' { AnaliseProblemas }
        '3' { Diagnostico-ArmazenamentoAvancado }
        '03' { Diagnostico-ArmazenamentoAvancado }
        '4' { Inventario-HardwareSoftware }
        '04' { Inventario-HardwareSoftware }
        '5' { Historico-ErrosBSOD }
        '05' { Historico-ErrosBSOD }
        '6' { Diagnostico-BateriaEnergia }
        '06' { Diagnostico-BateriaEnergia }
        '7' { Limpeza }
        '07' { Limpeza }
        '8' { Otimizar }
        '08' { Otimizar }
        '9' { Inicializacao }
        '09' { Inicializacao }
        '10' { Reparo }
        '11' { Atualizacoes }
        '12' { Reparar-WindowsUpdate }
        '13' { if (Pergunta 'Desativar Inicialização Rápida, mantendo hibernação?') { Desativar-FastStartup }; Pausa }
        '14' { Diagnostico-AppsTravando }
        '15' { Verificacao-Malware }
        '16' { Rede }
        '17' { Teste-LatenciaPerdaPacotes }
        '18' { Diagnostico-DNSPortasTCP }
        '19' { Central-ComandosIPConfig }
        '20' { Traceroute-DiagnosticoRotas }
        '21' { Reparar-ConexaoRede }
        '22' { Diagnostico-DominioAD }
        '23' { Gerenciar-UsuariosLocais }
        '24' { Gerenciar-PerfisUsuarios }
        '25' { Backup-ArquivosUsuario }
        '26' { Diagnostico-ProblemasLogin }
        '27' { Auditoria-SegurancaWindows }
        '28' { Novo-PontoRestauracao; Pausa }
        '29' { Restauracao-Sistema }
        '30' { Recuperacao-Boot-Guia }
        '31' { Opcoes-ModoSeguranca }
        '32' { Central-FerramentasAdministrativas }
        '33' { Historico-Manutencao }
        '34' { Comparar-Relatorios }
        '35' { Exportar-HTMLCSV }
        '36' { ManutencaoCompleta }
        '37' { Desfazer }
        '0' { exit }
        '00' { exit }
        default { }
    }
}