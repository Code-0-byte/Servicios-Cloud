"""Pruebas de validacion de la API. Se ejecutan dentro de la imagen:
docker run --rm aliso/api:0.1 python -m unittest -v
"""
import os
import unittest
from decimal import Decimal

os.environ.setdefault("AWS_DEFAULT_REGION", "us-east-1")
from app import validar  # noqa: E402


class ValidarTest(unittest.TestCase):
    def test_pedido_valido(self):
        self.assertEqual(validar({"categoria": "hogar", "monto": 40}), ("hogar", Decimal("40.00")))
        self.assertEqual(validar({"categoria": "ropa", "monto": "15.5"}), ("ropa", Decimal("15.50")))
        self.assertEqual(validar({"categoria": "hogar", "monto": 60.0}), ("hogar", Decimal("60.00")))

    def test_rechazos(self):
        malos = [
            None,
            [],
            {"monto": 10},
            {"categoria": "juguetes", "monto": 10},
            {"categoria": "hogar"},
            {"categoria": "hogar", "monto": True},
            {"categoria": "hogar", "monto": "abc"},
            {"categoria": "hogar", "monto": 0},
            {"categoria": "hogar", "monto": -5},
            {"categoria": "hogar", "monto": "NaN"},
            {"categoria": "hogar", "monto": "Infinity"},
            {"categoria": "hogar", "monto": 10.001},
        ]
        for cuerpo in malos:
            with self.subTest(cuerpo=cuerpo), self.assertRaises(ValueError):
                validar(cuerpo)


if __name__ == "__main__":
    unittest.main()
