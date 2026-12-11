# Valida la Fase 0 y guarda la salida en evidencias/fase0/.
# Uso (PowerShell, desde la raiz del repo): .\infra\validar-fase0.ps1
param(
    [string]$Clave = "D:\VMs\ssh\aliso_ed25519",
    [string]$App = "192.168.56.10",
    [string]$Datos = "10.70.20.20"
)
$ErrorActionPreference = "Continue"
$repo = Split-Path $PSScriptRoot
$salida = Join-Path $repo "evidencias\fase0\validacion.txt"
New-Item -ItemType Directory -Force (Split-Path $salida) | Out-Null
$ssh = @("-i", $Clave, "-o", "BatchMode=yes", "-o", "ConnectTimeout=5", "-o", "StrictHostKeyChecking=no", "-o", "UserKnownHostsFile=D:\VMs\ssh\known_hosts")
$fallos = 0
# aliso-datos solo se alcanza pasando por aliso-app.
$salto = @("-o", "ProxyCommand=ssh $($ssh -join ' ') -W %h:%p aliso@$App")

# Cada paso falla si lanza un error o si el ultimo comando nativo sale con codigo distinto de 0.
function Test-Paso([string]$nombre, [scriptblock]$prueba) {
    "`n=== $nombre ===" | Tee-Object -FilePath $salida -Append
    try {
        $global:LASTEXITCODE = 0
        & $prueba 2>&1 | ForEach-Object { "$_" } | Tee-Object -FilePath $salida -Append
        $ok = $LASTEXITCODE -eq 0
    } catch {
        "$_" | Tee-Object -FilePath $salida -Append
        $ok = $false
    }
    if ($ok) { "RESULTADO: OK" | Tee-Object -FilePath $salida -Append }
    else { "RESULTADO: FALLA" | Tee-Object -FilePath $salida -Append; $script:fallos++ }
}

"Validacion Fase 0 - $(Get-Date -Format s)" | Set-Content $salida -Encoding UTF8

Test-Paso "1. Windows llega por SSH a aliso-app ($App)" {
    ssh @ssh "aliso@$App" "hostname; ip -br -4 a | grep -v '^lo'"
}
Test-Paso "2. aliso-app llega por SSH a aliso-datos ($Datos) por la red interna" {
    ssh @ssh @salto "aliso@$Datos" "hostname; ip -br -4 a | grep -v '^lo'"
}
Test-Paso "3. Windows NO llega al puerto 22 de aliso-datos (aislamiento)" {
    $t = Test-NetConnection $Datos -Port 22 -WarningAction SilentlyContinue
    "TcpTestSucceeded: $($t.TcpTestSucceeded)"
    if ($t.TcpTestSucceeded) { throw "aliso-datos es accesible desde Windows" }
}
Test-Paso "4. Recursos de las VM (vCPU, RAM, disco) y Docker" {
    $info = Join-Path $PSScriptRoot "info-vm.sh"
    scp @ssh $info "aliso@${App}:/tmp/info-vm.sh"
    ssh @ssh "aliso@$App" "bash /tmp/info-vm.sh"
    if ($LASTEXITCODE) { throw "fallo en aliso-app" }
    scp @ssh @salto $info "aliso@${Datos}:/tmp/info-vm.sh"
    ssh @ssh @salto "aliso@$Datos" "bash /tmp/info-vm.sh"
    if ($LASTEXITCODE) { throw "fallo en aliso-datos" }
}
Test-Paso "5. Dataset de prueba: 3 pedidos, 2 ventas, S/ 100.00" {
    python -c "import csv,sys;from decimal import Decimal as D;r=list(csv.DictReader(open(sys.argv[1])));ok=[x for x in r if x['estado']=='completado'];t=(len(r),len(ok),sum(D(x['monto']) for x in ok));print('pedidos=%d ventas=%d total=%s'%t);sys.exit(t!=(3,2,D('100.00')))" (Join-Path $repo "dataset\pedidos_prueba.csv")
    if ($LASTEXITCODE) { throw "el CSV no cuadra" }
}
Test-Paso "6. Minikube con Calico respeta la cuota de red (10M)" {
    scp @ssh (Join-Path $repo "k8s\pruebas\bandwidth-iperf3.yaml") (Join-Path $repo "k8s\pruebas\probar-bandwidth.sh") "aliso@${App}:/tmp/"
    ssh @ssh "aliso@$App" "bash /tmp/probar-bandwidth.sh /tmp/bandwidth-iperf3.yaml"
    if ($LASTEXITCODE) { throw "la prueba de cuota de red fallo" }
}

"`nFallos: $fallos" | Tee-Object -FilePath $salida -Append
exit $fallos
