#!/usr/bin/env bash
# Despliega la Fase 2 en Minikube y lo que aliso-app aporta al monitoreo de la Fase 4
# (metricas de NGINX y Node Exporter). Se ejecuta en aliso-app desde la raiz del repo:
#   bash k8s/desplegar.sh
# Es idempotente: se puede repetir tras cambiar codigo o manifiestos.
set -euo pipefail
cd "$(dirname "$0")/.."

# El Compose de la Fase 1 compite por la RAM de la VM (4 GiB) y ya no se usa.
docker compose -f infra/aliso-app/compose.yaml down 2>/dev/null || true

minikube status >/dev/null 2>&1 || minikube start --driver=docker --cni=calico --cpus=2 --memory=2800mb
minikube addons enable ingress
minikube addons enable metrics-server

# Las imagenes se construyen en el Docker de la VM y se copian al nodo de Minikube.
docker compose -f infra/aliso-app/compose.yaml build
for img in aliso/api:0.1 aliso/worker:0.1 aliso/pasarela:0.1; do
  minikube image load "$img"
done

# El addon trae NGINX sin metricas; Prometheus las usa para la latencia y el exito de la API (Fase 4).
# Se repite en cada despliegue porque `addons enable` restaura los argumentos originales.
# Sin --metrics-per-undefined-host no hay metricas por solicitud: el Ingress de la API no declara host.
kubectl -n ingress-nginx get deploy ingress-nginx-controller -o jsonpath='{.spec.template.spec.containers[0].args}' | grep -q metrics-per-undefined-host \
  || kubectl -n ingress-nginx patch deploy ingress-nginx-controller --type=json -p '[
       {"op":"add","path":"/spec/template/spec/containers/0/args/-","value":"--enable-metrics=true"},
       {"op":"add","path":"/spec/template/spec/containers/0/args/-","value":"--metrics-per-undefined-host=true"}]'
kubectl -n ingress-nginx rollout status deploy/ingress-nginx-controller --timeout=300s
kubectl apply -f k8s/
# Si la imagen cambio con el mismo tag, solo un reinicio hace que los pods la usen.
kubectl -n aliso rollout restart deployment
kubectl -n aliso rollout status deployment --timeout=300s

# El nodo de Minikube (192.168.49.2) solo se ve dentro de la VM. socat publica sus puertos:
#   aliso-ingress:  192.168.56.10:80 -> NGINX, para que Windows llegue a http://192.168.56.10/
#   aliso-metricas: 10.70.20.10:10254 -> metricas de NGINX, para Prometheus en aliso-datos
#   aliso-estado:   10.70.20.10:30255 -> kube-state-metrics (replicas y HPA), para Prometheus
publicar() {  # $1 servicio, $2 ip de escucha, $3 puerto de escucha, $4 puerto en el nodo
  nodo=$(minikube ip)
  # Se rehace la unidad si no existe o si la IP del nodo cambio (por ejemplo tras `minikube delete`).
  grep -q "TCP:${nodo}:$4\$" "/etc/systemd/system/$1.service" 2>/dev/null && systemctl is-active --quiet "$1" && return
  command -v socat >/dev/null || sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -qq socat
  sudo tee "/etc/systemd/system/$1.service" >/dev/null <<EOF
[Unit]
Description=Publica el puerto $4 de Minikube en $2:$3
After=network-online.target docker.service

[Service]
ExecStart=/usr/bin/socat TCP-LISTEN:$3,bind=$2,fork,reuseaddr TCP:${nodo}:$4
Restart=always

[Install]
WantedBy=multi-user.target
EOF
  sudo systemctl daemon-reload
  sudo systemctl enable "$1"
  sudo systemctl restart "$1"
}
publicar aliso-ingress 192.168.56.10 80 80
publicar aliso-metricas 10.70.20.10 10254 30254
publicar aliso-estado 10.70.20.10 30255 30255

docker compose -f monitoreo/node-exporter.yaml up -d

kubectl -n aliso get deploy,svc,ingress,hpa
