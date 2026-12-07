#!/usr/bin/env python3
"""Lets the iPad reach the Mac's Ollama over Tailscale from any network.

Ollama refuses requests whose Host isn't local (HTTP 403), and `tailscale serve` passes the tailnet name through, so
this proxy listens on 127.0.0.1, sets Host back to the local server, and forwards. When a token file exists, requests
must carry it in x-etch-token (the header the app already sends), so other tailnet devices can't use the model.
"""
import argparse
import hmac
import http.client
import http.server
import logging
import os
import sys
from pathlib import Path

logger = logging.getLogger("etch-ollama-proxy")

TOKEN_HEADER = "x-etch-token"
# Hop-by-hop headers belong to one connection, not the request.
HOP_HEADERS = {"connection", "keep-alive", "proxy-authenticate", "proxy-authorization", "te", "trailers",
               "transfer-encoding", "upgrade", "host"}


def read_token(path: Path) -> str | None:
    try:
        token = path.read_text().strip()
    except FileNotFoundError:
        return None
    except OSError as err:
        raise SystemExit(f"Couldn't read the token file {path}: {err}") from err
    return token or None


def make_handler(upstream_host: str, upstream_port: int, token: str | None, timeout: float):
    class Handler(http.server.BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def log_message(self, fmt, *args):
            logger.info("%s %s", self.address_string(), fmt % args)

        def _refuse(self, status: int, message: str):
            body = message.encode()
            self.send_response(status)
            self.send_header("Content-Type", "text/plain; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def _forward(self):
            if token is not None:
                sent = self.headers.get(TOKEN_HEADER, "")
                if not hmac.compare_digest(sent.encode(), token.encode()):
                    logger.warning("Refused %s %s from %s: missing or wrong %s", self.command, self.path,
                                   self.address_string(), TOKEN_HEADER)
                    self._refuse(403, "missing or wrong token\n")
                    return
            length = int(self.headers.get("Content-Length") or 0)
            body = self.rfile.read(length) if length else None
            headers = {k: v for k, v in self.headers.items() if k.lower() not in HOP_HEADERS and k.lower() != TOKEN_HEADER}
            headers["Host"] = f"{upstream_host}:{upstream_port}"
            logger.info("Forwarding %s %s (%d bytes) to %s:%d", self.command, self.path, length, upstream_host, upstream_port)
            connection = http.client.HTTPConnection(upstream_host, upstream_port, timeout=timeout)
            try:
                connection.request(self.command, self.path, body=body, headers=headers)
                response = connection.getresponse()
                payload = response.read()
            except OSError as err:
                logger.error("Ollama at %s:%d failed for %s %s: %r", upstream_host, upstream_port, self.command, self.path, err)
                self._refuse(502, f"Ollama isn't answering: {err}\n")
                return
            finally:
                connection.close()
            self.send_response(response.status, response.reason)
            for key, value in response.getheaders():
                if key.lower() not in HOP_HEADERS and key.lower() != "content-length":
                    self.send_header(key, value)
            self.send_header("Content-Length", str(len(payload)))
            self.end_headers()
            self.wfile.write(payload)
            logger.info("Answered %s %s with HTTP %d, %d bytes", self.command, self.path, response.status, len(payload))

        do_GET = do_POST = do_PUT = do_DELETE = do_HEAD = _forward

    return Handler


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--listen", default="127.0.0.1:11435", help="address:port to listen on (default 127.0.0.1:11435)")
    parser.add_argument("--upstream", default="127.0.0.1:11434", help="Ollama's address:port (default 127.0.0.1:11434)")
    parser.add_argument("--token-file", type=Path,
                        default=Path.home() / "Library/Application Support/Etch/ollama-token",
                        help="file holding the x-etch-token value; no file means no token check")
    parser.add_argument("--timeout", type=float, default=300, help="seconds to wait for Ollama (default 300)")
    args = parser.parse_args(argv)
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s", stream=sys.stderr)
    listen_host, listen_port = args.listen.rsplit(":", 1)
    upstream_host, upstream_port = args.upstream.rsplit(":", 1)
    token = read_token(args.token_file)
    logger.info("Listening on %s, forwarding to %s, token check %s", args.listen, args.upstream,
                "on" if token else f"off (no {args.token_file})")
    server = http.server.ThreadingHTTPServer((listen_host, int(listen_port)),
                                             make_handler(upstream_host, int(upstream_port), token, args.timeout))
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        logger.info("Stopped")


if __name__ == "__main__":
    main()
