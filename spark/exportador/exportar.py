"""Exporta la tabla pedidos (DynamoDB) a CSV, lo sube a CloudServer y lo recupera en /datos (parte 5).

Uso (en aliso-datos): docker compose -f infra/aliso-datos/compose.yaml run --rm exportador
"""
import csv
import io
import os

import boto3
from botocore.config import Config

CAMPOS = ["pedido_id", "fecha", "categoria", "monto", "estado"]
BUCKET = "aliso-reportes"
CLAVE = "pedidos/pedidos.csv"
DESTINO = "/datos/pedidos.csv"


def a_csv(items):
    """Filas del contrato ordenadas por fecha; monto siempre con 2 decimales."""
    salida = io.StringIO()
    w = csv.DictWriter(salida, fieldnames=CAMPOS, lineterminator="\n")
    w.writeheader()
    for it in sorted(items, key=lambda i: (i["fecha"], i["pedido_id"])):
        w.writerow({k: (f"{it[k]:.2f}" if k == "monto" else it[k]) for k in CAMPOS})
    return salida.getvalue().encode("utf-8")


def main():
    tabla = boto3.resource("dynamodb", endpoint_url=os.environ["DYNAMODB_URL"]).Table("pedidos")
    items, inicio = [], {}
    while True:
        pagina = tabla.scan(**inicio)
        items += pagina["Items"]
        if "LastEvaluatedKey" not in pagina:
            break
        inicio = {"ExclusiveStartKey": pagina["LastEvaluatedKey"]}
    datos = a_csv(items)
    print(f"DynamoDB: {len(items)} pedidos exportados a CSV ({len(datos)} bytes)")

    s3 = boto3.client(
        "s3",
        endpoint_url=os.environ["S3_URL"],
        aws_access_key_id=os.environ["S3_ACCESS_KEY"],
        aws_secret_access_key=os.environ["S3_SECRET_KEY"],
        config=Config(s3={"addressing_style": "path"}),
    )
    if BUCKET not in [b["Name"] for b in s3.list_buckets()["Buckets"]]:
        s3.create_bucket(Bucket=BUCKET)
    s3.put_object(Bucket=BUCKET, Key=CLAVE, Body=datos, ContentType="text/csv")
    print(f"CloudServer: subido s3://{BUCKET}/{CLAVE}")

    recuperado = s3.get_object(Bucket=BUCKET, Key=CLAVE)["Body"].read()
    if recuperado != datos:
        raise SystemExit("el objeto recuperado no coincide con el exportado")
    with open(DESTINO, "wb") as f:
        f.write(recuperado)
    print(f"CloudServer: recuperado en {DESTINO} (identico al exportado)")


if __name__ == "__main__":
    main()
