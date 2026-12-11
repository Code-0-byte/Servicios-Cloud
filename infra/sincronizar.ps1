# Copia el repo (sin .git ni evidencias) a ~/Proyecto-Cloud en las dos VM.
# Uso: .\infra\sincronizar.ps1
# Requiere D:\VMs\ssh\config (hosts aliso-app y aliso-datos; aliso-datos pasa por aliso-app).
param([string]$SshConfig = "D:\VMs\ssh\config")
$ErrorActionPreference = "Stop"
$repo = Split-Path $PSScriptRoot
$tgz = Join-Path $env:TEMP "proyecto-cloud.tgz"

# PowerShell 5.1 corrompe datos binarios en tuberias entre programas: se usa un archivo intermedio.
tar -czf $tgz -C $repo --exclude=.git --exclude=evidencias .
if ($LASTEXITCODE) { throw "tar fallo" }
foreach ($vm in "aliso-app", "aliso-datos") {
    scp -q -F $SshConfig $tgz "${vm}:/tmp/proyecto-cloud.tgz"
    ssh -F $SshConfig $vm "rm -rf ~/Proyecto-Cloud && mkdir ~/Proyecto-Cloud && tar -xzf /tmp/proyecto-cloud.tgz -C ~/Proyecto-Cloud 2>/dev/null; find ~/Proyecto-Cloud -name '*.sh' -exec chmod +x {} +"
    if ($LASTEXITCODE) { throw "fallo al copiar a $vm" }
    Write-Host "$vm sincronizada"
}
# Prometheus y Grafana montan archivos de la copia que se acaba de borrar: se recrean para que lean la nueva.
ssh -F $SshConfig aliso-datos "cd ~/Proyecto-Cloud && if docker ps -q -f name=^prometheus$ | grep -q .; then docker compose -f infra/aliso-datos/compose.yaml up -d --force-recreate --no-deps prometheus grafana; fi"
Remove-Item $tgz
