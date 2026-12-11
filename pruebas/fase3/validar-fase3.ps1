# Valida los hitos de la Fase 3 y guarda la salida en evidencias/fase3/.
# Requiere Fase 2 desplegada (API en http://192.168.56.10) y los servicios de aliso-datos arriba.
# Uso, desde la raiz del repo: .\pruebas\fase3\validar-fase3.ps1
param(
    [string]$Entrada = "http://192.168.56.10",
    [string]$SshConfig = "D:\VMs\ssh\config"
)
$ErrorActionPreference = "Continue"
$repo = Split-Path (Split-Path $PSScriptRoot)
$dir = Join-Path $repo "evidencias\fase3"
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
function Invoke-Datos([string]$accion) {
    ssh -F $SshConfig aliso-datos "bash ~/Proyecto-Cloud/pruebas/fase3/remoto.sh $accion"
    if ($LASTEXITCODE) { throw "remoto.sh $accion fallo" }
}

"Validacion Fase 3 - $(Get-Date -Format s)" | Set-Content $salida -Encoding UTF8

Test-Paso "1. Cluster Spark: Master y 2 Workers vivos" { Invoke-Datos cluster }

Test-Paso "2. Prueba comun con Spark: dataset/pedidos_prueba.csv -> hogar 3 pedidos, 2 ventas, S/ 100.00" {
    Invoke-Datos "reporte pedidos_prueba.csv"
    Invoke-Datos "comparar pedidos_prueba"
    $csv = ssh -F $SshConfig aliso-datos "cat ~/datos-spark/reportes/pedidos_prueba/part-*.csv"
    if ($csv -notcontains "hogar,3,2,100.00") { throw "el reporte no da hogar,3,2,100.00" }
}

Test-Paso "3. Pedidos reales: API -> DynamoDB -> CSV -> CloudServer -> Spark" {
    $ids = @()
    foreach ($m in 40, 60, 15) {
        $r = Invoke-RestMethod -Method Post -Uri "$Entrada/pedidos" -ContentType "application/json" -Body "{`"categoria`":`"hogar`",`"monto`":$m}" -TimeoutSec 10
        $ids += $r.pedido_id
        "POST monto $m -> $($r.pedido_id)"
    }
    foreach ($id in $ids) {
        for ($i = 0; $i -lt 30 -and (Invoke-RestMethod "$Entrada/pedidos/$id").estado -eq "pendiente"; $i++) { Start-Sleep 1 }
    }
    Invoke-Datos exportar
    "--- los 3 pedidos en el CSV recuperado de CloudServer ---"
    Invoke-Datos "ids $($ids -join ' ')"
    Invoke-Datos "reporte pedidos.csv"
    Invoke-Datos "comparar pedidos"
}

Test-Paso "4. Lote sintetico de 10 000 filas repartido en los 2 ejecutores, con cache" {
    Invoke-Datos lote
    Invoke-Datos "reporte lote_10000.csv"
    Invoke-Datos "comparar lote_10000"
}

Test-Paso "5. Copia de la evidencia de la UI de Spark y de los reportes" {
    Remove-Item -Recurse -Force (Join-Path $dir "evidencia"), (Join-Path $dir "reportes") -ErrorAction SilentlyContinue
    scp -q -r -F $SshConfig "aliso-datos:datos-spark/evidencia" "aliso-datos:datos-spark/reportes" $dir
    # Los .crc y _SUCCESS son marcas internas de Spark; no aportan a la evidencia.
    Get-ChildItem -Recurse -Force $dir -Include *.crc, _SUCCESS | Remove-Item -Force
    Get-ChildItem -Recurse $dir -File | Where-Object Name -ne "validacion.txt" | ForEach-Object { $_.FullName.Substring($repo.Length + 1) }
}

"`nFallos: $fallos" | Tee-Object -FilePath $salida -Append
exit $fallos
