# Valida los hitos de la Fase 1 desde Windows y guarda la salida en evidencias/fase1/.
# Requiere los servicios arriba y el repo sincronizado (.\infra\sincronizar.ps1).
# Uso, desde la raiz del repo: .\pruebas\fase1\validar-fase1.ps1
# Por defecto prueba el despliegue en Kubernetes (Fase 2 en adelante) y guarda validacion-k8s.txt.
# Contra el Compose de la Fase 1: -Api http://192.168.56.10:5000 -Archivo validacion.txt
param(
    [string]$Api = "http://192.168.56.10",
    [string]$Archivo = "validacion-k8s.txt",
    [string]$SshConfig = "D:\VMs\ssh\config"
)
$ErrorActionPreference = "Continue"
$repo = Split-Path (Split-Path $PSScriptRoot)
$salida = Join-Path $repo "evidencias\fase1\$Archivo"
New-Item -ItemType Directory -Force (Split-Path $salida) | Out-Null
$remoto = "~/Proyecto-Cloud/pruebas/fase1/remoto.sh"
$fallos = 0

function Invoke-Remoto([string]$vm, [string]$accion) {
    $r = ssh -F $SshConfig $vm "$remoto $accion"
    if ($LASTEXITCODE) { throw "remoto.sh $accion fallo en $vm" }
    return ($r -join "`n").Trim()
}

# Devuelve codigo HTTP, cuerpo JSON y cabecera X-Cache; no lanza error con 4xx/5xx.
function Invoke-Api([string]$metodo, [string]$ruta, [string]$cuerpo) {
    $p = @{ UseBasicParsing = $true; Method = $metodo; Uri = "$Api$ruta"; TimeoutSec = 10 }
    if ($cuerpo) { $p.ContentType = "application/json"; $p.Body = $cuerpo }
    try {
        $r = Invoke-WebRequest @p
        $texto = $r.Content
    } catch {
        # PowerShell 5.1 lanza error con 4xx/5xx; el cuerpo queda en ErrorDetails.
        $r = $_.Exception.Response
        if (-not $r) { throw }
        $texto = $_.ErrorDetails.Message
    }
    $json = try { $texto | ConvertFrom-Json } catch { $null }
    return @{ Codigo = [int]$r.StatusCode; Json = $json; Cache = $r.Headers["X-Cache"]; Location = $r.Headers["Location"] }
}

function Wait-Estado([string]$id, [string[]]$esperados, [int]$segundos = 40) {
    for ($i = 0; $i -lt $segundos; $i++) {
        $g = Invoke-Api GET "/pedidos/$id"
        if ($esperados -contains $g.Json.estado) { return $g }
        Start-Sleep 1
    }
    return $g
}

function Wait-Log([string]$desde, [string]$patron, [int]$segundos) {
    for ($i = 0; $i -lt $segundos; $i += 2) {
        $l = Invoke-Remoto aliso-app "logs $desde"
        if ($l -match $patron) { return $l }
        Start-Sleep 2
    }
    throw "no aparecio '$patron' en los logs del worker en $segundos s"
}

function Test-Paso([string]$nombre, [scriptblock]$prueba) {
    "`n=== $nombre ===" | Tee-Object -FilePath $salida -Append
    try {
        & $prueba 2>&1 | ForEach-Object { "$_" } | Tee-Object -FilePath $salida -Append
        "RESULTADO: OK" | Tee-Object -FilePath $salida -Append
    } catch {
        "$_" | Tee-Object -FilePath $salida -Append
        "RESULTADO: FALLA" | Tee-Object -FilePath $salida -Append
        $script:fallos++
    }
}
function Assert-Igual($obtenido, $esperado, [string]$que) {
    if ("$obtenido" -ne "$esperado") { throw "$que`: se esperaba '$esperado' y llego '$obtenido'" }
    "$que = $obtenido"
}

"Validacion Fase 1 contra $Api - $(Get-Date -Format s)" | Set-Content $salida -Encoding UTF8
$ids = @{}

