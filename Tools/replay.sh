#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
swiftc -O Farsill/Core/*.swift Tools/Replay/main.swift -o .build/replay
python3 Tools/Replay/frames.py | .build/replay
