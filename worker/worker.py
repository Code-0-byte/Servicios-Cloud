"""Consumidor de la cola de pedidos (parte 3).

Lee mensajes de SQS, cobra con la pasarela simulada y guarda el estado final en DynamoDB.
Un mensaje solo se borra despues de guardar; si no se puede procesar, vuelve a la cola
y tras 5 recepciones SQS lo mueve a pedidos-dlq.
"""
import json
import logging
import os
import time
from decimal import Decimal, InvalidOperation

import boto3
import requests
from botocore.config import Config
from botocore.exceptions import BotoCoreError, ClientError

log = logging.getLogger("worker")


class CircuitBreaker:
    """Deja de llamar a la pasarela tras `umbral` fallos seguidos y la vuelve a probar a los `espera` s."""

    def __init__(self, umbral=2, espera=15.0, reloj=time.monotonic):
        self.umbral, self.espera, self.reloj = umbral, espera, reloj
        self.fallos = 0
        self.abierto_desde = None

    @property
    def estado(self):
        if self.abierto_desde is None:
            return "cerrado"
        return "semiabierto" if self.reloj() - self.abierto_desde >= self.espera else "abierto"

    def permite(self):
        return self.estado != "abierto"

    def exito(self):
        if self.abierto_desde is not None:
            log.warning("circuit breaker CERRADO: la pasarela respondio")
        self.fallos = 0
        self.abierto_desde = None

    def fallo(self):
        self.fallos += 1
        if self.estado == "semiabierto" or self.fallos >= self.umbral:
            self.abierto_desde = self.reloj()
            log.warning("circuit breaker ABIERTO tras %d fallos: se pausan los cobros %.0f s", self.fallos, self.espera)


def leer_mensaje(cuerpo):
    """Devuelve (pedido_id, monto) o lanza ValueError si el mensaje no cumple el contrato."""
    try:
        datos = json.loads(cuerpo)
        pedido_id, monto = str(datos["pedido_id"]), Decimal(str(datos["monto"]))
    except (ValueError, KeyError, TypeError, InvalidOperation) as e:
        raise ValueError(f"mensaje defectuoso: {e!r}") from None
    if not pedido_id or not monto.is_finite() or monto <= 0:
        raise ValueError("mensaje defectuoso: pedido_id vacio o monto invalido")
    return pedido_id, monto


class Worker:
    def __init__(self):
        endpoint = os.environ.get("AWS_ENDPOINT_URL", "http://10.70.20.20:4566")
        cfg = Config(connect_timeout=2, read_timeout=25, retries={"max_attempts": 2})
        self.sqs = boto3.client("sqs", endpoint_url=endpoint, config=cfg)
        self.tabla = boto3.resource("dynamodb", endpoint_url=endpoint, config=cfg).Table(os.environ.get("TABLA", "pedidos"))
        self.pasarela = os.environ.get("PASARELA_URL", "http://pasarela:5001")
        self.cb = CircuitBreaker(int(os.environ.get("CB_UMBRAL", "2")), float(os.environ.get("CB_ESPERA", "15")))
        self.cola = None

    def ejecutar(self):
        while self.cola is None:
            try:
                self.cola = self.sqs.get_queue_url(QueueName=os.environ.get("COLA", "pedidos"))["QueueUrl"]
            except (BotoCoreError, ClientError) as e:
                log.warning("cola no disponible todavia: %s", e)
                time.sleep(3)
        log.info("escuchando %s", self.cola)
        while True:
            if not self.cb.permite():
                time.sleep(1)
                continue
            # En semiabierto se prueba con un solo mensaje.
            n = 1 if self.cb.estado == "semiabierto" else 10
            try:
                resp = self.sqs.receive_message(QueueUrl=self.cola, MaxNumberOfMessages=n, WaitTimeSeconds=10,
                                                AttributeNames=["ApproximateReceiveCount"])
            except (BotoCoreError, ClientError) as e:
                log.error("no se pudo leer la cola: %s", e)
                time.sleep(3)
                continue
            for m in resp.get("Messages", []):
                if not self.cb.permite():
                    break  # Los mensajes no procesados vuelven a la cola al vencer su visibilidad.
                try:
                    self.procesar(m)
                except (BotoCoreError, ClientError) as e:
                    # DynamoDB o SQS fallaron: el mensaje no se borro y se reintentara.
                    log.error("error de AWS al procesar un mensaje: %s", e)

    def procesar(self, m):
        intento = m.get("Attributes", {}).get("ApproximateReceiveCount", "?")
        try:
            pedido_id, monto = leer_mensaje(m["Body"])
        except ValueError as e:
            log.error("%s (recepcion %s); no se borra, ira a pedidos-dlq", e, intento)
            return

        item = self.tabla.get_item(Key={"pedido_id": pedido_id}).get("Item")
        if item is None:
            log.error("pedido %s desconocido (recepcion %s); no se borra, ira a pedidos-dlq", pedido_id, intento)
            return
        if item["estado"] != "pendiente":
            # Mensaje repetido: el pedido ya tiene estado final y no se cobra de nuevo.
            log.info("pedido %s duplicado, ya estaba %s; se descarta el mensaje", pedido_id, item["estado"])
            self.borrar(m)
            return

        try:
            r = requests.post(f"{self.pasarela}/pagos", json={"pedido_id": pedido_id, "monto": str(monto)}, timeout=2)
            r.raise_for_status()
            aprobado = bool(r.json()["aprobado"])
        except (requests.RequestException, ValueError, KeyError) as e:
            self.cb.fallo()
            log.error("pasarela no disponible para %s (recepcion %s): %s", pedido_id, intento, e)
            return
        self.cb.exito()

        estado = "completado" if aprobado else "fallido"
        try:
            self.tabla.update_item(
                Key={"pedido_id": pedido_id},
                UpdateExpression="SET estado = :e",
                ConditionExpression="estado = :p",
                ExpressionAttributeValues={":e": estado, ":p": "pendiente"},
            )
        except ClientError as e:
            if e.response["Error"]["Code"] != "ConditionalCheckFailedException":
                raise
            log.info("pedido %s ya fue actualizado por otro mensaje", pedido_id)
        else:
            log.info("pedido %s %s (S/ %s)", pedido_id, estado, monto)
        self.borrar(m)

    def borrar(self, m):
        self.sqs.delete_message(QueueUrl=self.cola, ReceiptHandle=m["ReceiptHandle"])


if __name__ == "__main__":
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")
    logging.getLogger("botocore").setLevel(logging.WARNING)
    Worker().ejecutar()
