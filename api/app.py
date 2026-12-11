"""API de pedidos de Mercado Aliso (parte 2)."""
import json
import os
import uuid
from datetime import datetime, timezone
from decimal import Decimal, InvalidOperation

import boto3
import redis
from botocore.config import Config
from botocore.exceptions import BotoCoreError, ClientError
from flask import Flask, Response, jsonify, request

CATEGORIAS = {"hogar", "electronica", "ropa", "alimentos"}
FINALES = {"completado", "fallido"}
CACHE_TTL = 60

_endpoint = os.environ.get("AWS_ENDPOINT_URL", "http://10.70.20.20:4566")
_cfg = Config(connect_timeout=2, read_timeout=5, retries={"max_attempts": 2})
tabla = boto3.resource("dynamodb", endpoint_url=_endpoint, config=_cfg).Table(os.environ.get("TABLA", "pedidos"))
sqs = boto3.client("sqs", endpoint_url=_endpoint, config=_cfg)
cache = redis.Redis(
    host=os.environ.get("REDIS_HOST", "10.70.20.20"),
    port=int(os.environ.get("REDIS_PORT", "6379")),
    socket_timeout=0.5,
    socket_connect_timeout=0.5,
    decode_responses=True,
)
_cola_url = None

app = Flask(__name__)


def cola_url():
    global _cola_url
    if _cola_url is None:
        _cola_url = sqs.get_queue_url(QueueName=os.environ.get("COLA", "pedidos"))["QueueUrl"]
    return _cola_url


def validar(cuerpo):
    """Devuelve (categoria, monto) o lanza ValueError con el motivo."""
    if not isinstance(cuerpo, dict):
        raise ValueError("el cuerpo debe ser un objeto JSON")
    categoria = cuerpo.get("categoria")
    if categoria not in CATEGORIAS:
        raise ValueError(f"categoria debe ser una de: {', '.join(sorted(CATEGORIAS))}")
    monto = cuerpo.get("monto")
    if isinstance(monto, bool) or not isinstance(monto, (int, float, str)):
        raise ValueError("monto debe ser un numero")
    try:
        monto = Decimal(str(monto))
    except InvalidOperation:
        raise ValueError("monto debe ser un numero") from None
    if not monto.is_finite() or monto <= 0:
        raise ValueError("monto debe ser mayor que 0")
    if monto.as_tuple().exponent < -2:
        raise ValueError("monto admite como maximo 2 decimales")
    return categoria, monto.quantize(Decimal("0.01"))


def a_json(item):
    return {
        "pedido_id": item["pedido_id"],
        "fecha": item["fecha"],
        "categoria": item["categoria"],
        "monto": float(item["monto"]),
        "estado": item["estado"],
    }


@app.post("/pedidos")
def crear_pedido():
    try:
        categoria, monto = validar(request.get_json(silent=True))
    except ValueError as e:
        return jsonify(error=str(e)), 400

    pedido = {
        "pedido_id": str(uuid.uuid4()),
        "fecha": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "categoria": categoria,
        "monto": monto,
        "estado": "pendiente",
    }
    try:
        # Se guarda antes de encolar: asi GET encuentra el pedido aunque el worker no lo haya procesado.
        tabla.put_item(Item=pedido, ConditionExpression="attribute_not_exists(pedido_id)")
    except (BotoCoreError, ClientError) as e:
        app.logger.error("no se pudo guardar el pedido: %s", e)
        return jsonify(error="no se pudo registrar el pedido"), 503

    mensaje = {k: pedido[k] for k in ("pedido_id", "fecha", "categoria")} | {"monto": str(monto)}
    try:
        sqs.send_message(QueueUrl=cola_url(), MessageBody=json.dumps(mensaje))
    except (BotoCoreError, ClientError) as e:
        # Sin mensaje nadie procesaria el pedido: se borra para no dejarlo pendiente para siempre.
        app.logger.error("no se pudo encolar %s: %s", pedido["pedido_id"], e)
        tabla.delete_item(Key={"pedido_id": pedido["pedido_id"]})
        return jsonify(error="no se pudo registrar el pedido"), 503

    resp = jsonify(pedido_id=pedido["pedido_id"], estado="pendiente")
    resp.status_code = 202
    resp.headers["Location"] = f"/pedidos/{pedido['pedido_id']}"
    return resp


@app.get("/pedidos/<pedido_id>")
def consultar_pedido(pedido_id):
    clave = f"pedido:{pedido_id}"
    try:
        guardado = cache.get(clave)
    except redis.RedisError:
        guardado = None  # Redis caido: se sigue con DynamoDB.
    if guardado:
        return Response(guardado, mimetype="application/json", headers={"X-Cache": "HIT"})

    try:
        item = tabla.get_item(Key={"pedido_id": pedido_id}).get("Item")
    except (BotoCoreError, ClientError) as e:
        app.logger.error("no se pudo consultar %s: %s", pedido_id, e)
        return jsonify(error="no se pudo consultar el pedido"), 503
    if item is None:
        return jsonify(error="pedido no encontrado"), 404

    cuerpo = json.dumps(a_json(item))
    if item["estado"] in FINALES:
        try:
            cache.setex(clave, CACHE_TTL, cuerpo)
        except redis.RedisError:
            pass
    return Response(cuerpo, mimetype="application/json", headers={"X-Cache": "MISS"})


@app.get("/salud")
def salud():
    return jsonify(ok=True)
