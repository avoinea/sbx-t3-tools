#!/usr/bin/env python3
"""Answer Cloudflare edge SRV lookups locally and forward every other DNS query."""
import concurrent.futures
import socket
import struct
import sys
import threading

LISTEN = ("127.0.0.1", 53)
SRV_NAME = "_v2-origintunneld._tcp.argotunnel.com"
EDGES = [("region1.v2.argotunnel.com", 7844), ("region2.v2.argotunnel.com", 7844)]
FALLBACK = [("127.0.0.11", 53, socket.AF_INET)]
TIMEOUT = 2.0
WORKERS = 16

_pool = concurrent.futures.ThreadPoolExecutor(max_workers=WORKERS)
_upstreams = []
_upstreams_lock = threading.Lock()


def read_upstreams():
    found = []
    try:
        with open("/etc/resolv.conf", encoding="utf-8") as handle:
            for line in handle:
                parts = line.split()
                if len(parts) >= 2 and parts[0] == "nameserver":
                    host = parts[1]
                    family = socket.AF_INET6 if ":" in host else socket.AF_INET
                    if host not in ("127.0.0.1", "::1"):
                        found.append((host, 53, family))
    except OSError:
        pass
    for entry in FALLBACK:
        if entry not in found:
            found.append(entry)
    return found or list(FALLBACK)


def upstreams(reload=False):
    global _upstreams
    with _upstreams_lock:
        if reload or not _upstreams:
            _upstreams = read_upstreams()
        return list(_upstreams)


def encode_name(name):
    out = b""
    for label in name.split("."):
        out += bytes([len(label)]) + label.encode()
    return out + b"\x00"


def parse_name(data, offset):
    labels = []
    while True:
        length = data[offset]
        if length == 0:
            offset += 1
            break
        if length & 0xC0 or offset + length > len(data):
            raise IndexError("bad label")
        offset += 1
        labels.append(data[offset : offset + length].decode(errors="replace"))
        offset += length
    return ".".join(labels).lower(), offset


def srv_response(query):
    qname, offset = parse_name(query, 12)
    qtype, qclass = struct.unpack("!HH", query[offset : offset + 4])
    question = query[12 : offset + 4]
    answers = b""
    for host, port in EDGES:
        rdata = struct.pack("!HHH", 0, 0, port) + encode_name(host)
        answers += b"\xc0\x0c" + struct.pack("!HHIH", 33, 1, 60, len(rdata)) + rdata
    header = query[:2] + struct.pack("!HHHHH", 0x8180, 1, len(EDGES), 0, 0)
    return header + question + answers


def recv_exact(sock, length):
    chunks = []
    remaining = length
    while remaining > 0:
        chunk = sock.recv(remaining)
        if not chunk:
            return None
        chunks.append(chunk)
        remaining -= len(chunk)
    return b"".join(chunks)


def forward_once(query, upstream, tcp):
    host, port, family = upstream
    if tcp:
        with socket.socket(family, socket.SOCK_STREAM) as sock:
            sock.settimeout(TIMEOUT)
            sock.connect((host, port))
            sock.sendall(struct.pack("!H", len(query)) + query)
            header = recv_exact(sock, 2)
            if header is None:
                raise OSError("short DNS/TCP response header")
            length = struct.unpack("!H", header)[0]
            response = recv_exact(sock, length)
            if response is None:
                raise OSError("short DNS/TCP response body")
            return response
    with socket.socket(family, socket.SOCK_DGRAM) as sock:
        sock.settimeout(TIMEOUT)
        sock.sendto(query, (host, port))
        return sock.recvfrom(65536)[0]


def forward(query, tcp=False):
    last_error = None
    for upstream in upstreams():
        try:
            return forward_once(query, upstream, tcp)
        except OSError as exc:
            last_error = exc
    for upstream in upstreams(reload=True):
        try:
            return forward_once(query, upstream, tcp)
        except OSError as exc:
            last_error = exc
    raise last_error or OSError("no DNS upstream answered")


def resolve(query, tcp=False):
    try:
        qname, offset = parse_name(query, 12)
        qtype = struct.unpack("!H", query[offset : offset + 2])[0]
        if qtype == 33 and qname == SRV_NAME:
            return srv_response(query)
    except (IndexError, struct.error):
        pass
    return forward(query, tcp)


def send_udp(sock, data, addr):
    try:
        sock.sendto(resolve(data), addr)
    except OSError as exc:
        print(f"udp error: {exc}", file=sys.stderr, flush=True)


def udp_server():
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    sock.bind(LISTEN)
    print(f"dns udp listening on {LISTEN[0]}:{LISTEN[1]} upstreams={[u[0] for u in upstreams()]}", flush=True)
    while True:
        data, addr = sock.recvfrom(65536)
        _pool.submit(send_udp, sock, data, addr)


def tcp_client(conn):
    try:
        conn.settimeout(TIMEOUT)
        header = recv_exact(conn, 2)
        if header is None:
            return
        length = struct.unpack("!H", header)[0]
        query = recv_exact(conn, length)
        if query is None:
            return
        response = resolve(query, tcp=True)
        conn.sendall(struct.pack("!H", len(response)) + response)
    except (OSError, struct.error) as exc:
        print(f"tcp error: {exc}", file=sys.stderr, flush=True)
    finally:
        conn.close()


def tcp_server():
    sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    sock.bind(LISTEN)
    sock.listen(32)
    print(f"dns tcp listening on {LISTEN[0]}:{LISTEN[1]}", flush=True)
    while True:
        conn, _ = sock.accept()
        threading.Thread(target=tcp_client, args=(conn,), daemon=True).start()


if __name__ == "__main__":
    threading.Thread(target=tcp_server, daemon=True).start()
    udp_server()
