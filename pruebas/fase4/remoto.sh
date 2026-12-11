#!/usr/bin/env bash
# Acciones para pruebas/fase4/validar-fase4.ps1.
# En aliso-app: hpa, reponer. En aliso-datos: objetivos, grafana, metricas MINUTOS.
set -euo pipefail

prom() {  # Consulta instantanea a Prometheus: una linea "etiquetas valor" por serie.
  python3 - "$1" <<'EOF'
import json, sys, urllib.parse, urllib.request
q = urllib.parse.urlencode({"query": sys.argv[1]})
for s in json.load(urllib.request.urlopen(f"http://10.70.20.20:9090/api/v1/query?{q}"))["data"]["result"]:
    etiquetas = " ".join(f"{k}={v}" for k, v in s["metric"].items() if k not in ("__name__", "job"))
    print(f"  {etiquetas} {float(s['value'][1]):.2f}")
EOF
}

case "$1" in
  hpa)
    kubectl -n aliso get hpa api -o jsonpath='cpu={.status.currentMetrics[0].resource.current.averageUtilization}% replicas={.status.currentReplicas} deseadas={.status.desiredReplicas}{"\n"}' ;;
  reponer)  # Borra una replica de la API y mide hasta que su reemplazo esta Ready.
    # Con $2 = abrupta el pod se borra sin apagado ordenado (sin preStop ni espera): simula una caida.
    antes=$(kubectl -n aliso get pod -l app=api -o jsonpath='{.items[*].metadata.name}')
    victima=${antes%% *}
    echo "$(date +%T) borro $victima (replicas: $antes)"
    t0=$(date +%s%N)
    kubectl -n aliso delete pod "$victima" --wait=false ${2:+--grace-period=0 --force}
    until nuevo=$(kubectl -n aliso get pod -l app=api -o jsonpath='{.items[*].metadata.name}' | tr ' ' '\n' \
                  | grep -vxF -f <(tr ' ' '\n' <<<"$antes") | head -1); do sleep 0.2; done
    echo "$(date +%T) Kubernetes creo $nuevo en $(( ($(date +%s%N) - t0) / 1000000 )) ms"
    kubectl -n aliso wait --for=condition=Ready "pod/$nuevo" --timeout=120s >/dev/null
    echo "$(date +%T) $nuevo Ready: reposicion en $(( ($(date +%s%N) - t0) / 1000000 )) ms"
    kubectl -n aliso rollout status deploy/api --timeout=60s >/dev/null
    kubectl -n aliso get deploy api --no-headers ;;
  objetivos)  # Todo lo que Prometheus lee esta arriba.
    prom up
    [ "$(prom 'min(up)' | awk '{print $NF}')" = "1.00" ] ;;
  grafana)  # Grafana sano y el tablero provisionado con sus paneles.
    curl -sf 10.70.20.20:3000/api/health | grep -q '"database": "ok"'
    curl -sf 10.70.20.20:3000/api/dashboards/uid/aliso \
      | python3 -c 'import json,sys; d=json.load(sys.stdin)["dashboard"]; print(d["title"]); [print("  panel:", p["title"]) for p in d["panels"]]' ;;
  metricas)  # $2 = minutos hacia atras. Mismas consultas que el tablero, resumidas en la ventana.
    m=$2
    sel='nginx_ingress_controller_requests{namespace="aliso"}'
    echo "Solicitudes a la API (NGINX), ultimos $m min:"; prom "sum(increase($sel[${m}m]))"
    echo "Solicitudes exitosas (%):"; prom "100 * sum(increase(nginx_ingress_controller_requests{namespace=\"aliso\",status!~\"5..\"}[${m}m])) / sum(increase($sel[${m}m]))"
    echo "Latencia p95 (ms):"; prom "1000 * histogram_quantile(0.95, sum by (le) (rate(nginx_ingress_controller_request_duration_seconds_bucket{namespace=\"aliso\"}[${m}m])))"
    echo "CPU maxima por VM (%):"; prom "max_over_time((100 * (1 - avg by (vm) (rate(node_cpu_seconds_total{mode=\"idle\"}[30s]))))[${m}m:5s])"
    echo "RAM maxima por VM (%):"; prom "max_over_time((100 * (1 - node_memory_MemAvailable_bytes / node_memory_MemTotal_bytes))[${m}m:5s])" ;;
  *) echo "uso: $0 {hpa|reponer [abrupta]|objetivos|grafana|metricas MINUTOS}" >&2; exit 2 ;;
esac
