#!/usr/bin/env bash
# Comprobaciones de Kubernetes de la Fase 2. Se ejecuta en aliso-app:
#   bash pruebas/fase2/verificar-k8s.sh {despliegue|cuotas|metricas}
set -euo pipefail
ns=aliso
falla() { echo "FALLA: $*"; exit 1; }

case "$1" in
  despliegue)
    kubectl -n $ns get deploy,pods,svc,ingress -o wide | cut -c1-160
    for d in api worker pasarela; do
      listos=$(kubectl -n $ns get deploy $d -o jsonpath='{.status.readyReplicas}')
      [ "${listos:-0}" -ge 1 ] || falla "$d sin replicas listas"
    done
    [ "$(kubectl -n $ns get deploy api -o jsonpath='{.status.readyReplicas}')" -ge 2 ] || falla "api con menos de 2 replicas"
    systemctl is-active aliso-ingress
    ;;
  cuotas)
    kubectl -n $ns describe resourcequota aliso-cuota
    echo "--- recursos y cuota de red por pod ---"
    kubectl -n $ns get pods -o custom-columns='POD:.metadata.name,REQ:.spec.containers[0].resources.requests,LIM:.spec.containers[0].resources.limits,RED:.metadata.annotations.kubernetes\.io/egress-bandwidth'
    for p in $(kubectl -n $ns get pods -o name); do
      [ -n "$(kubectl -n $ns get "$p" -o jsonpath='{.spec.containers[0].resources.limits.ephemeral-storage}')" ] || falla "$p sin limite de disco"
      [ -n "$(kubectl -n $ns get "$p" -o jsonpath='{.metadata.annotations.kubernetes\.io/egress-bandwidth}')" ] || falla "$p sin cuota de red"
    done
    echo "--- limites tc aplicados por Calico en el nodo ---"
    minikube ssh -- 'for i in $(ls /sys/class/net | grep ^cali); do sudo tc qdisc show dev $i | grep -o "rate [0-9]*Mbit" | sed "s/^/$i /"; done'
    ;;
  metricas)
    for i in $(seq 1 60); do kubectl -n $ns top pods >/dev/null 2>&1 && break; sleep 3; done
    kubectl -n $ns top pods || falla "Metrics Server no entrega metricas"
    for i in $(seq 1 40); do
      objetivo=$(kubectl -n $ns get hpa api -o jsonpath='{.status.currentMetrics[0].resource.current.averageUtilization}')
      [ -n "$objetivo" ] && break; sleep 3
    done
    kubectl -n $ns get hpa api
    [ -n "$objetivo" ] || falla "el HPA no lee el uso de CPU"
    [ "$(kubectl -n $ns get hpa api -o jsonpath='{.spec.minReplicas}-{.spec.maxReplicas}')" = "2-4" ] || falla "HPA no es 2-4"
    ;;
  *) echo "uso: $0 {despliegue|cuotas|metricas}" >&2; exit 2 ;;
esac
