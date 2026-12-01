#!/usr/bin/env python3
"""serve_web.py — tiny static dev server for the Flutter web build with
cross-origin isolation (docs/PERFORMANCE.md R6, docs/WEB.md "Wire v1").

    flutter build web --wasm            # -> app/build/web
    python3 tools/serve_web.py          # http://localhost:8080
    python3 tools/serve_web.py 9000 --dir app/build/web --host 0.0.0.0

Headers on every response:
    Cross-Origin-Opener-Policy: same-origin
    Cross-Origin-Embedder-Policy: require-corp
    Cross-Origin-Resource-Policy: same-origin
    Cache-Control: no-store            (dev: always fresh)
=> `crossOriginIsolated === true`: SharedArrayBuffer (pulsebox SAB rings) and
multi-threaded skwasm are available. Correct MIME types for .wasm/.mjs/.js.
"""
import argparse
import http.server
import os
import socketserver
import sys

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), '..'))


class Handler(http.server.SimpleHTTPRequestHandler):
    extensions_map = {
        **http.server.SimpleHTTPRequestHandler.extensions_map,
        '.wasm': 'application/wasm',
        '.mjs': 'text/javascript',
        '.js': 'text/javascript',
        '.json': 'application/json',
        '.html': 'text/html',
        '.css': 'text/css',
        '.svg': 'image/svg+xml',
        '.otf': 'font/otf',
        '.ttf': 'font/ttf',
        '.woff2': 'font/woff2',
        '.frag': 'application/octet-stream',
    }

    def end_headers(self):
        self.send_header('Cross-Origin-Opener-Policy', 'same-origin')
        self.send_header('Cross-Origin-Embedder-Policy', 'require-corp')
        self.send_header('Cross-Origin-Resource-Policy', 'same-origin')
        self.send_header('Cache-Control', 'no-store, must-revalidate')
        super().end_headers()

    def log_message(self, fmt, *args):
        if not self.server.quiet:
            super().log_message(fmt, *args)


class Server(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads = True
    allow_reuse_address = True
    quiet = False


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('port', nargs='?', type=int, default=8080)
    ap.add_argument('--dir', default=os.path.join(ROOT, 'app', 'build', 'web'),
                    help='directory to serve (default: app/build/web)')
    ap.add_argument('--host', default='127.0.0.1', help='bind address (default 127.0.0.1)')
    ap.add_argument('--quiet', action='store_true', help='no request log')
    a = ap.parse_args(argv)
    directory = os.path.abspath(a.dir)
    if not os.path.isdir(directory):
        sys.exit(f'serve_web.py: {directory} does not exist (run `flutter build web --wasm` in app/ first)')
    handler = lambda *args, **kw: Handler(*args, directory=directory, **kw)  # noqa: E731
    with Server((a.host, a.port), handler) as httpd:
        httpd.quiet = a.quiet
        print(f'serving {directory} on http://{"localhost" if a.host == "127.0.0.1" else a.host}:{a.port} '
              f'(COOP/COEP: crossOriginIsolated)')
        try:
            httpd.serve_forever()
        except KeyboardInterrupt:
            pass


if __name__ == '__main__':
    main()
