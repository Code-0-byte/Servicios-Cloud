#!/usr/bin/env bash
# Muestra los recursos de la VM y el estado de Docker. Usado por infra/validar-fase0.ps1.
set -euo pipefail
echo "$(hostname): $(nproc) vCPU, $(free -m | awk '/Mem/{print $2}') MiB RAM, disco $(lsblk -dbno SIZE /dev/sda | awk '{printf "%.0f", $1/2^30}') GiB"
df -h / | tail -1
ip -br -4 a | grep -v '^lo'
docker --version
docker compose version
systemctl is-active docker
cloud-init status
