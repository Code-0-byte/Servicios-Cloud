# Crea las dos VM del laboratorio en VirtualBox a partir de la imagen cloud de Ubuntu 24.04.
#
# Requisitos: VirtualBox 7.2, Python con pycdlib, la OVA descargada y verificada.
# Uso (PowerShell, sin privilegios de administrador):
#   .\infra\crear-vms.ps1
# Para rehacer una VM, primero bórrala: VBoxManage unregistervm aliso-app --delete
param(
    [string]$VBox = "D:\Programas\VirtualBox\VBoxManage.exe",
    [string]$Base = "D:\VMs",
    [string]$Ova = "D:\VMs\iso\noble-server-cloudimg-amd64.ova",
    [string]$PyPath = "D:\VMs\tools\py"
)
$ErrorActionPreference = "Stop"

# VBoxManage escribe el progreso en stderr; PowerShell 5.1 lo tomaria como error con "Stop".
function Invoke-VBox {
    $ErrorActionPreference = "Continue"
    & $VBox @args 2>&1 | ForEach-Object { "$_" } | Where-Object { $_ -notmatch '^0%\.\.\.' } | Out-Host
    if ($LASTEXITCODE) { throw "VBoxManage $($args -join ' ') fallo con $LASTEXITCODE" }
}

# Las MAC deben coincidir con infra/hacer-seed.py.
$vms = @(
    @{ Nombre = "aliso-app";   Cpus = 2; RamMB = 4096; DiscoMB = 40960
       Nics = @(@("nat", "080027AA0001"), @("hostonly", "080027AA0002"), @("intnet", "080027AA0003")) },
    @{ Nombre = "aliso-datos"; Cpus = 4; RamMB = 6144; DiscoMB = 61440
       Nics = @(@("nat", "080027AA0011"), @("intnet", "080027AA0012")) }
)

# Clave SSH del laboratorio. Windows OpenSSH exige que solo el dueño pueda leer la privada.
$clave = Join-Path $Base "ssh\aliso_ed25519"
if (-not (Test-Path $clave)) {
    New-Item -ItemType Directory -Force (Split-Path $clave) | Out-Null
    ssh-keygen -t ed25519 -N '""' -C "aliso-lab" -f $clave | Out-Null
    icacls $clave /inheritance:r /grant:r "$($env:USERNAME):(R)" | Out-Null
}

# Config de SSH para entrar por nombre: ssh -F D:\VMs\ssh\config aliso-app (o aliso-datos, que pasa por aliso-app).
$sshDir = (Split-Path $clave) -replace '\\', '/'
@"
Host aliso-app
  HostName 192.168.56.10
Host aliso-datos
  HostName 10.70.20.20
  ProxyJump aliso-app
Host aliso-app aliso-datos
  User aliso
  IdentityFile $sshDir/aliso_ed25519
  UserKnownHostsFile $sshDir/known_hosts
  StrictHostKeyChecking accept-new
  BatchMode yes
"@ | Set-Content (Join-Path (Split-Path $clave) "config") -Encoding ASCII

$hostOnly = (& $VBox list hostonlyifs | Select-String "^Name:\s+(.+)$" | Select-Object -First 1).Matches.Groups[1].Value
New-Item -ItemType Directory -Force (Join-Path $Base "logs"), (Join-Path $Base "seed") | Out-Null

foreach ($vm in $vms) {
    $n = $vm.Nombre
    if ((& $VBox list vms) -match "`"$n`"") { Write-Host "$n ya existe, se omite"; continue }
    Write-Host "Creando $n"

    Invoke-VBox import $Ova --vsys 0 --vmname $n --settingsfile (Join-Path $Base "$n\$n.vbox") --cpus $vm.Cpus --memory $vm.RamMB --eula accept

    # La OVA trae un VMDK que VirtualBox no puede agrandar: se convierte a VDI y se redimensiona.
    $info = & $VBox showvminfo $n --machinereadable
    $m = ($info | Select-String '^"(.+)-0-0"="(.+\.vmdk)"$').Matches[0]
    $ctl, $vmdk = $m.Groups[1].Value, $m.Groups[2].Value
    $vdi = [IO.Path]::ChangeExtension($vmdk, ".vdi")
    Invoke-VBox clonemedium disk $vmdk $vdi --format VDI
    Invoke-VBox storageattach $n --storagectl $ctl --port 0 --device 0 --type hdd --medium $vdi
    Invoke-VBox closemedium disk $vmdk --delete
    Invoke-VBox modifymedium disk $vdi --resize $vm.DiscoMB

    # Redes: 1 NAT (salida a internet), host-only solo en aliso-app, red interna aliso-interna en ambas.
    for ($i = 0; $i -lt $vm.Nics.Count; $i++) {
        $k = $i + 1; $tipo, $mac = $vm.Nics[$i]
        $opts = @("--nic$k", $tipo, "--nictype$k", "virtio", "--macaddress$k", $mac, "--cableconnected$k", "on")
        if ($tipo -eq "hostonly") { $opts += @("--host-only-adapter$k", $hostOnly) }
        if ($tipo -eq "intnet") { $opts += @("--intnet$k", "aliso-interna") }
        Invoke-VBox modifyvm $n @opts
    }
    Invoke-VBox modifyvm $n --uart1 0x3F8 4 --uartmode1 file (Join-Path $Base "logs\$n-serial.log") --audio-enabled off --usb-ohci off --usb-ehci off --usb-xhci off

    # Disco cloud-init con usuario, clave, IP fijas y paquetes.
    $seed = Join-Path $Base "seed\$n-seed.iso"
    $env:PYTHONPATH = $PyPath
    python (Join-Path $PSScriptRoot "hacer-seed.py") $n "$clave.pub" $seed
    if ($LASTEXITCODE) { throw "hacer-seed.py fallo" }
    Invoke-VBox storagectl $n --name seed --add sata --portcount 1
    Invoke-VBox storageattach $n --storagectl seed --port 0 --device 0 --type dvddrive --medium $seed

    Invoke-VBox startvm $n --type headless
}
Write-Host "Listo. cloud-init tarda unos minutos; al terminar crea /var/lib/aliso-listo en cada VM."
