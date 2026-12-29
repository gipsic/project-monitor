#!/bin/bash
# Runs the tests against a temporary home folder.
set -euo pipefail
cd "$(dirname "$0")"
H=$(cd "$(mktemp -d /tmp/pm.XXXXXX)" && pwd -P); PIDS=()
trap 'kill ${PIDS[@]+"${PIDS[@]}"} 2>/dev/null || true; rm -rf "$H"' EXIT
mkdir -p "$H/.orbstack/run" "$H/.colima/default" "$H/.rd"
python3 Tests/mock_docker.py "$H/.orbstack/run/docker.sock" orb "$H/Projects/group" & PIDS+=($!)
python3 Tests/mock_docker.py "$H/.colima/default/docker.sock" col "$H/Projects/group" & PIDS+=($!)
python3 Tests/mock_claude_usage.py "$H/port" "$H/.claude" & PIDS+=($!)
python3 -c 'import socket,sys; socket.socket(socket.AF_UNIX).bind(sys.argv[1])' "$H/.rd/docker.sock"
swiftc -swift-version 5 -target arm64-apple-macosx14.0 -parse-as-library \
  Sources/ClaudeCode.swift Sources/ClaudeUsage.swift Sources/Cleaner.swift Sources/Collector.swift Sources/Disk.swift Sources/Docker.swift Sources/Labels.swift Sources/Lang.swift Sources/Pricing.swift Sources/Projects.swift Sources/Space.swift Sources/UsageLog.swift Sources/UsageStore.swift Tests/Tests.swift -o "$H/tests"
for _ in $(seq 50); do [ -e "$H/port" ] && break; sleep 0.1; done
"$H/tests" "$H"
