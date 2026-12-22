"""Serves the test tones on this Mac, typed as YouTube types its segments."""
import functools, http.server, os

class H(http.server.SimpleHTTPRequestHandler):
    def guess_type(self, path):
        return "application/vnd.apple.mpegurl" if path.endswith("m3u8") else "application/octet-stream"

http.server.ThreadingHTTPServer(("127.0.0.1", 8765), functools.partial(H, directory=os.path.join(os.path.dirname(__file__), "fixtures"))).serve_forever()
