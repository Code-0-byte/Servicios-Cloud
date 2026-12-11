"""Pruebas del circuit breaker y del lector de mensajes. Se ejecutan dentro de la imagen:
docker run --rm aliso/worker:0.1 python -m unittest -v
"""
import unittest
from decimal import Decimal

from worker import CircuitBreaker, leer_mensaje


class Reloj:
    def __init__(self):
        self.t = 0.0

    def __call__(self):
        return self.t


class CircuitBreakerTest(unittest.TestCase):
    def test_ciclo_completo(self):
        reloj = Reloj()
        cb = CircuitBreaker(umbral=2, espera=15, reloj=reloj)
        self.assertEqual(cb.estado, "cerrado")
        cb.fallo()
        self.assertTrue(cb.permite())
        cb.fallo()
        self.assertEqual(cb.estado, "abierto")
        self.assertFalse(cb.permite())
        reloj.t = 15
        self.assertEqual(cb.estado, "semiabierto")
        cb.fallo()  # falla la prueba: vuelve a abrirse
        self.assertEqual(cb.estado, "abierto")
        reloj.t = 30
        cb.exito()
        self.assertEqual(cb.estado, "cerrado")
        self.assertEqual(cb.fallos, 0)

    def test_exito_reinicia_fallos(self):
        cb = CircuitBreaker(umbral=2, reloj=Reloj())
        cb.fallo()
        cb.exito()
        cb.fallo()
        self.assertEqual(cb.estado, "cerrado")


class LeerMensajeTest(unittest.TestCase):
    def test_valido(self):
        self.assertEqual(leer_mensaje('{"pedido_id": "a1", "monto": "40.00"}'), ("a1", Decimal("40.00")))

    def test_defectuosos(self):
        for cuerpo in ["esto no es json", "[]", '{"monto": "1"}', '{"pedido_id": "a1"}',
                       '{"pedido_id": "a1", "monto": "x"}', '{"pedido_id": "", "monto": "1"}',
                       '{"pedido_id": "a1", "monto": "-3"}']:
            with self.subTest(cuerpo=cuerpo), self.assertRaises(ValueError):
                leer_mensaje(cuerpo)


if __name__ == "__main__":
    unittest.main()
