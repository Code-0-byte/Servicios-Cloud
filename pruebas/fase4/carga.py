"""Carga contra la API desde Windows: N hilos consultan un mismo pedido durante S segundos.

Uso: python pruebas/fase4/carga.py [segundos=120] [hilos=16] [url=http://192.168.56.10]

Exito = respuesta HTTP distinta de 5xx en menos de 5 s (el mismo criterio que el tablero de Grafana).
Error = 5xx, conexion rechazada o timeout. Al final imprime una fila cada 10 s (hora, solicitudes,
errores, p95) para cruzarla con la hora de la caida de la replica, y el total.
"""
import collections
import http.client
import json
import sys
import threading
import time
import urllib.parse
import urllib.request

segundos = int(sys.argv[1]) if len(sys.argv) > 1 else 120
hilos = int(sys.argv[2]) if len(sys.argv) > 2 else 16
url = sys.argv[3] if len(sys.argv) > 3 else "http://192.168.56.10"


def p95(ms):
    return sorted(ms)[int(0.95 * (len(ms) - 1))] if ms else 0.0


def resumen(etiqueta, filas):
    ms = [f[1] for f in filas]
    errores = sum(1 for f in filas if f[2])
    return f"{etiqueta:>8}  {len(filas):6d} solicitudes  {errores:5d} errores  p95 {p95(ms):7.1f} ms"


def golpear(pedido, fin, filas):
    # Una conexion keep-alive por hilo, como un cliente real. Abrir una por solicitud agotaba los
    # puertos de Windows a ~500 solicitudes/s y los errores eran del cliente, no de la API.
    conexion = http.client.HTTPConnection(urllib.parse.urlsplit(url).netloc, timeout=5)
    while time.time() < fin:
        t0 = time.time()
        error = None
        try:
            conexion.request("GET", f"/pedidos/{pedido}")
            r = conexion.getresponse()
            r.read()
            if r.status >= 500:
                error = f"HTTP {r.status}"
        except (OSError, http.client.HTTPException) as e:
            error = type(e).__name__
            conexion.close()  # la siguiente solicitud reconecta
        filas.append((t0, (time.time() - t0) * 1000, error))  # append es atomico en CPython


def main():
    cuerpo = json.dumps({"categoria": "hogar", "monto": 40}).encode()
    pedido_req = urllib.request.Request(f"{url}/pedidos", cuerpo, {"Content-Type": "application/json"})
    with urllib.request.urlopen(pedido_req, timeout=10) as r:
        pedido = json.load(r)["pedido_id"]

    inicio = time.time()
    fin = inicio + segundos
    filas = []
    print(f"{time.strftime('%H:%M:%S')} carga: {hilos} hilos, {segundos} s, GET {url}/pedidos/{pedido}", flush=True)
    trabajos = [threading.Thread(target=golpear, args=(pedido, fin, filas)) for _ in range(hilos)]
    for t in trabajos:
        t.start()
    for t in trabajos:
        t.join()

    for desde in range(0, segundos, 10):
        tramo = [f for f in filas if inicio + desde <= f[0] < inicio + desde + 10]
        print(resumen(time.strftime("%H:%M:%S", time.localtime(inicio + desde)), tramo))
    print(resumen("TOTAL", filas) + f"  ({len(filas) / segundos:.1f} solicitudes/s)")
    tipos = collections.Counter(f[2] for f in filas if f[2])
    if tipos:
        print("Errores por tipo:", dict(tipos))


if __name__ == "__main__":
    assert p95([float(i) for i in range(1, 101)]) == 95.0 and p95([]) == 0.0
    main()
