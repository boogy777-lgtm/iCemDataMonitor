"""Independent real Mosquitto interoperability gate; no Python MQTT dependency.

Use external mosquitto and mosquitto_sub executables. Isolated temporary config,
loopback ephemeral port, nonpersistent broker; never uses a user's broker.
"""
import argparse
import json
import os
import platform
import shutil
from pathlib import Path
import select
import socket
import ssl
import struct
import subprocess
import tempfile
import time


def stop(process):
    if process is not None and process.poll() is None:
        process.terminate()
        try:
            process.wait(timeout=3)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait(timeout=3)


def issue_test_identities(folder):
    """Ephemeral CA and leaves for this probe only. No PEM goes to evidence."""
    from datetime import datetime, timedelta, timezone
    import ipaddress
    from cryptography import x509
    from cryptography.hazmat.primitives import hashes, serialization
    from cryptography.hazmat.primitives.asymmetric import ec
    from cryptography.x509.oid import ExtendedKeyUsageOID, NameOID

    now = datetime.now(timezone.utc)
    pem = serialization.Encoding.PEM

    def issue(name, issuer=None, purpose=None):
        key = ec.generate_private_key(ec.SECP256R1())
        subject = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, name)])
        signing_key, authority = (key, subject) if issuer is None else issuer
        cert = (x509.CertificateBuilder().subject_name(subject).issuer_name(authority)
                .public_key(key.public_key()).serial_number(x509.random_serial_number())
                .not_valid_before(now - timedelta(minutes=5))
                .not_valid_after(now + timedelta(hours=2))
                .add_extension(x509.BasicConstraints(ca=issuer is None, path_length=None), True)
                .add_extension(x509.SubjectKeyIdentifier.from_public_key(key.public_key()), False)
                .add_extension(x509.AuthorityKeyIdentifier.from_issuer_public_key(signing_key.public_key()), False))
        if purpose:
            cert = cert.add_extension(x509.ExtendedKeyUsage([purpose]), False)
            if purpose == ExtendedKeyUsageOID.SERVER_AUTH:
                ip = x509.IPAddress(ipaddress.ip_address("127.0.0.1"))
                cert = cert.add_extension(x509.SubjectAlternativeName([ip]), False)
            (folder / (name + ".key")).write_bytes(key.private_bytes(
                pem, serialization.PrivateFormat.PKCS8, serialization.NoEncryption()))
        cert = cert.sign(signing_key, hashes.SHA256())
        (folder / (name + ".pem")).write_bytes(cert.public_bytes(pem))
        return key, subject

    ca = issue("ca")
    issue("other-ca")
    issue("broker", ca, ExtendedKeyUsageOID.SERVER_AUTH)
    issue("publisher", ca, ExtendedKeyUsageOID.CLIENT_AUTH)


def forward_tls(tls, broker_port, deadline):
    """Forward opaque bytes on loopback. Only Mosquitto and the Rust SDK speak MQTT."""
    with socket.create_connection(("127.0.0.1", broker_port), timeout=2) as upstream:
        while time.monotonic() < deadline:
            sockets = [tls] if tls.pending() else select.select([tls, upstream], [], [], .25)[0]
            for source in sockets:
                try:
                    chunk = source.recv(65536)
                    if not chunk:
                        return
                    (upstream if source is tls else tls).sendall(chunk)
                except (ConnectionResetError, ConnectionAbortedError, BrokenPipeError, ssl.SSLEOFError):
                    # A clean Host exit and an independently retained payload are
                    # both still mandatory after the publisher closes its stream.
                    return
        raise TimeoutError("TLS forwarding deadline")


