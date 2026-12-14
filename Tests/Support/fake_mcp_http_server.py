#!/usr/bin/env python3
"""Minimální testovací vzdálený MCP server (Streamable HTTP).

Běží na náhodném portu, číslo portu zapíše do souboru zadaného jako argv[1].
Odpovědi míchá podle specifikace tak, aby klient musel zvládnout JSON i SSE
odpověď a hlavičku Mcp-Session-Id z initialize požadavku.
"""
import sys
import json
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

TOKEN = "Bearer test-token"
SESSION = "test-session-1"


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *args):  # ticho místo stderr hlášek
        pass

    def _send(self, code, body=b"", content_type="application/json", extra=None):
        self.send_response(code)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        for key, value in (extra or {}).items():
            self.send_header(key, value)
        self.end_headers()
        if body:
            self.wfile.write(body)

    def _json(self, code, obj, extra=None):
        self._send(code, json.dumps(obj).encode(), extra=extra)

    def do_DELETE(self):
        self._send(200)

    def do_GET(self):
        self._send(405)

    def do_POST(self):
        if self.headers.get("Authorization") != TOKEN:
            self._json(401, {"error": "unauthorized"})
            return
        length = int(self.headers.get("Content-Length") or 0)
        try:
            req = json.loads(self.rfile.read(length) or b"{}")
        except Exception:
            self._json(400, {"error": "bad json"})
            return
        method = req.get("method", "")
        req_id = req.get("id")
        if method == "initialize":
            self._json(200, {
                "jsonrpc": "2.0",
                "id": req_id,
                "result": {
                    "protocolVersion": "2025-03-26",
                    "capabilities": {"tools": {}},
                    "serverInfo": {"name": "fake-remote", "version": "1.0.0"},
                },
            }, extra={"Mcp-Session-Id": SESSION})
        elif method == "notifications/initialized":
            self._send(202)
        elif self.headers.get("Mcp-Session-Id") != SESSION:
            self._json(400, {"error": "missing session"})
        elif method == "tools/list":
            payload = {
                "jsonrpc": "2.0",
                "id": req_id,
                "result": {"tools": [{
                    "name": "echo",
                    "description": "Vrátí zpět text",
                    "inputSchema": {
                        "type": "object",
                        "properties": {"text": {"type": "string"}},
                        "required": ["text"],
                    },
                }]},
            }
            body = ("event: message\ndata: " + json.dumps(payload) + "\n\n").encode()
            self._send(200, body, content_type="text/event-stream")
        elif method == "tools/call":
            params = req.get("params", {})
            text = (params.get("arguments") or {}).get("text", "")
            self._json(200, {
                "jsonrpc": "2.0",
                "id": req_id,
                "result": {
                    "content": [{"type": "text", "text": f"echo:{text}"}],
                    "isError": False,
                },
            })
        else:
            self._json(200, {
                "jsonrpc": "2.0",
                "id": req_id,
                "error": {"code": -32601, "message": f"Neznámá metoda {method}"},
            })


def main():
    server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    with open(sys.argv[1], "w") as f:
        f.write(str(server.server_address[1]))
    server.serve_forever()


if __name__ == "__main__":
    main()
