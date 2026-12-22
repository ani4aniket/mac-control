"""
The optional way in without Tailscale: https on the home network, with a certificate this Mac makes itself. Off by default.

Anyone on the same Wi-Fi can reach the sign-in page while it is on, so it is a separate door with its own rules:
- it opens only on the network where it was switched on (it knows the router), and only to devices of that same network;
- encryption happens here, in one loop that no slow or silent visitor can hold up, and at most a few connections each;
- what comes through is marked, so app.py can be stricter with it (see lan_visitor there).
"""
import asyncio
import hashlib
import ipaddress
import os
import re
import resource
import socket
import ssl
import subprocess
import tempfile
import threading
import time

EACH, ALL = 30, 120  # connections at once: from one device, and together


def _run(*cmd):
    try:
        return subprocess.run(cmd, capture_output=True, text=True, errors="replace", timeout=5).stdout
    except (OSError, subprocess.TimeoutExpired):
        return ""


def networks(text=None):
    """[(address of this Mac, its network)] for Wi-Fi and cable, without VPNs."""
    found, name = [], ""
    for line in (_run("/sbin/ifconfig") if text is None else text).splitlines():
        if line[:1].strip():
            name = line.partition(":")[0]
        m = re.match(r"\s+inet (\S+) netmask 0x([0-9a-f]{8})", line)
        if m and re.fullmatch(r"en\d+", name):
            net = ipaddress.ip_network("{}/{}".format(m.group(1), bin(int(m.group(2), 16)).count("1")), strict=False)
            if net.is_private and not net.is_link_local:
                found.append((m.group(1), net))
    return found


def _scutil(command):
    try:
        return subprocess.run(["/usr/sbin/scutil"], input=command + "\nquit\n", capture_output=True, text=True, errors="replace", timeout=5).stdout
    except (OSError, subprocess.TimeoutExpired):
        return ""


def routers():
    """The hardware addresses of the routers in use. They tell one network from another, without asking for the location.

    From macOS's own network records: `arp` shows nothing to a background service without the Local Network permission."""
    found = set()
    for key in re.findall(r"= (State:/Network/Service/\S+/IPv4)", _scutil("list State:/Network/Service/[^/]+/IPv4")):
        about = _scutil("show " + key)
        m = re.search(r"\bARPResolvedHardwareAddress : ((?:[0-9a-f]{1,2}:){5}[0-9a-f]{1,2})\s", about, re.I)
        if m and re.search(r"\bInterfaceName : en\d+\s", about):
            found.add(m.group(1).lower())
    return sorted(found)


def certificate(folder):
    """(certificate, key) files. Made once and kept, so a phone that accepted it isn't asked again."""
    cert, key = os.path.join(folder, "lan-cert.pem"), os.path.join(folder, "lan-key.pem")
    good = os.path.exists(key) and subprocess.run(["/usr/bin/openssl", "x509", "-in", cert, "-noout", "-checkend", "604800"], capture_output=True).returncode == 0
    if not good:
        names = ["DNS:" + n for n in [local_name()] if n] + ["IP:" + ip for ip, _ in networks()]
        with tempfile.TemporaryDirectory(dir=folder) as t:  # only this user can look in there
            conf = os.path.join(t, "c")
            with open(conf, "w") as f:
                f.write("[req]\ndistinguished_name=n\nx509_extensions=x\nprompt=no\n[n]\nCN=Mac Ctrl\n[x]\nbasicConstraints=critical,CA:false\n"
                        "keyUsage=critical,digitalSignature\nextendedKeyUsage=serverAuth\nsubjectAltName=" + ",".join(names) + "\n")
            subprocess.run(["/usr/bin/openssl", "ecparam", "-name", "prime256v1", "-genkey", "-noout", "-out", t + "/key"], check=True, capture_output=True)
            subprocess.run(["/usr/bin/openssl", "req", "-new", "-x509", "-sha256", "-days", "820", "-key", t + "/key", "-out", t + "/cert", "-config", conf], check=True, capture_output=True)
            os.chmod(t + "/key", 0o600)
            os.replace(t + "/key", key)
            os.replace(t + "/cert", cert)
    return cert, key


_name = [0, ""]


def local_name():
    """The Mac's name on the home network. It stays the same when the router gives the Mac another number."""
    if time.time() - _name[0] > 60:
        name = _run("/usr/sbin/scutil", "--get", "LocalHostName").strip()
        _name[:] = [time.time(), name + ".local" if name else ""]
    return _name[1]


def fingerprint(cert):
    with open(cert) as f:
        h = hashlib.sha256(ssl.PEM_cert_to_DER_cert(f.read())).hexdigest().upper()
    return " ".join(h[i:i + 4] for i in range(0, 64, 4))


