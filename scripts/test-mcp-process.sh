#!/bin/zsh
# Tests the --mcp processes of the shared MCP file for real, outside the app: SIGKILL and SIGINT of the first process in
# the middle of writing a request, a closed input, three programs at once, and that stdout holds nothing but protocol
# messages. Starts no app and touches nothing of Freeport's: everything happens in a temporary folder.
set -euo pipefail
cd "${0:A:h}/.."
work=$(mktemp -d "${TMPDIR:-/tmp}/freeport-mcp-process.XXXXXX")
trap 'pkill -9 -f "$work/mcp-process" 2>/dev/null || true; rm -rf "$work"' EXIT
swiftc -swift-version 6 -O -o "$work/mcp-process" Sources/FreeportCore/*.swift scripts/mcp-process/main.swift 2>&1 \
    | { grep -E "error" || true; }
[[ -x "$work/mcp-process" ]] || { echo "FAIL: did not build"; exit 1; }
# Not exec: the shell must stay to remove the folder. The result of the checks is the script's.
result=0
python3 -I scripts/mcp-process/check.py "$work" || result=$?
exit $result
