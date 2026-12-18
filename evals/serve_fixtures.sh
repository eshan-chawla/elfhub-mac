#!/bin/sh
# Serves evals/fixtures/ to this Mac only (127.0.0.1, never the network), so the browser
# tasks open their test pages as real http pages, which elfhub's extension reads (Chrome
# keeps extensions off file:// pages). Run it in the VM before a browser task; Ctrl-C stops it.
# Usage: evals/serve_fixtures.sh [port]   (8765 by default, the port the tasks use)
set -eu
port="${1:-8765}"
cd "$(dirname "$0")/fixtures"
echo "Serving $(pwd) at http://127.0.0.1:$port/ (this Mac only)"
exec python3 -m http.server "$port" --bind 127.0.0.1
