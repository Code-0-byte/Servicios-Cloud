#!/usr/bin/env bash
# Acciones en aliso-datos para pruebas/fase3/validar-fase3.ps1.
set -euo pipefail
cd ~/Proyecto-Cloud
dc() { docker compose -f infra/aliso-datos/compose.yaml "$@"; }
datos=~/datos-spark

case "$1" in
  cluster)  # Master vivo y 2 workers ALIVE.
    curl -s 10.70.20.20:8080/json/ | python3 -c '
import json, sys
d = json.load(sys.stdin)
vivos = [w for w in d["workers"] if w["state"] == "ALIVE"]
print("master:", d["url"], d["status"])
for w in vivos: print("worker:", w["id"], w["host"], w["cores"], "core,", w["memory"], "MiB")
sys.exit(0 if d["status"] == "ALIVE" and len(vivos) == 2 else 1)' ;;
  exportar) dc run --rm -q exportador ;;
  caida-worker)  # Mata el proceso del Worker 2 desde la VM (como un fallo); Docker lo reinicia y vuelve al Master.
    t0=$(date +%s%N)
    echo "$(date +%T) mato el Worker 2 (pid $(docker inspect -f '{{.State.Pid}}' spark-worker-2) en la VM)"
    sudo kill -9 "$(docker inspect -f '{{.State.Pid}}' spark-worker-2)"
    sleep 1
    until bash "$0" cluster >/dev/null 2>&1; do sleep 1; done
    echo "$(date +%T) 2 Workers ALIVE otra vez en $(( ($(date +%s%N) - t0) / 1000000 )) ms (reinicios: $(docker inspect -f '{{.RestartCount}}' spark-worker-2))"
    bash "$0" cluster ;;
  caida-cloudserver)  # Mata el servidor de metadatos; el contenedor termina (wait -n), Docker lo reinicia y S3 vuelve.
    antes=$(docker inspect -f '{{.RestartCount}}' cloudserver)
    t0=$(date +%s%N)
    echo "$(date +%T) mato mdserver.js en cloudserver"
    # El contenedor puede morir antes de que termine el exec y devolver error: no es un fallo.
    docker exec cloudserver pkill -f mdserver.js || true
    until [ "$(docker inspect -f '{{.RestartCount}}' cloudserver)" -gt "$antes" ] && docker exec cloudserver           node -e "require('http').get('http://localhost:8000',()=>process.exit(0)).on('error',()=>process.exit(1))" 2>/dev/null; do sleep 1; done
    echo "$(date +%T) cloudserver reiniciado y respondiendo en $(( ($(date +%s%N) - t0) / 1000000 )) ms"
    dc run --rm -q exportador ;;
  lote)     dc run --rm -q exportador python generar_lote.py 10000 /datos/lote_10000.csv ;;
  reporte)  # $2 = archivo en /datos. Muestra plan fisico, reporte y resumen de ejecutores/cache.
    dc run --rm -q spark-driver /trabajos/reporte.py "/datos/$2" 2>&1 \
      | grep -vE '^(WARNING|Setting default|To adjust|[0-9]{2}/[0-9]{2}/[0-9]{2} )' \
      | sed -n '/=== Plan fisico/,/^$/p;/=== Reporte/,$p' ;;
  ids)      # Lineas del CSV exportado para los pedido_id dados.
    shift; for i in "$@"; do grep "^$i," $datos/pedidos.csv || { echo "falta $i"; exit 1; }; done ;;
  comparar) # $2 = nombre del CSV sin extension. Contrasta Spark con un calculo en Python y revisa la evidencia.
    python3 - "$datos" "$2" <<'EOF'
import csv, glob, json, sys
from collections import defaultdict
from decimal import Decimal
datos, nombre = sys.argv[1], sys.argv[2]
esperado = defaultdict(lambda: [0, 0, Decimal("0.00")])
for f in csv.DictReader(open(f"{datos}/{nombre}.csv")):
    e = esperado[f["categoria"]]; e[0] += 1
    if f["estado"] == "completado": e[1] += 1; e[2] += Decimal(f["monto"])
spark = {f["categoria"]: [int(f["pedidos"]), int(f["ventas"]), Decimal(f["total_ventas"])]
         for f in csv.DictReader(open(glob.glob(f"{datos}/reportes/{nombre}/part-*.csv")[0]))}
for c in sorted(esperado): print(f"{c:12} spark={spark.get(c)} python={esperado[c]}")
ejecutores = [e for e in json.load(open(f"{datos}/evidencia/{nombre}-executors.json")) if e["id"] != "driver"]
for e in ejecutores: print(f"ejecutor {e['id']} en {e['hostPort']}: {e['totalTasks']} tareas")
cache = json.load(open(f"{datos}/evidencia/{nombre}-storage-rdd.json"))
for r in cache: print(f"cache: {r['numCachedPartitions']}/{r['numPartitions']} particiones, {r['memoryUsed']} bytes en memoria, {r['storageLevel']}")
ok = spark == {k: v for k, v in esperado.items()} and len(ejecutores) == 2 \
     and all(e["totalTasks"] > 0 for e in ejecutores) and cache and cache[0]["numCachedPartitions"] > 0
print("COINCIDE" if ok else "NO COINCIDE")
sys.exit(0 if ok else 1)
EOF
    ;;
  *) echo "uso: $0 {cluster|exportar|caida-worker|caida-cloudserver|lote|reporte ARCHIVO|ids ID...|comparar NOMBRE}" >&2; exit 2 ;;
esac
