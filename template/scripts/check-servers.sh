#!/usr/bin/env bash
# Lists the org's hosted MCP servers and whether each is active.
# Exits 1 if an active server is neither one of this template's servers nor named with --allow:
# every active server is reachable by every user your External Client App authorizes, and only the
# template's servers apply your block list. Exits 2 if the list could not be read or checked.
#
# Usage: ./scripts/check-servers.sh --org <alias> [--api 67.0] [--allow <server>[,<server>...]]
#   --api        67.0 or later (earlier versions return NOT_FOUND)
#   --allow      servers you use on purpose, e.g. sobject-reads (Path 1B) or platform.sobject-reads
#   --from-file  check a saved JSON response instead of calling the org (for tests)
set -euo pipefail
ORG=""; API="67.0"; ALLOW=""; FROM_FILE=""
while [ $# -gt 0 ]; do
  case "$1" in
    --org) ORG="${2:-}"; shift 2 ;;
    --api) API="${2:-}"; shift 2 ;;
    --allow) ALLOW="${2:-}"; shift 2 ;;
    --from-file) FROM_FILE="${2:-}"; shift 2 ;;
    -h|--help) sed -n '2,11p' "$0"; exit 0 ;;
    *) echo "Unknown option: $1" >&2; exit 2 ;;
  esac
done
command -v node >/dev/null || { echo "Node.js must be on your PATH (install Node.js LTS; the sf installer's own Node.js is not on PATH)." >&2; exit 2; }
HERE="$(cd "$(dirname "$0")" && pwd)"

if [ -n "$FROM_FILE" ]; then
  RAW="$(cat "$FROM_FILE")"
else
  [ -n "$ORG" ] || { echo "Missing --org <alias>" >&2; exit 2; }
  RAW="$(sf api request rest "/services/data/v$API/api-catalog/mcp-servers" --target-org "$ORG")" \
    || { echo "Could not read the server list from $ORG (is the org authorized, and is --api 67.0 or later?)." >&2; exit 2; }
fi
printf '%s' "$RAW" | ALLOW="$ALLOW" node "$HERE/lib/check-servers.js"
