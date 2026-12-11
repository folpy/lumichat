#!/usr/bin/env python3
"""Minimální testovací MCP server (stdio, NDJSON JSON-RPC 2.0)."""
import sys
import json


def send(obj):
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()


def main():
    for line in sys.stdin:
        line = line.strip()
        if not line:
            continue
        try:
            req = json.loads(line)
        except Exception:
            continue
        method = req.get("method", "")
        req_id = req.get("id")
        if method == "initialize":
            send({
                "jsonrpc": "2.0",
                "id": req_id,
                "result": {
                    "protocolVersion": "2025-03-26",
                    "capabilities": {"tools": {}},
                    "serverInfo": {"name": "fake-echo", "version": "1.0.0"},
                },
            })
        elif method == "notifications/initialized":
            continue
        elif method == "tools/list":
            send({
                "jsonrpc": "2.0",
                "id": req_id,
                "result": {
                    "tools": [{
                        "name": "echo",
                        "description": "Vrátí zpět text",
                        "inputSchema": {
                            "type": "object",
                            "properties": {"text": {"type": "string"}},
                            "required": ["text"],
                        },
                    }, {
                        "name": "echo_image",
                        "description": "Vrátí text a malý PNG obrázek (jako screenshot z Chrome MCP)",
                        "inputSchema": {
                            "type": "object",
                            "properties": {},
                        },
                    }]
                },
            })
        elif method == "tools/call":
            params = req.get("params", {})
            args = params.get("arguments", {})
            text = args.get("text", "")
            if params.get("name") == "echo_image":
                # 1x1 průhledné PNG – stejný tvar odpovědi jako screenshot z Chrome MCP.
                send({
                    "jsonrpc": "2.0",
                    "id": req_id,
                    "result": {
                        "content": [
                            {"type": "text", "text": "tady je obrázek"},
                            {"type": "image", "mimeType": "image/png",
                             "data": "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8Xw8AAwMCAO+ip1sAAAAASUVORK5CYII="},
                        ],
                        "isError": False,
                    },
                })
            else:
                send({
                    "jsonrpc": "2.0",
                    "id": req_id,
                    "result": {
                        "content": [{"type": "text", "text": f"echo:{text}"}],
                        "isError": False,
                    },
                })
        elif req_id is not None:
            send({
                "jsonrpc": "2.0",
                "id": req_id,
                "error": {"code": -32601, "message": f"Neznámá metoda {method}"},
            })


if __name__ == "__main__":
    main()
