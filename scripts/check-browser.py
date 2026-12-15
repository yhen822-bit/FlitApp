#!/usr/bin/env python3
"""Verify the default browser's actual request using only a loopback listener."""
import http.server
import pathlib
import subprocess
import threading
import urllib.parse

term = urllib.parse.quote("中文 &/%", safe="")
expected = f"/check/{term}?q={term}&lang=en"
matched = threading.Event()


class Receiver(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        # Never retain request URLs, headers or browser metadata.
        return

    def do_GET(self):
        if self.path != expected:
            self.send_response(404)
            self.end_headers()
            return
        self.send_response(204)
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        matched.set()


if __name__ == "__main__":
    root = pathlib.Path(__file__).resolve().parents[1]
    executable = root / "build/Flit.app/Contents/MacOS/Flit"
    with http.server.ThreadingHTTPServer(("127.0.0.1", 0), Receiver) as server:
        if server.server_port < 49152:
            raise SystemExit("Expected a macOS ephemeral port")
        worker = threading.Thread(target=server.serve_forever, daemon=True)
        worker.start()
        try:
            result = subprocess.run(
                [executable, "--smoke-test", "--check-browser", str(server.server_port)],
                cwd=root, text=True, stdout=subprocess.PIPE, timeout=20,
            )
            if result.returncode or "PASS: submitted browser quicklink" not in result.stdout:
                raise SystemExit("FAIL: quicklink submission")
            if not matched.wait(15):
                raise SystemExit("FAIL: expected encoded browser request not received")
            print("PASS: default browser requested the exact encoded path and query")
        finally:
            server.shutdown()
            worker.join()
