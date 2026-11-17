import http.client
import http.server
import json
import tempfile
import threading
import unittest
from pathlib import Path

import proxy


class FakeOllama(http.server.BaseHTTPRequestHandler):
    """Refuses non-local Host headers like Ollama does, and echoes what it got."""
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def do_POST(self):
        body = self.rfile.read(int(self.headers.get("Content-Length") or 0))
        if not self.headers["Host"].startswith("127.0.0.1"):
            self.send_response(403)
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        reply = json.dumps({"host": self.headers["Host"], "body": body.decode(),
                            "token": self.headers.get("x-etch-token")}).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(reply)))
        self.end_headers()
        self.wfile.write(reply)


def serve(server):
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    return server


class ProxyTests(unittest.TestCase):
    def setUp(self):
        self.upstream = serve(http.server.ThreadingHTTPServer(("127.0.0.1", 0), FakeOllama))

    def tearDown(self):
        self.upstream.shutdown()
        self.upstream.server_close()

    def start_proxy(self, token):
        handler = proxy.make_handler("127.0.0.1", self.upstream.server_address[1], token, timeout=5)
        server = serve(http.server.ThreadingHTTPServer(("127.0.0.1", 0), handler))
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        return server.server_address[1]

    def post(self, port, headers):
        connection = http.client.HTTPConnection("127.0.0.1", port, timeout=5)
        connection.request("POST", "/api/chat", body=b'{"model":"m"}',
                           headers={"Host": "cadens-macbook-pro.tail104c7c.ts.net", **headers})
        response = connection.getresponse()
        return response.status, response.read()

    def test_tailnet_host_is_rewritten_and_body_passes_through(self):
        status, body = self.post(self.start_proxy(token="secret"), {"x-etch-token": "secret"})
        self.assertEqual(status, 200)
        echoed = json.loads(body)
        self.assertTrue(echoed["host"].startswith("127.0.0.1:"))
        self.assertEqual(echoed["body"], '{"model":"m"}')
        self.assertIsNone(echoed["token"], "the token stops at the proxy")

    def test_wrong_or_missing_token_is_refused(self):
        port = self.start_proxy(token="secret")
        self.assertEqual(self.post(port, {"x-etch-token": "nope"})[0], 403)
        self.assertEqual(self.post(port, {})[0], 403)

    def test_no_token_file_means_no_check(self):
        self.assertEqual(self.post(self.start_proxy(token=None), {})[0], 200)

    def test_down_upstream_is_a_502_not_a_hang(self):
        port = self.start_proxy(token=None)
        self.upstream.shutdown()
        self.upstream.server_close()
        self.assertEqual(self.post(port, {})[0], 502)

    def test_token_file(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "token"
            self.assertIsNone(proxy.read_token(path))
            path.write_text("abc\n")
            self.assertEqual(proxy.read_token(path), "abc")


if __name__ == "__main__":
    unittest.main()
