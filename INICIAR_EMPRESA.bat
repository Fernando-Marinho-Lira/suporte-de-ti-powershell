@echo off
setlocal DisableDelayedExpansion
title SUPORTE DE TI - v2.2.4
set "SCRIPT=%~dp0Suporte_de_TI_2.2.4.ps1"
set "PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if not exist "%SCRIPT%" (
 echo ERRO: mantenha os arquivos BAT e PS1 na mesma pasta.
 pause
 exit /b 1
)
if not exist "%PS%" (
 echo ERRO: Windows PowerShell nao encontrado.
 pause
 exit /b 2
)
"%PS%" -NoProfile -Command "try { $q = [char]34; $a = '-NoProfile -ExecutionPolicy Bypass -NoExit -File ' + $q + $env:SCRIPT + $q; Start-Process -FilePath $env:PS -ArgumentList $a -WorkingDirectory (Split-Path -LiteralPath $env:SCRIPT) -Verb RunAs -ErrorAction Stop } catch { Write-Host ('ERRO: ' + $_.Exception.Message) -ForegroundColor Red; exit 1 }"
if errorlevel 1 (
 echo Nao foi possivel abrir o PowerShell como administrador.
 pause
 exit /b 1
)
exit /b 0