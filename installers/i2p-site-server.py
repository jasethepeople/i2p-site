from __future__ import annotations

import argparse
import http.server
import pathlib
import urllib.parse


class StaticHandler(http.server.SimpleHTTPRequestHandler):
    server_version = "I2PStatic"
    sys_version = ""

    def translate_path(self, request_path: str) -> str:
        try:
            decoded = urllib.parse.unquote(urllib.parse.urlsplit(request_path).path, errors="strict")
        except (UnicodeError, ValueError):
            return str(pathlib.Path(self.directory) / ".not-found")
        parts = [part for part in decoded.split("/") if part]
        if any(part in {".", ".."} or part.startswith(".") for part in parts):
            return str(pathlib.Path(self.directory) / ".not-found")
        root = pathlib.Path(self.directory).resolve()
        candidate = root.joinpath(*parts)
        current = root
        for part in parts:
            current = current / part
            if current.is_symlink():
                return str(root / ".not-found")
        try:
            resolved = candidate.resolve()
            resolved.relative_to(root)
        except (OSError, ValueError):
            return str(root / ".not-found")
        return str(resolved)

    def list_directory(self, path: str):
        self.send_error(403, "Directory listing is disabled")
        return None

    def end_headers(self) -> None:
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Referrer-Policy", "no-referrer")
        self.send_header("Cache-Control", "public, max-age=300")
        super().end_headers()

    def log_message(self, format: str, *args: object) -> None:
        return


class LoopbackServer(http.server.ThreadingHTTPServer):
    daemon_threads = True
    allow_reuse_address = True


def main() -> int:
    parser = argparse.ArgumentParser(description="Serve a static I2P site on loopback only.")
    parser.add_argument("--root", type=pathlib.Path, required=True)
    parser.add_argument("--bind", default="127.0.0.1", choices=["127.0.0.1"])
    parser.add_argument("--port", type=int, required=True)
    args = parser.parse_args()
    root = args.root.expanduser().resolve(strict=True)
    if not root.is_dir() or not 1 <= args.port <= 65535:
        parser.error("--root must be a directory and --port must be 1–65535")
    handler = lambda *handler_args, **handler_kwargs: StaticHandler(
        *handler_args, directory=str(root), **handler_kwargs
    )
    with LoopbackServer((args.bind, args.port), handler) as server:
        server.serve_forever(poll_interval=0.5)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
