#!/usr/bin/env bash
# check-hana-env.sh
# Gridex
#
# Validates the SAP HANA client environment:
# - Python 3.8+ is available
# - hdbcli package is installed

set -euo pipefail

PYTHON_CMD="${PYTHON_CMD:-python3}"

echo "=== SAP HANA Gridex Environment Check ==="
echo ""

# 1. Check Python availability and version
echo "[1/2] Checking Python..."
if ! command -v "$PYTHON_CMD" &>/dev/null; then
    echo "ERROR: Python 3 not found. Please install Python 3.8 or later."
    echo "  Tried: $PYTHON_CMD"
    exit 1
fi

PYTHON_VERSION=$("$PYTHON_CMD" --version 2>&1 || true)
echo "  Found: $PYTHON_VERSION"

# Extract version numbers
if [[ "$PYTHON_VERSION" =~ Python[[:space:]]+([0-9]+)\.([0-9]+) ]]; then
    PYTHON_MAJOR="${BASH_REMATCH[1]}"
    PYTHON_MINOR="${BASH_REMATCH[2]}"
else
    echo "ERROR: Could not parse Python version."
    exit 1
fi

if (( PYTHON_MAJOR < 3 )) || (( PYTHON_MAJOR == 3 && PYTHON_MINOR < 8 )); then
    echo "ERROR: Python 3.8+ required, found $PYTHON_MAJOR.$PYTHON_MINOR"
    exit 1
fi

echo "  Python version OK (3.8+ required)"
echo ""

# 2. Check hdbcli package
echo "[2/2] Checking hdbcli package..."
HDB_OUTPUT=$("$PYTHON_CMD" -m pip show hdbcli 2>&1 || true)

if echo "$HDB_OUTPUT" | grep -q "Name: hdbcli"; then
    HDB_VERSION=$(echo "$HDB_OUTPUT" | grep "^Version:" | cut -d: -f2 | xargs || true)
    echo "  Found: hdbcli $HDB_VERSION"
    echo ""
    echo "=== All checks passed ==="
    exit 0
elif echo "$HDB_OUTPUT" | grep -q "WARNING: Package"; then
    # pip show returns non-zero when package not found
    echo "  hdbcli NOT found."
    echo ""
    echo "Install with: pip install hdbcli"
    exit 1
else
    echo "  hdbcli NOT found."
    echo ""
    echo "Install with: pip install hdbcli"
    exit 1
fi
