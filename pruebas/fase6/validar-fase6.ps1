# Pruebas de resiliencia que faltaban tras la Fase 4. Guarda la salida en evidencias/fase6/.
# Requiere todo desplegado (Fase 2 y Compose de aliso-datos). Tarda unos 10 min.
# Uso, desde la raiz del repo: .\pruebas\fase6\validar-fase6.ps1
param(
    [string]$Entrada = "http://192.168.56.10",
    [string]$SshConfig = "D:\VMs\ssh\config"
)
$ErrorActionPreference = "Continue"
$repo = Split-Path (Split-Path $PSScriptRoot)
$dir = Join-Path $repo "evidencias\fase6"
$salida = Join-Path $dir "validacion.txt"
New-Item -ItemType Directory -Force $dir | Out-Null
$fallos = 0

function Test-Paso([string]$nombre, [scriptblock]$prueba) {
    "`n=== $nombre ===" | Tee-Object -FilePath $salida -Append
    try {
        $global:LASTEXITCODE = 0
        & $prueba 2>&1 | ForEach-Object { "$_" } | Tee-Object -FilePath $salida -Append
        if ($LASTEXITCODE) { throw "salio con codigo $LASTEXITCODE" }
        "RESULTADO: OK" | Tee-Object -FilePath $salida -Append
    } catch {
        "$_" | Tee-Object -FilePath $salida -Append
        "RESULTADO: FALLA" | Tee-Object -FilePath $salida -Append
        $script:fallos++
    }
}
function Invoke-Vm([string]$vm, [string]$script, [string]$accion) {
    ssh -F $SshConfig $vm "bash ~/Proyecto-Cloud/pruebas/$script $accion"
    if ($LASTEXITCODE) { throw "$script $accion fallo en $vm" }
}
function Start-Carga([int]$segundos, [int]$hilos, [string]$archivo) {
    Start-Process python -ArgumentList "`"$repo\pruebas\fase4\carga.py`" $segundos $hilos $Entrada" `
        -NoNewWindow -PassThru -RedirectStandardOutput (Join-Path $dir $archivo)
}
# Errores que conto carga.py (linea TOTAL).
function Get-Errores([string]$archivo) {
    $total = Select-String -Path (Join-Path $dir $archivo) -Pattern "TOTAL" | Select-Object -Last 1
    [int]([regex]::Match($total.Line, '(\d+) errores').Groups[1].Value)
}
function Wait-Replicas([int]$n, [int]$maxSegundos) {
    for ($t = 0; $t -lt $maxSegundos; $t += 10) {
        $linea = Invoke-Vm aliso-app fase4/remoto.sh hpa
        if ([int]([regex]::Match($linea, 'replicas=(\d+)').Groups[1].Value) -eq $n) { "$(Get-Date -Format HH:mm:ss) $linea"; return }
        Start-Sleep 10
    }
    throw "la API no llego a $n replicas en $maxSegundos s"
}

"Validacion Fase 6 - $(Get-Date -Format s)" | Set-Content $salida -Encoding UTF8

Test-Paso "1. Caida de una replica con carga alta (16 hilos, 4 replicas) y preStop de 5 s: 0 errores" {
    Wait-Replicas 2 300
    $carga = Start-Carga 180 16 "carga-alta-prestop.txt"
    Wait-Replicas 4 150
    Invoke-Vm aliso-app fase4/remoto.sh reponer
    $carga.WaitForExit()
    Get-Content (Join-Path $dir "carga-alta-prestop.txt") | Select-Object -Last 3
    $e = Get-Errores "carga-alta-prestop.txt"
    if ($e -ne 0) { throw "carga.py conto $e errores" }
}

Test-Paso "2. Caida abrupta de una replica (--grace-period=0 --force) con carga ligera" {
    Wait-Replicas 2 300
    $carga = Start-Carga 60 2 "carga-abrupta.txt"
    Start-Sleep 20
    Invoke-Vm aliso-app fase4/remoto.sh "reponer abrupta"
    $carga.WaitForExit()
    Get-Content (Join-Path $dir "carga-abrupta.txt") | Select-Object -Last 3
    "Errores en la caida abrupta: $(Get-Errores 'carga-abrupta.txt') (se reportan; no hay umbral)"
}

Test-Paso "3. Caida de un Worker de Spark: Docker lo reinicia y el reporte vuelve a usar 2 ejecutores" {
    Invoke-Vm aliso-datos fase3/remoto.sh caida-worker
    $r = Invoke-Vm aliso-datos fase3/remoto.sh "reporte lote_10000.csv"
    $r | Select-String "Ejecutores|Cache" | ForEach-Object { "$_" }
    if (-not ($r -match "Ejecutores: 2")) { throw "el reporte no uso 2 ejecutores" }
}

Test-Paso "4. Caida de un proceso de CloudServer: el contenedor se reinicia y el exportador vuelve a subir el CSV" {
    Invoke-Vm aliso-datos fase3/remoto.sh caida-cloudserver
}

"`nFallos: $fallos" | Tee-Object -FilePath $salida -Append
exit $fallos
