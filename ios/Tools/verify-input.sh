#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
checker="$(mktemp)"
trap 'rm -f "$checker"' EXIT
curl -fsSL --proto '=https' --proto-redir '=https' --max-time 180 --retry 2 --max-filesize 10633451 -o "$checker" 'https://attaiptv.com/downloads/ATTA-AI-IPTV-4.0.4-Desktop-Source.zip'
python3 -I -B Tools/verifier.py "$checker"
