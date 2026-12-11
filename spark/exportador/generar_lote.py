"""Genera un lote sintetico de pedidos con el esquema del contrato (parte 5).

Uso: python generar_lote.py [filas] [salida]   (por defecto 10000 filas en /datos/lote_10000.csv)
Con la misma semilla siempre sale el mismo archivo, asi los resultados se pueden comparar.
"""
import csv
import random
import sys
import uuid
from datetime import datetime, timedelta, timezone
from decimal import Decimal

CATEGORIAS = ["hogar", "electronica", "ropa", "alimentos"]
MINIMO = Decimal("20.00")  # La pasarela simulada rechaza los pagos menores.


def filas(n, semilla=2026):
    rnd = random.Random(semilla)
    inicio = datetime(2026, 11, 1, tzinfo=timezone.utc)
    for _ in range(n):
        monto = Decimal(rnd.randint(500, 50000)) / 100
        yield {
            "pedido_id": str(uuid.UUID(int=rnd.getrandbits(128), version=4)),
            "fecha": (inicio + timedelta(seconds=rnd.randint(0, 30 * 86400))).strftime("%Y-%m-%dT%H:%M:%SZ"),
            "categoria": rnd.choice(CATEGORIAS),
            "monto": f"{monto:.2f}",
            "estado": "completado" if monto >= MINIMO else "fallido",
        }


if __name__ == "__main__":
    n = int(sys.argv[1]) if len(sys.argv) > 1 else 10000
    salida = sys.argv[2] if len(sys.argv) > 2 else f"/datos/lote_{n}.csv"
    with open(salida, "w", newline="") as f:
        w = csv.DictWriter(f, fieldnames=["pedido_id", "fecha", "categoria", "monto", "estado"], lineterminator="\n")
        w.writeheader()
        w.writerows(filas(n))
    print(f"{n} filas escritas en {salida}")