Test-Paso "1. Pruebas unitarias de la API y del worker" {
    ssh -F $SshConfig aliso-app "docker run --rm aliso/api:0.1 python -m unittest 2>&1 | tail -3; docker run --rm aliso/worker:0.1 python -m unittest 2>&1 | tail -3"
    if ($LASTEXITCODE) { throw "fallaron las pruebas unitarias" }
}
Test-Paso "2. La API rechaza pedidos invalidos con 400" {
    foreach ($c in '{"categoria":"juguetes","monto":10}', '{"categoria":"hogar","monto":-5}', '{"categoria":"hogar","monto":1.234}', 'no es json') {
        $r = Invoke-Api POST "/pedidos" $c
        Assert-Igual $r.Codigo 400 "POST $c -> $($r.Json.error)"
    }
}
Test-Paso "3. Prueba comun: 3 pedidos hogar (40, 60, 15) -> 2 completados, 1 fallido, S/ 100" {
    foreach ($m in 40, 60, 15) {
        $r = Invoke-Api POST "/pedidos" "{`"categoria`":`"hogar`",`"monto`":$m}"
        Assert-Igual $r.Codigo 202 "POST monto $m"
        Assert-Igual $r.Location "/pedidos/$($r.Json.pedido_id)" "  Location"
        $ids[$m] = $r.Json.pedido_id
    }
    $total = 0; $ventas = 0
    foreach ($m in 40, 60, 15) {
        $g = Wait-Estado $ids[$m] "completado", "fallido"
        "GET $($ids[$m]) -> $($g.Codigo) $($g.Json | ConvertTo-Json -Compress)"
        if ($g.Json.estado -eq "completado") { $ventas++; $total += $g.Json.monto }
    }
    $soles = $total.ToString("0.00", [Globalization.CultureInfo]::InvariantCulture)
    Assert-Igual "$($ids.Count) pedidos, $ventas ventas, S/ $soles" "3 pedidos, 2 ventas, S/ 100.00" "Reporte"
    Assert-Igual (Invoke-Api GET "/pedidos/$($ids[15])").Json.estado "fallido" "Estado del pedido de S/ 15"
}
Test-Paso "4. GET por ID: 404 si no existe y cache en Redis" {
    Assert-Igual (Invoke-Api GET "/pedidos/no-existe").Codigo 404 "GET /pedidos/no-existe"
    Assert-Igual (Invoke-Api GET "/pedidos/$($ids[40])").Cache "HIT" "Segunda consulta del pedido de S/ 40, X-Cache"
}
Test-Paso "5. GET funciona con Redis detenido" {
    Invoke-Remoto aliso-datos "redis stop"
    try {
        $g = Invoke-Api GET "/pedidos/$($ids[60])"
        Assert-Igual $g.Codigo 200 "GET con Redis detenido"
        Assert-Igual $g.Json.estado "completado" "  estado"
        Assert-Igual $g.Cache "MISS" "  X-Cache (leido de DynamoDB)"
    } finally { Invoke-Remoto aliso-datos "redis start" }
}
Test-Paso "6. Un mensaje repetido no duplica el registro ni cobra de nuevo" {
    $desde = Invoke-Remoto aliso-app hora
    "mensaje reenviado: " + (Invoke-Remoto aliso-datos "dup $($ids[40]) 40.00")
    $l = Wait-Log $desde "duplicado" 30
    ($l -split "`n" | Select-String "duplicado") -join "`n"
    Assert-Igual (Invoke-Remoto aliso-datos "contar $($ids[40])") 1 "Registros con ese pedido_id"
    Assert-Igual (Invoke-Api GET "/pedidos/$($ids[40])").Json.estado "completado" "Estado"
}
Test-Paso "7. Un mensaje defectuoso termina en pedidos-dlq" {
    Invoke-Remoto aliso-datos "purgar-dlq" | Out-Null
    $desde = Invoke-Remoto aliso-app hora
    "mensaje defectuoso enviado: " + (Invoke-Remoto aliso-datos "malo")
    $n = 0
    for ($i = 0; $i -lt 60 -and $n -lt 1; $i += 3) { Start-Sleep 3; $n = [int](Invoke-Remoto aliso-datos "dlq") }
    (Invoke-Remoto aliso-app "logs $desde") -split "`n" | Select-String "defectuoso" | ForEach-Object { "$_" }
    Assert-Igual $n 1 "Mensajes en pedidos-dlq"
}
Test-Paso "8. Circuit Breaker: se abre con la pasarela pausada y se cierra al recuperarse" {
    $desde = Invoke-Remoto aliso-app hora
    Invoke-Remoto aliso-app "pasarela pause"
    try {
        $r = Invoke-Api POST "/pedidos" '{"categoria":"hogar","monto":50}'
        Assert-Igual $r.Codigo 202 "POST monto 50 con la pasarela pausada"
        $l = Wait-Log $desde "ABIERTO" 40
        ($l -split "`n" | Select-String "pasarela no disponible|ABIERTO") -join "`n"
        Assert-Igual (Invoke-Api GET "/pedidos/$($r.Json.pedido_id)").Json.estado "pendiente" "Estado mientras el circuito esta abierto"
    } finally { Invoke-Remoto aliso-app "pasarela unpause" }
    $l = Wait-Log $desde "CERRADO" 60
    ($l -split "`n" | Select-String "CERRADO") -join "`n"
    Assert-Igual (Wait-Estado $r.Json.pedido_id "completado" 20).Json.estado "completado" "Estado tras recuperarse la pasarela"
}

"`nFallos: $fallos" | Tee-Object -FilePath $salida -Append
exit $fallos
