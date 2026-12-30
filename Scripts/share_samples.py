"""Temporary read-only WebDAV/HTTP fixture for NovaPlayer's two bundled clips."""
import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from ipaddress import IPv4Address, IPv4Network
from pathlib import Path
import re
import socket

SAMPLES = Path(__file__).resolve().parents[1] / "Samples"
FILES = {"/demo/Pattern.mp4": "video/mp4", "/demo/Tracks.mkv": "video/x-matroska"}
PRIVATE = [IPv4Network(block) for block in ("10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16")]


def private(address):
    return any(IPv4Address(address) in network for network in PRIVATE)


class Samples(BaseHTTPRequestHandler):
    def do_PROPFIND(self):
        if self.path != "/demo/":
            return self.send_error(404)
        rows = "".join(
            f"<response><href>{name}</href><propstat><prop><resourcetype/></prop>"
            "<status>HTTP/1.1 200 OK</status></propstat></response>" for name in FILES
        )
        data = f'<multistatus xmlns="DAV:">{rows}</multistatus>'.encode()
        self.send_response(207)
        self.send_header("Content-Type", "application/xml; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_HEAD(self):
        self.send_clip(False)

    def do_GET(self):
        self.send_clip(True)

    def send_clip(self, include_body):
        if self.path not in FILES:
            return self.send_error(404)
        data = (SAMPLES / Path(self.path).name).read_bytes()
        length = len(data)
        start, end = 0, length - 1
        span = self.headers.get("Range")
        if span:
            match = re.fullmatch(r"bytes=(\d{1,16})-(\d{0,16})", span)
            if not match:
                return self.send_error(416)
            start = int(match[1])
            end = min(end, int(match[2] or end))
            if start > end:
                return self.send_error(416)
        self.send_response(206 if span else 200)
        if span:
            self.send_header("Content-Range", f"bytes {start}-{end}/{length}")
        self.send_header("Accept-Ranges", "bytes")
        self.send_header("Content-Type", FILES[self.path])
        self.send_header("Content-Length", str(end + 1 - start))
        self.end_headers()
        if include_body:
            self.wfile.write(data[start:end + 1])


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--host", default="127.0.0.1", help="Local private IPv4 address")
    parser.add_argument("--lan", action="store_true", help="Select a single available private IPv4 address")
    parser.add_argument("--port", type=int, default=8765)
    args = parser.parse_args()
    if args.lan:
        ips = sorted({info[4][0] for info in socket.getaddrinfo(socket.gethostname(), None, socket.AF_INET)
                      if private(info[4][0])})
        if len(ips) != 1:
            parser.error(f"Choose your Wi-Fi IPv4 with --host instead of --lan. Candidates: {ips}")
        args.host = ips[0]
    if args.host != "127.0.0.1" and not private(args.host):
        parser.error("Use localhost or a private IPv4 address")
    with ThreadingHTTPServer((args.host, args.port), Samples) as server:
        root = f"http://{args.host}:{server.server_port}"
        print(f"WebDAV: {root}/demo/\nVideo:  {root}/demo/Pattern.mp4\nCtrl+C to stop.", flush=True)
        try:
            server.serve_forever()
        except KeyboardInterrupt:
            pass
