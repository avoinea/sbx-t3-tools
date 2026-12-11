#!/usr/bin/env python3
"""Relay TCP 7844 through the sandbox HTTP proxy using CONNECT."""
import socket
import sys
import threading

PROXY = ("gateway.docker.internal", 3128)
UPSTREAMS = [("region1.v2.argotunnel.com", 7844), ("region2.v2.argotunnel.com", 7844)]
LISTEN = ("127.0.0.1", 3129)
TIMEOUT = 15


def read_headers(sock):
    data = b""
    while b"\r\n\r\n" not in data:
        chunk = sock.recv(4096)
        if not chunk:
            raise ConnectionError("proxy closed during CONNECT")
        data += chunk
    head, rest = data.split(b"\r\n\r\n", 1)
    return head, rest


def connect_upstream():
    last_error = None
    for host, port in UPSTREAMS:
        upstream = None
        try:
            upstream = socket.create_connection(PROXY, timeout=TIMEOUT)
            target = f"{host}:{port}"
            upstream.sendall(f"CONNECT {target} HTTP/1.1\r\nHost: {target}\r\n\r\n".encode())
            head, rest = read_headers(upstream)
            status = head.split(b"\r\n", 1)[0]
            if b" 200 " not in status:
                upstream.close()
                raise ConnectionError(f"proxy refused {target}: {status!r}")
            upstream.settimeout(None)
            return upstream, rest
        except OSError as exc:
            if upstream is not None:
                try:
                    upstream.close()
                except OSError:
                    pass
            last_error = exc
    raise last_error or ConnectionError("no upstream answered")


def pipe(src, dst):
    try:
        while True:
            data = src.recv(65536)
            if not data:
                break
            dst.sendall(data)
    except OSError:
        pass
    finally:
        try:
            dst.shutdown(socket.SHUT_WR)
        except OSError:
            pass


def handle(client):
    upstream = None
    try:
        upstream, rest = connect_upstream()
        if rest:
            client.sendall(rest)
        sender = threading.Thread(target=pipe, args=(client, upstream), daemon=True)
        sender.start()
        pipe(upstream, client)
        sender.join(timeout=5)
    except Exception as exc:
        print(f"relay error: {exc}", file=sys.stderr, flush=True)
    finally:
        for sock in (client, upstream):
            if sock is not None:
                try:
                    sock.close()
                except OSError:
                    pass


def main():
    server = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    server.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    server.bind(LISTEN)
    server.listen(128)
    print(f"relay listening on {LISTEN[0]}:{LISTEN[1]} upstreams={[u[0] for u in UPSTREAMS]}", flush=True)
    while True:
        client, _ = server.accept()
        threading.Thread(target=handle, args=(client,), daemon=True).start()


if __name__ == "__main__":
    main()
