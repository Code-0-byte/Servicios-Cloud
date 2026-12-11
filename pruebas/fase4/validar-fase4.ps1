# Valida los hitos de la Fase 4 y guarda la salida en evidencias/fase4/.
# Requiere Fase 2 desplegada (k8s/desplegar.sh) y el Compose de aliso-datos arriba. Tarda unos 10 min.
# Uso, desde la raiz del repo: .\pruebas\fase4\validar-fase4.ps1
param(
    [string]$Entrada = "http://192.168.56.10",
    [string]$SshConfig = "D:\VMs\ssh\config"
)
$ErrorActionPreference = "Continue"
$repo = Split-Path (Split-Path $PSScriptRoot)
$dir = Join-Path $repo "evidencias\fase4"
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
function Invoke-Vm([string]$vm, [string]$accion) {
    ssh -F $SshConfig $vm "bash ~/Proyecto-Cloud/pruebas/fase4/remoto.sh $accion"
    if ($LASTEXITCODE) { throw "remoto.sh $accion fallo en $vm" }
}
function Start-Carga([int]$segundos, [int]$hilos, [string]$archivo) {
    Start-Process python -ArgumentList "`"$PSScriptRoot\carga.py`" $segundos $hilos $Entrada" `
        -NoNewWindow -PassThru -RedirectStandardOutput (Join-Path $dir $archivo)
}
# Consulta el HPA cada 10 s hasta que el numero de replicas cumpla la condicion.
function Wait-Replicas([string]$que, [scriptblock]$condicion, [int]$maxSegundos) {
    $t0 = Get-Date
    while ($true) {
        $linea = Invoke-Vm aliso-app hpa
        "$(Get-Date -Format HH:mm:ss) $linea"
        $seg = [int]((Get-Date) - $t0).TotalSeconds
        if (& $condicion ([int]([regex]::Match($linea, 'replicas=(\d+)').Groups[1].Value))) { "$que en $seg s"; return }
        if ($seg -ge $maxSegundos) { throw "el HPA no $que en $maxSegundos s" }
        Start-Sleep 10
    }
}

"Validacion Fase 4 - $(Get-Date -Format s)" | Set-Content $salida -Encoding UTF8

Test-Paso "1. Prometheus lee Node Exporter de las 2 VM y las metricas HTTP de la API (NGINX)" { Invoke-Vm aliso-datos objetivos }

Test-Paso "2. Grafana con el tablero de CPU, RAM, latencia p95 y solicitudes exitosas" { Invoke-Vm aliso-datos grafana }

$inicio = Get-Date
Test-Paso "3. Caida de una replica de la API durante las consultas (carga ligera: 2 hilos, 60 s)" {
    Wait-Replicas "volvio a 2 replicas" { param($n) $n -eq 2 } 300
    $carga = Start-Carga 60 2 "carga-reposicion.txt"
    Start-Sleep 20
    Invoke-Vm aliso-app reponer
    $carga.WaitForExit()
    Get-Content (Join-Path $dir "carga-reposicion.txt")
}

Test-Paso "4. HPA: sube con carga (16 hilos, 150 s) y baja solo al retirarla" {
    $carga = Start-Carga 150 16 "carga-hpa.txt"
    Wait-Replicas "subio de 2 replicas" { param($n) $n -gt 2 } 150
    $carga.WaitForExit()
    Get-Content (Join-Path $dir "carga-hpa.txt")
    "--- carga retirada ---"
    Wait-Replicas "bajo a 2 replicas" { param($n) $n -eq 2 } 300
}

Test-Paso "5. Lo que registro Prometheus durante las pruebas 3 y 4" {
    Invoke-Vm aliso-datos "metricas $([math]::Ceiling(((Get-Date) - $inicio).TotalMinutes))"
}

"`nFallos: $fallos" | Tee-Object -FilePath $salida -Append
exit $fallos
