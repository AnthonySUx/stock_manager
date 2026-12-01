"""Loopback smoke-test provider. GET /release lets the second idea through."""

import json
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from threading import Event

release = Event()


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path != "/release":
            self.send_error(404)
            return
        release.set()
        self.send_response(204)
        self.end_headers()

    def do_POST(self):
        self.rfile.read(int(self.headers["Content-Length"]))
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.end_headers()
        first = {"title": "Tomato soup", "matched_ingredients": []}
        second = {"title": "Carrot soup", "matched_ingredients": []}
        self.delta('{"ideas":[' + json.dumps(first) + ",")
        if release.wait(12):
            self.delta(json.dumps(second) + "]}")
            self.wfile.write(b"data: [DONE]\n\n")
            self.wfile.flush()

    def delta(self, content):
        event = {"choices": [{"delta": {"content": content}}]}
        self.wfile.write(f"data: {json.dumps(event)}\n\n".encode())
        self.wfile.flush()


if __name__ == "__main__":
    ThreadingHTTPServer(("0.0.0.0", 9000), Handler).serve_forever()
