"""Testa o repasse sem Bluetooth: um socketpair faz o papel do celular."""

import contextlib
import io
import socket
import threading
import unittest

from bluetooth_bridge import bridge


class BridgeTest(unittest.TestCase):
    def test_repassa_dados_status_e_fim(self):
        server = socket.create_server(("127.0.0.1", 0))
        port = server.getsockname()[1]
        received = []

        def fake_emulator():
            conn, _ = server.accept()
            first = conn.recv(2)
            received.append(first)
            conn.sendall(b"\x12")  # Resposta ao DLE EOT.
            while data := conn.recv(4096):
                received.append(data)
            conn.close()

        threading.Thread(target=fake_emulator, daemon=True).start()
        phone, bt = socket.socketpair()
        # O BlueZ entrega a conexão em modo não bloqueante.
        bt.setblocking(False)
        log = io.StringIO()

        def run():
            with contextlib.redirect_stdout(log):
                bridge(bt, "127.0.0.1", port, "teste")

        worker = threading.Thread(target=run)
        worker.start()

        phone.sendall(b"\x10\x04")
        self.assertEqual(phone.recv(1), b"\x12")
        phone.sendall(b"COMANDA\n")
        phone.shutdown(socket.SHUT_WR)
        # O fim chega ao emulador e a ponte encerra as duas pontas.
        self.assertEqual(phone.recv(1), b"")
        worker.join(timeout=5)
        self.assertFalse(worker.is_alive())
        self.assertEqual(b"".join(received), b"\x10\x04COMANDA\n")
        self.assertIn("10 bytes recebidos do celular, 1 bytes de resposta",
                      log.getvalue())
        server.close()

    def test_emulador_fora_do_ar_fecha_a_conexao(self):
        free = socket.create_server(("127.0.0.1", 0))
        port = free.getsockname()[1]
        free.close()
        phone, bt = socket.socketpair()
        bridge(bt, "127.0.0.1", port, "teste")
        self.assertEqual(phone.recv(1), b"")


if __name__ == "__main__":
    unittest.main()
