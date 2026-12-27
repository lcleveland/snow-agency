#!/usr/bin/env bash
# Usage: tests/eval.sh   -- evaluates tests/cases.nix; prints failures, exits 1 on any.
set -euo pipefail
out=$(nix eval --impure --raw -f "$(dirname "$0")/eval.nix")
if [ -n "$out" ]; then printf 'FAIL\n%s' "$out"; exit 1; fi
echo "all eval cases pass"
