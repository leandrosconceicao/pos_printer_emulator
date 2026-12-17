#!/usr/bin/env python3
"""Recebe comandas por Bluetooth (porta serial, SPP) e repassa ao emulador.

Anuncia este computador como uma porta serial Bluetooth e encaminha cada
conexão para a porta TCP de uma impressora do emulador. As respostas de status
voltam pelo mesmo caminho. Não precisa de sudo.

Uso: python3 scripts/bluetooth_bridge.py [--porta 9100]
"""

import argparse
import signal
import socket
import sys
import threading
import time

SPP_UUID = "00001101-0000-1000-8000-00805f9b34fb"
PROFILE_PATH = "/emulador_pos/spp"


def log(message, file=None):
    print(time.strftime("%H:%M:%S"), message, file=file or sys.stdout,
          flush=True)


def pump(src, dst, counter=None):
    """Copia de src para dst até src fechar e avisa dst do fim.
    Soma em counter[0] os bytes copiados. Devolve o erro, se houver."""
    counter = counter if counter is not None else [0]
    try:
        while data := src.recv(4096):
            dst.sendall(data)
            counter[0] += len(data)
    except OSError as e:
        return e
    finally:
        try:
            dst.shutdown(socket.SHUT_WR)
        except OSError:
            pass


def bridge(bt, host, port, label):
    """Liga uma conexão Bluetooth à porta TCP do emulador."""
    # O BlueZ entrega a conexão em modo não bloqueante: sem isto a primeira
    # leitura falha na hora e a conexão é encerrada.
    bt.setblocking(True)
    try:
        tcp = socket.create_connection((host, port), timeout=3)
    except OSError as e:
        log(f"{label}: emulador fora do ar em {host}:{port} ({e})")
        bt.close()
        return
    tcp.settimeout(None)
    started = time.monotonic()
    log(f"{label}: conectado, repassando para {host}:{port}")
    sent, answered = [0], [0]
    replies = threading.Thread(target=pump, args=(tcp, bt, answered),
                               daemon=True)
    replies.start()
    error = pump(bt, tcp, sent)
    if error:
        log(f"{label}: erro na conexão Bluetooth: {error}")
    # O emulador fecha a conexão depois de receber o fim do trabalho.
    replies.join(timeout=5)
    tcp.close()
    bt.close()
    log(f"{label}: desconectado após {time.monotonic() - started:.0f} s, "
        f"{sent[0]} bytes recebidos do celular, "
        f"{answered[0]} bytes de resposta do emulador")


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--porta", type=int, default=9100,
                        help="porta TCP da impressora no emulador (9100)")
    parser.add_argument("--host", default="127.0.0.1",
                        help="computador do emulador (127.0.0.1)")
    parser.add_argument("--nome", default="Emulador POS",
                        help="nome do serviço anunciado")
    parser.add_argument("--canal", type=int,
                        help="canal RFCOMM; sem ele o BlueZ escolhe um livre")
    args = parser.parse_args()

    # Importados aqui para o teste do repasse rodar sem D-Bus.
    import dbus
    import dbus.service
    from dbus.mainloop.glib import DBusGMainLoop
    from gi.repository import GLib

    class Profile(dbus.service.Object):
        @dbus.service.method("org.bluez.Profile1", in_signature="",
                             out_signature="")
        def Release(self):
            loop.quit()

        @dbus.service.method("org.bluez.Profile1", in_signature="oha{sv}",
                             out_signature="")
        def NewConnection(self, device, fd, properties):
            bt = socket.socket(fileno=fd.take())
            label = "Celular " + device.rsplit("/dev_", 1)[-1].replace("_", ":")
            threading.Thread(target=bridge,
                             args=(bt, args.host, args.porta, label),
                             daemon=True).start()

        @dbus.service.method("org.bluez.Profile1", in_signature="o",
                             out_signature="")
        def RequestDisconnection(self, device):
            pass  # O socket fecha sozinho.

    DBusGMainLoop(set_as_default=True)
    bus = dbus.SystemBus()
    loop = GLib.MainLoop()
    Profile(bus, PROFILE_PATH)
    manager = dbus.Interface(bus.get_object("org.bluez", "/org/bluez"),
                             "org.bluez.ProfileManager1")
    options = {
        "Name": args.nome,
        "Role": "server",
        # O app conecta sem exigir criptografia, mas o pareamento continua
        # necessário para o PC aparecer na lista do app.
        "RequireAuthentication": False,
        "RequireAuthorization": False,
    }
    if args.canal is not None:
        options["Channel"] = dbus.UInt16(args.canal)
    try:
        manager.RegisterProfile(PROFILE_PATH, SPP_UUID, options)
    except dbus.exceptions.DBusException as e:
        hint = ("Outra cópia deste script já está rodando."
                if "already registered" in (e.get_dbus_message() or "")
                else "O Bluetooth está ligado?")
        sys.exit(f"Não foi possível anunciar a porta serial Bluetooth: "
                 f"{e.get_dbus_message()}\n{hint}")

    def stop():
        try:
            manager.UnregisterProfile(PROFILE_PATH)
        except dbus.exceptions.DBusException:
            pass
        loop.quit()
        return False

    try:
        from gi.repository import GLibUnix
        signal_add = GLibUnix.signal_add
    except ImportError:  # PyGObject antigo.
        signal_add = GLib.unix_signal_add
    for sig in (signal.SIGINT, signal.SIGTERM):
        signal_add(GLib.PRIORITY_DEFAULT, sig, stop)

    def announced():
        """O BlueZ aceita o registro mesmo se o canal estiver ocupado e só
        avisa no log dele, então confere se o serviço apareceu."""
        objects = dbus.Interface(bus.get_object("org.bluez", "/"),
                                 "org.freedesktop.DBus.ObjectManager")
        return any(
            SPP_UUID in [str(u).lower() for u in ifaces["org.bluez.Adapter1"]
                         .get("UUIDs", [])]
            for ifaces in objects.GetManagedObjects().values()
            if "org.bluez.Adapter1" in ifaces)

    def check():
        if announced():
            log(f'Porta serial Bluetooth "{args.nome}" anunciada, '
                f"repassando para {args.host}:{args.porta}. Ctrl+C encerra.")
        else:
            log("O Bluetooth não anunciou a porta serial. Veja o motivo em "
                "journalctl -u bluetooth -n 5"
                + (" ou tente outro --canal." if args.canal else "."),
                file=sys.stderr)
            failed.append(True)
            stop()
        return False

    failed = []
    GLib.timeout_add(1000, check)
    loop.run()
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
