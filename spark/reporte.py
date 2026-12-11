"""Reporte de ventas por categoria con Spark (parte 5).

Uso (en aliso-datos):
  docker compose -f infra/aliso-datos/compose.yaml run --rm spark-driver /trabajos/reporte.py <entrada.csv> [pausa_s]

Escribe el reporte en /datos/reportes/<nombre>/ y la evidencia de la UI (ejecutores, almacenamiento
y etapas) en /datos/evidencia/<nombre>-*.json. Con pausa_s > 0 deja la UI en :4040 abierta para capturas.
"""
import json
import os
import sys
import time
import urllib.request

from pyspark.sql import SparkSession
from pyspark.sql import functions as F
from pyspark.sql.types import DecimalType, StringType, StructField, StructType

ESQUEMA = StructType([
    StructField("pedido_id", StringType()),
    StructField("fecha", StringType()),
    StructField("categoria", StringType()),
    StructField("monto", DecimalType(12, 2)),
    StructField("estado", StringType()),
])


def guardar_evidencia(spark, nombre):
    """Copia lo que muestra la UI de Spark (pestanas Executors, Storage y Stages) a JSON."""
    app = spark.sparkContext.applicationId
    os.makedirs("/datos/evidencia", exist_ok=True)
    for vista in ("executors", "storage/rdd", "stages"):
        with urllib.request.urlopen(f"http://localhost:4040/api/v1/applications/{app}/{vista}") as r:
            datos = json.load(r)
        with open(f"/datos/evidencia/{nombre}-{vista.replace('/', '-')}.json", "w") as f:
            json.dump(datos, f, indent=2)
    return app


def main():
    entrada = sys.argv[1]
    pausa = int(sys.argv[2]) if len(sys.argv) > 2 else 0
    nombre = os.path.splitext(os.path.basename(entrada))[0]
    spark = SparkSession.builder.appName(f"reporte-ventas-{nombre}").getOrCreate()
    spark.sparkContext.setLogLevel("WARN")

    # 4 particiones para que el trabajo se reparta entre los 2 ejecutores; cache() lo deja en memoria.
    pedidos = spark.read.csv(entrada, header=True, schema=ESQUEMA).repartition(4).cache()
    filas = pedidos.count()

    completado = F.col("estado") == "completado"
    reporte = (
        pedidos.groupBy("categoria")
        .agg(
            F.count("*").alias("pedidos"),
            F.sum(F.when(completado, 1).otherwise(0)).alias("ventas"),
            F.coalesce(F.sum(F.when(completado, F.col("monto"))), F.lit(0).cast(DecimalType(22, 2))).alias("total_ventas"),
        )
        .orderBy("categoria")
    )
    print(f"=== Plan fisico ({filas} filas) ===")
    reporte.explain("formatted")
    print("=== Reporte ===")
    reporte.show(truncate=False)
    reporte.coalesce(1).write.mode("overwrite").option("header", True).csv(f"/datos/reportes/{nombre}")

    sc = spark.sparkContext._jsc.sc()
    ejecutores = sc.getExecutorMemoryStatus().size() - 1  # el mapa incluye al driver
    cache = [(r.name(), r.numCachedPartitions(), r.memSize()) for r in sc.getRDDStorageInfo()]
    print(f"Ejecutores: {ejecutores}")
    print(f"Cache (rdd, particiones en memoria, bytes): {cache}")
    print(f"Aplicacion: {guardar_evidencia(spark, nombre)}")

    if pausa:
        print(f"UI abierta en http://10.70.20.20:4040 por {pausa} s")
        time.sleep(pausa)
    spark.stop()


if __name__ == "__main__":
    main()
