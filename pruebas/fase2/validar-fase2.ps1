# Valida los hitos de la Fase 2 y guarda la salida en evidencias/fase2/validacion.txt.
# Requiere el despliegue hecho (bash k8s/desplegar.sh en aliso-app) y el repo sincronizado.
# Uso, desde la raiz del repo: .\pruebas\fase2\validar-fase2.ps1
param(
    [string]$Entrada = "http://192.168.56.10",
    [string]$SshConfig = "D:\VMs\ssh\config"
)
$ErrorActionPreference = "Continue"
$repo = Split-Path (Split-Path $PSScriptRoot)
$salida = Join-Path $repo "evidencias\fase2\validacion.txt"
New-Item -ItemType Directory -Force (Split-Path $salida) | Out-Null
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
function Invoke-K8s([string]$accion) { ssh -F $SshConfig aliso-app "bash ~/Proyecto-Cloud/pruebas/fase2/verificar-k8s.sh $accion" }

"Validacion Fase 2 - $(Get-Date -Format s)" | Set-Content $salida -Encoding UTF8

Test-Paso "1. Deployments listos (api con 2 replicas), Services, Ingress NGINX y puerto 80 publicado" { Invoke-K8s despliegue }

Test-Paso "2. Prueba comun por NGINX: 3 pedidos hogar (40, 60, 15) -> 2 ventas, S/ 100.00" {
    $ids = @()
    foreach ($m in 40, 60, 15) {
        $r = Invoke-RestMethod -Method Post -Uri "$Entrada/pedidos" -ContentType "application/json" -Body "{`"categoria`":`"hogar`",`"monto`":$m}" -TimeoutSec 10
        $ids += $r.pedido_id
        "POST $Entrada/pedidos monto $m -> $($r.estado) $($r.pedido_id)"
    }
    $total = 0; $ventas = 0
    foreach ($id in $ids) {
        for ($i = 0; $i -lt 30; $i++) {
            $g = Invoke-RestMethod "$Entrada/pedidos/$id" -TimeoutSec 10
            if ($g.estado -ne "pendiente") { break }
            Start-Sleep 1
        }
        "GET $Entrada/pedidos/$id -> $($g.estado) S/ $($g.monto)"
        if ($g.estado -eq "completado") { $ventas++; $total += $g.monto }
    }
    $rep = "$($ids.Count) pedidos, $ventas ventas, S/ " + $total.ToString("0.00", [Globalization.CultureInfo]::InvariantCulture)
    "Reporte: $rep"
    if ($rep -ne "3 pedidos, 2 ventas, S/ 100.00") { throw "el reporte no cuadra" }
}

Test-Paso "3. Cuotas de CPU, RAM, disco y red visibles" { Invoke-K8s cuotas }

Test-Paso "4. La cuota de red se respeta (iperf3: 10M con cuota vs sin cuota)" {
    ssh -F $SshConfig aliso-app "set -o pipefail; bash ~/Proyecto-Cloud/k8s/pruebas/probar-bandwidth.sh 2>&1 | grep -E 'receiver|cuota|CUOTA'"
}

Test-Paso "5. Metrics Server entrega metricas y el HPA (2 a 4) las lee" { Invoke-K8s metricas }

"`nFallos: $fallos" | Tee-Object -FilePath $salida -Append
exit $fallos