def tls_matrix(args, folder, broker_port, receive, verify_source):
    # The pinned Mosquitto build explicitly excludes TLS. Terminate TLS in
    # Python's SSL library and use a unique retained topic per actual broker test.
    issue_test_identities(folder)
    cases = {}
    for name, mutual, offer_client, expected_alerts in [
        ("tls", False, False, ()),
        ("mtls", True, True, ()),
        ("untrusted", False, False, ("TLSV1_ALERT_UNKNOWN_CA", "SSLV3_ALERT_BAD_CERTIFICATE",
                                     "SSLV3_ALERT_CERTIFICATE_UNKNOWN")),
        ("missing_client", True, False, ("PEER_DID_NOT_RETURN_A_CERTIFICATE",)),
    ]:
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.minimum_version = ssl.TLSVersion.TLSv1_2
        context.load_cert_chain(folder / "broker.pem", folder / "broker.key")
        if mutual:
            context.load_verify_locations(cafile=folder / "ca.pem")
            context.verify_mode = ssl.CERT_REQUIRED
        trust = folder / ("other-ca.pem" if name == "untrusted" else "ca.pem")
        transport = dict(mode="tls", ca_file=str(trust))
        if offer_client:
            transport.update(client_cert=str(folder / "publisher.pem"),
                             client_key=str(folder / "publisher.key"))
        topic = "icem/acceptance/" + name
        config = folder / "mqtt.json"
        checks = {}
        with socket.socket() as listener:
            listener.bind(("127.0.0.1", 0))
            listener.listen(4)
            listener.settimeout(.25)
            config.write_text(json.dumps(dict(broker=f"127.0.0.1:{listener.getsockname()[1]}",
                client_id="icem-" + name, topic=topic, qos=2, retain=True,
                publish_interval_ms=100, reconnect_delay_ms=300, transport=transport)), encoding="utf-8")
            host = subprocess.Popen([str(args.host), "--modbus-fixture", str(args.fixture),
                "--bind", "127.0.0.1:0", "--duration-ms", "4000", "--mqtt-config", str(config)],
                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            try:
                deadline = time.monotonic() + 15
                while host.poll() is None and time.monotonic() < deadline:
                    try:
                        sock, _ = listener.accept()
                    except socket.timeout:
                        continue
                    with sock:
                        sock.settimeout(3)
                        try:
                            peer = context.wrap_socket(sock, server_side=True)
                        except ssl.SSLError as error:
                            if error.reason not in expected_alerts:
                                raise
                            checks["rejected"] = error.reason
                            continue
                        with peer:
                            if expected_alerts:
                                raise RuntimeError(f"{name}: unexpected TLS acceptance")
                            if mutual:
                                expected = ssl.PEM_cert_to_DER_cert((folder / "publisher.pem").read_text())
                                if peer.getpeercert(binary_form=True) != expected:
                                    raise RuntimeError("Incorrect mTLS publisher identity")
                            checks.update(version=peer.version(), client_authenticated=mutual)
                            forward_tls(peer, broker_port, deadline)
                if host.wait(timeout=3) != 0 or not checks:
                    raise RuntimeError(f"{name}: no confirmed TLS outcome or Host failed")
            finally:
                stop(host)
        if not expected_alerts:
            retained, document = receive(topic)
            if retained != 1:
                raise RuntimeError(f"{name}: no retained publication")
            verify_source(document)
            checks["retained_source_verified"] = True
        cases[name] = checks
    return dict(result="PASS", host_exit=0, checks=cases, openssl=ssl.OPENSSL_VERSION,
                scope="Rust publisher -> Python SSL TLS/mTLS terminator -> plain loopback Mosquitto -> mosquitto_sub")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--host", type=Path, required=True)
    parser.add_argument("--mosquitto", type=Path, required=True)
    parser.add_argument("--subscriber", type=Path, required=True)
    parser.add_argument("--fixture", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--tls-only", action="store_true", help="Run TLS/mTLS cases with the pinned cryptography wheel")
    args = parser.parse_args()
    for name in ["host", "mosquitto", "subscriber", "fixture"]:
        setattr(args, name, getattr(args, name).resolve())
    args.output.parent.mkdir(parents=True, exist_ok=True)
    startup_seconds, test_seconds = 15, 15
    host_duration_ms = (2 * startup_seconds + test_seconds + 5) * 1000
    fixture = args.fixture.read_bytes()
    count = struct.unpack_from('<H', fixture, 8)[0]

    def verify_source(document):
        assert document['schema'] == 'icem.mqtt.state.v1'
        assert document['com_source_time']['unix_seconds'] == 1700000000
        addresses = [*range(4), *range(4, 600, 2), *range(600, count)]
        variables = document['variables']
        assert [value['id'] for value in variables] == [f'var{address}' for address in addresses]
        for address, value in zip(addresses, variables):
            word = struct.unpack_from('>H', fixture, 64 + address * 2)[0]
            bits = word
            if 4 <= address < 600:
                bits |= struct.unpack_from('>H', fixture, 66 + address * 2)[0] << 16
            assert value['register_address'] == address
            assert value['raw_bits'] == bits
            assert value['type'] == ('i32_com_unix_seconds' if address == 4 else 'ieee754_binary32' if 4 < address < 600 else 'u16')
        for zone, offset in zip(document['zones'], [10, 19, 28]):
            assert zone['last_write_utc_ticks'] == struct.unpack_from('<q', fixture, offset)[0]
            assert zone['upstream_measurement_time'] is None

    broker = host = None
    with tempfile.TemporaryDirectory(prefix="icem-mqtt-") as folder:
        folder = Path(folder).resolve()
        with socket.socket() as reservation:
            reservation.bind(("127.0.0.1", 0))
            port = reservation.getsockname()[1]
        broker_config = folder / "mosquitto.conf"
        broker_config.write_text(f"listener {port} 127.0.0.1\nallow_anonymous true\npersistence false\n" + ("user root\n" if hasattr(os, "geteuid") and os.geteuid() == 0 else ""))
        config = folder / "mqtt.json"
        config.write_text(json.dumps(dict(broker=f"127.0.0.1:{port}", client_id="icem-p6-interop", topic="icem/acceptance/state", qos=2, retain=True, publish_interval_ms=50, reconnect_delay_ms=50)))
        broker_log = open(folder / "broker.log", "wb")
        host_log = open(folder / "host.log", "wb")

        def boot():
            process = subprocess.Popen([str(args.mosquitto), "-c", str(broker_config)], stdout=broker_log, stderr=subprocess.STDOUT)
            deadline = time.monotonic() + startup_seconds
            while True:
                try:
                    with socket.create_connection(("127.0.0.1", port), timeout=.2):
                        return process
                except OSError:
                    if process.poll() is not None or time.monotonic() >= deadline:
                        if process.poll() is None:
                            stop(process)
                        raise RuntimeError("Mosquitto failed to listen")
                    time.sleep(.02)

        def receive(topic="icem/acceptance/state"):
            result = subprocess.run([str(args.subscriber), "-h", "127.0.0.1", "-p", str(port), "-t", topic, "-q", "2", "-C", "1", "-W", str(test_seconds), "-F", "%r|%p"], capture_output=True, text=True, timeout=test_seconds + 2, check=True)
            retain, payload = result.stdout.strip().split("|", 1)
            return int(retain), json.loads(payload)

        try:
            broker = boot()
            if args.tls_only:
                result = tls_matrix(args, folder, port, receive, verify_source)
                args.output.write_text(json.dumps(result, indent=2) + "\n", encoding="utf-8")
                print(json.dumps(result))
                return
            host = subprocess.Popen([str(args.host), "--modbus-fixture", str(args.fixture), "--bind", "127.0.0.1:0", "--duration-ms", str(host_duration_ms), "--mqtt-config", str(config)], stdout=host_log, stderr=subprocess.STDOUT)
            _, first = receive()
            verify_source(first)
            broker.terminate(); broker.wait(timeout=3); broker = None
            time.sleep(.45)
            broker = boot()
            _, reconnected = receive()
            verify_source(reconnected)
            assert reconnected["capture"]["generation"] > first["capture"]["generation"]
            assert reconnected["com_source_time"] == first["com_source_time"]
            assert reconnected["zones"] == first["zones"]
            assert reconnected["variables"] == first["variables"]
            assert host.wait(timeout=host_duration_ms / 1000 + 5) == 0
            retained_flag, retained = receive()
            verify_source(retained)
            assert retained_flag == 1
            assert retained["capture"]["generation"] >= reconnected["capture"]["generation"]
            assert retained["com_source_time"] == first["com_source_time"]
            result = dict(result="PASS", broker_version=subprocess.run([str(args.mosquitto), "-h"], capture_output=True, text=True).stdout.splitlines()[0], qos=2, retain_flag_after_host_exit=retained_flag, first_generation=first["capture"]["generation"], reconnect_generation=reconnected["capture"]["generation"], retained_generation=retained["capture"]["generation"], source_clocks_and_bits_preserved=True, host_exit=0, platform=platform.platform(), python_version=platform.python_version(), scope=f"{platform.system()} loopback real Mosquitto; fixture source, no live MMF/hardware claim")
            args.output.write_text(json.dumps(result, indent=2) + "\n")
            print(json.dumps(result))
        except Exception as error:
            args.output.write_text(json.dumps(dict(result="FAIL", platform=platform.platform(), error=str(error), host_exit=host.poll() if host else None), indent=2) + "\n")
            host_log.flush(); broker_log.flush()
            print((folder / "host.log").read_text(errors="replace"))
            print((folder / "broker.log").read_text(errors="replace"))
            raise
        finally:
            for process in [host, broker]:
                stop(process)
            host_log.close(); broker_log.close()
            shutil.copyfile(folder / "host.log", args.output.with_suffix(".host.log"))
            shutil.copyfile(folder / "broker.log", args.output.with_suffix(".broker.log"))


if __name__ == "__main__":
    main()
