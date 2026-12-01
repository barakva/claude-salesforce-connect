#!/usr/bin/env bash
# Deploys the Claude connector template in the 2 required steps.
#   Step 1: Apex tools, block list (CMDT), permission sets. Runs the template's Apex tests.
#   Step 2: the MCP server definition. It must be a separate deploy: the server can only
#           reference the Apex class after the class is in the org.
#
# Usage (run from the template/ folder):
#   ./scripts/deploy.sh --org <sandbox-alias>                 # read-only server
#   ./scripts/deploy.sh --org <sandbox-alias> --edit          # read + edit server
#   ./scripts/deploy.sh --org <sandbox-alias> --feature-rows  # also deploy optional/feature-rows
#   ./scripts/deploy.sh --org <alias> --step 1|2              # run one step only
#   --dry-run validates without saving; --yes skips the confirmation prompt.
set -euo pipefail

ORG=""; EDIT=0; FEATURE_ROWS=0; STEP="all"; DRY_RUN=0; YES=0
while [ $# -gt 0 ]; do
  case "$1" in
    --org) ORG="${2:-}"; shift 2 ;;
    --edit) EDIT=1; shift ;;
    --feature-rows) FEATURE_ROWS=1; shift ;;
    --step) STEP="${2:-}"; shift 2 ;;
    --dry-run) DRY_RUN=1; shift ;;
    --yes) YES=1; shift ;;
    -h|--help) sed -n '2,14p' "$0"; exit 0 ;;
    *) echo "Unknown option: $1" >&2; exit 2 ;;
  esac
done
[ -n "$ORG" ] || { echo "Missing --org <alias>. Example: ./scripts/deploy.sh --org dev-sandbox" >&2; exit 2; }
case "$STEP" in all|1|2) ;; *) echo "--step must be 1 or 2" >&2; exit 2 ;; esac
[ -f sfdx-project.json ] || { echo "Run this from the template/ folder." >&2; exit 2; }

echo "Target org:"
sf org display --target-org "$ORG" 2>/dev/null | grep -E "Username|Instance Url" || { echo "Org '$ORG' is not logged in. Run: sf org login web --alias $ORG" >&2; exit 2; }
SERVER_DIR="server/read-only"; [ "$EDIT" = 1 ] && SERVER_DIR="server/read-write"
echo "Server: $SERVER_DIR   Edit tool: $([ "$EDIT" = 1 ] && echo yes || echo no)   Feature rows: $([ "$FEATURE_ROWS" = 1 ] && echo yes || echo no)   Dry run: $([ "$DRY_RUN" = 1 ] && echo yes || echo no)"
if [ "$YES" != 1 ]; then
  [ -t 0 ] || { echo "No terminal for the confirmation prompt. Re-run with --yes to deploy without it." >&2; exit 2; }
  CONFIRM=""
  read -r -p "Type the org alias again to deploy: " CONFIRM || true
  [ "$CONFIRM" = "$ORG" ] || { echo "Cancelled."; exit 1; }
fi

DRY=(); [ "$DRY_RUN" = 1 ] && DRY=(--dry-run)

if [ "$STEP" = all ] || [ "$STEP" = 1 ]; then
  SOURCES=(--source-dir force-app); TESTS=(--tests ClaudeMcpQueryToolTest)
  [ "$EDIT" = 1 ] && SOURCES+=(--source-dir optional/edit-tool) && TESTS+=(--tests ClaudeMcpRecordToolTest)
  [ "$FEATURE_ROWS" = 1 ] && SOURCES+=(--source-dir optional/feature-rows)
  echo; echo "Step 1/2: Apex, block list, permission sets (runs Apex tests)..."
  sf project deploy start "${SOURCES[@]}" --test-level RunSpecifiedTests "${TESTS[@]}" \
    --target-org "$ORG" --wait 30 ${DRY[@]+"${DRY[@]}"} \
    || { echo; echo "Step 1 failed: nothing was saved (Salesforce deploys are all-or-nothing). Fix the error above and run the script again." >&2; exit 1; }
fi

if [ "$STEP" = all ] || [ "$STEP" = 2 ]; then
  if [ "$DRY_RUN" = 1 ] && [ "$STEP" = all ]; then
    echo; echo "Step 2/2 skipped in a dry run: the server needs the Apex class from step 1 to exist in the org."
  else
    echo; echo "Step 2/2: MCP server definition ($SERVER_DIR)..."
    sf project deploy start --source-dir "$SERVER_DIR" --target-org "$ORG" --wait 30 ${DRY[@]+"${DRY[@]}"} \
      || { echo; echo "Step 2 failed. Step 1 is already in the org. Fix the error above, then run only step 2: --step 2" >&2; exit 1; }
  fi
fi

echo
echo "Next: activate the server (Setup > MCP Servers), deactivate every other server,"
echo "then run ./scripts/check-servers.sh --org $ORG"
