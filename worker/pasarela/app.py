"""Pasarela de pago simulada (parte 3). Rechaza los pagos menores a S/ 20.00 para que la prueba comun sea repetible."""
from decimal import Decimal, InvalidOperation

from flask import Flask, jsonify, request

MINIMO = Decimal("20.00")
app = Flask(__name__)


@app.post("/pagos")
def pagar():
    datos = request.get_json(silent=True) or {}
    try:
        monto = Decimal(str(datos["monto"]))
    except (KeyError, InvalidOperation):
        return jsonify(error="monto invalido"), 400
    aprobado = monto.is_finite() and monto >= MINIMO
    return jsonify(pedido_id=datos.get("pedido_id"), aprobado=aprobado)


@app.get("/salud")
def salud():
    return jsonify(ok=True)
