#!/usr/bin/env bash
# Prueba de cuota de red en Minikube (Fase 0, parte 4). Se ejecuta en aliso-app:
#   bash k8s/pruebas/probar-bandwidth.sh [ruta/al/bandwidth-iperf3.yaml]
# Pasa si el pod con cuota de 10M mide menos de 15 Mbit/s y el pod sin cuota mide mas de 50.
set -euo pipefail
yaml="${1:-$(dirname "$0")/bandwidth-iperf3.yaml}"

minikube status >/dev/null 2>&1 || minikube start --driver=docker --cni=calico --cpus=2 --memory=2800mb
# Recien creado, el nodo y CoreDNS tardan en estar listos; sin eso el cliente no resuelve el Service.
kubectl wait --for=condition=Ready node --all --timeout=300s
kubectl -n kube-system wait --for=condition=Ready pod -l k8s-app=kube-dns --timeout=300s
kubectl get nodes -o wide
kubectl -n kube-system get pods -l k8s-app=calico-node

kubectl delete -f "$yaml" --ignore-not-found --wait=true
kubectl apply -f "$yaml"
kubectl wait --for=condition=Ready pod/iperf3-servidor pod/iperf3-cliente --timeout=300s
kubectl get pod iperf3-cliente -o jsonpath='{.metadata.annotations}'; echo

# Linea "receiver" de iperf3 -f m: el campo 7 son los Mbits/sec.
echo "--- con cuota (iperf3-cliente, egress 10M) ---"
con=$(kubectl exec iperf3-cliente -- iperf3 -c iperf3-servidor -t 10 -f m | tee /dev/stderr | awk '/receiver/{print $7}')
echo "--- sin cuota (pod temporal) ---"
sin=$(kubectl run iperf3-base --rm -i --restart=Never --image=networkstatic/iperf3 -- -c iperf3-servidor -t 5 -f m | tee /dev/stderr | awk '/receiver/{print $7}')

kubectl delete -f "$yaml" --wait=false
echo "con cuota: ${con} Mbit/s | sin cuota: ${sin} Mbit/s"
awk -v c="$con" -v s="$sin" 'BEGIN { exit !(c > 0 && c < 15 && s > 50) }' && echo "CUOTA DE RED: OK" || { echo "CUOTA DE RED: NO SE APLICA (usar plan B con tc)"; exit 1; }
