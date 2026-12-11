"""Crea el disco cloud-init (NoCloud, etiqueta cidata) de una VM del laboratorio.

Uso: python hacer-seed.py <aliso-app|aliso-datos> <clave.pub> <salida.iso>
Necesita pycdlib (pip install pycdlib).
"""
import io
import json
import sys

import pycdlib

# Las MAC deben coincidir con las que fija infra/crear-vms.ps1.
VMS = {
    "aliso-app": {
        "nics": {
            "nat": ("08:00:27:aa:00:01", None),
            "hostonly": ("08:00:27:aa:00:02", "192.168.56.10/24"),
            "interna": ("08:00:27:aa:00:03", "10.70.20.10/24"),
        },
        "extra": [
            # kubectl y minikube para la Fase 2 y la prueba de cuota de red.
            'curl -fsSLo /usr/local/bin/kubectl "https://dl.k8s.io/release/$(curl -fsSL https://dl.k8s.io/release/stable.txt)/bin/linux/amd64/kubectl"',
            "curl -fsSLo /usr/local/bin/minikube https://storage.googleapis.com/minikube/releases/latest/minikube-linux-amd64",
            "chmod +x /usr/local/bin/kubectl /usr/local/bin/minikube",
        ],
    },
    "aliso-datos": {
        "nics": {
            "nat": ("08:00:27:aa:00:11", None),
            "interna": ("08:00:27:aa:00:12", "10.70.20.20/24"),
        },
        "extra": [],
    },
}


def user_data(nombre, clave):
    cmds = ["usermod -aG docker aliso", *VMS[nombre]["extra"], "touch /var/lib/aliso-listo"]
    run = "\n".join(f"  - {json_str(c)}" for c in cmds)
    return f"""#cloud-config
hostname: {nombre}
users:
  - name: aliso
    shell: /bin/bash
    sudo: ALL=(ALL) NOPASSWD:ALL
    lock_passwd: true
    ssh_authorized_keys:
      - {clave}
ssh_pwauth: false
package_update: true
packages:
  - docker.io
  - docker-compose-v2
runcmd:
{run}
"""


def json_str(s):
    # YAML acepta cadenas JSON; así no hay problemas con comillas ni con $( ).
    return json.dumps(s)


def network_config(nombre):
    lineas = ["version: 2", "ethernets:"]
    for alias, (mac, ip) in VMS[nombre]["nics"].items():
        lineas += [f"  {alias}:", "    match:", f"      macaddress: \"{mac}\"", f"    set-name: {alias}"]
        lineas += ["    dhcp4: true"] if ip is None else ["    dhcp4: false", f"    addresses: [{ip}]"]
    return "\n".join(lineas) + "\n"


def main():
    nombre, clave_pub, salida = sys.argv[1:4]
    clave = open(clave_pub, encoding="utf-8").read().strip()
    archivos = {
        "user-data": user_data(nombre, clave),
        "meta-data": f"instance-id: {nombre}-1\nlocal-hostname: {nombre}\n",
        "network-config": network_config(nombre),
    }
    iso = pycdlib.PyCdlib()
    iso.new(interchange_level=3, joliet=3, rock_ridge="1.09", vol_ident="cidata")
    for i, (ruta, texto) in enumerate(archivos.items()):
        datos = texto.encode("utf-8")
        iso.add_fp(io.BytesIO(datos), len(datos), f"/F{i}.;1", rr_name=ruta, joliet_path=f"/{ruta}")
    iso.write(salida)
    iso.close()
    print(f"seed creado: {salida}")


if __name__ == "__main__":
    main()