class Door:
    """Takes https from the home network and passes it on, decrypted, to `inside`: a port that only this Mac can reach."""

    def __init__(self, port, folder):
        self.port, self.folder = port, folder
        self.inside = None       # set by app.py
        self.home = []           # the routers of the network where it was switched on
        self.problem = ""
        self.visitors = {}       # {port of the connection to `inside`: address of the visitor}
        self._count, self._loop, self._server, self._seen = {}, None, None, (0, [], [])
        self._lock, self._look = threading.Lock(), threading.Lock()

    @property
    def is_open(self):
        return self._server is not None

    def where(self):
        """(is this the home network, [(address, network)]), looked up at most every 5 seconds."""
        with self._look:
            at, here, nets = self._seen
            if time.time() - at > 5:
                here, nets = routers(), networks()
                self._seen = (time.time(), here, nets)
        return bool(set(here) & set(self.home)), nets

    def forget(self):
        self._seen = (0, [], [])

    def welcome(self, ip):
        home, nets = self.where()
        try:
            return home and any(ipaddress.ip_address(ip) in net for _, net in nets)
        except ValueError:
            return False

    def open(self):
        with self._lock:
            if self._server:
                return
            self.problem = ""
            try:
                cert, key = certificate(self.folder)
                ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
                ctx.minimum_version = ssl.TLSVersion.TLSv1_2
                ctx.load_cert_chain(cert, key)
                more = resource.getrlimit(resource.RLIMIT_NOFILE)[1]  # each visitor needs three, and services start with 256 in all
                resource.setrlimit(resource.RLIMIT_NOFILE, (2048 if more == resource.RLIM_INFINITY else min(2048, more), more))
                if not self._loop:
                    self._loop = asyncio.new_event_loop()
                    threading.Thread(target=self._loop.run_forever, daemon=True).start()
                s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
                try:
                    s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
                    s.bind(("0.0.0.0", self.port))
                    s.listen(64)
                    s.setblocking(False)
                except OSError:
                    s.close()
                    raise
                self._server = s
                asyncio.run_coroutine_threadsafe(self._answer(s, ctx), self._loop)
            except (OSError, ssl.SSLError, subprocess.SubprocessError) as e:
                self.problem = "Another program uses port {}.".format(self.port) if getattr(e, "errno", 0) == 48 else "It couldn't start ({}).".format(type(e).__name__)

    def close(self):
        with self._lock:
            server, self._server = self._server, None
            if server:
                async def stop():
                    tasks = [t for t in asyncio.all_tasks() if t is not asyncio.current_task()]
                    for t in tasks:
                        t.cancel()  # those connected now are cut off too
                    await asyncio.gather(*tasks, return_exceptions=True)
                    server.close()
                asyncio.run_coroutine_threadsafe(stop(), self._loop).result(5)

    async def _answer(self, server, ctx):
        loop = asyncio.get_running_loop()
        while True:
            try:
                sock, (ip, _) = await loop.sock_accept(server)
            except OSError:
                await asyncio.sleep(0.2)
                continue
            if self._count.get(ip, 0) >= EACH or sum(self._count.values()) >= ALL:
                sock.close()
                continue
            self._count[ip] = self._count.get(ip, 0) + 1
            loop.create_task(self._visit(sock, ip, ctx))

    async def _visit(self, sock, ip, ctx):
        loop = asyncio.get_running_loop()
        inner, writer, port = None, None, None
        try:
            if not await loop.run_in_executor(None, self.welcome, ip):
                return
            reader = asyncio.StreamReader(limit=65536, loop=loop)
            protocol = asyncio.StreamReaderProtocol(reader, loop=loop)
            transport, _ = await loop.connect_accepted_socket(lambda: protocol, sock, ssl=ctx, ssl_handshake_timeout=8)
            writer = asyncio.StreamWriter(transport, protocol, reader, loop)
            first = await asyncio.wait_for(reader.read(65536), 15)
            if not first:
                return
            back, inner = await asyncio.open_connection("127.0.0.1", self.inside, limit=65536)
            port = inner.get_extra_info("sockname")[1]
            self.visitors[port] = ip
            inner.write(first)

            async def pass_on(a, b):
                while True:
                    data = await asyncio.wait_for(a.read(65536), 300)
                    if not data:
                        return
                    b.write(data)
                    await b.drain()
            tasks = [asyncio.ensure_future(pass_on(reader, inner)), asyncio.ensure_future(pass_on(back, writer))]
            try:
                await asyncio.wait(tasks, return_when=asyncio.FIRST_COMPLETED)
            finally:
                for t in tasks:
                    t.cancel()
                await asyncio.gather(*tasks, return_exceptions=True)
        except (OSError, asyncio.TimeoutError, ssl.SSLError):
            pass
        finally:
            for w in (inner, writer):
                if w:
                    w.close()
            if not writer:
                sock.close()
            self.visitors.pop(port, None)
            self._count[ip] -= 1
            if self._count[ip] <= 0:
                self._count.pop(ip, None)
