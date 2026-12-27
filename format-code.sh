#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "$0")"; pwd)

if ! command -v clang-format >/dev/null 2>&1; then
  echo "Error: clang-format is not installed." >&2
  echo "Install it manually (for example: brew install clang-format) and re-run this script." >&2
  exit 1
fi

MODE="-i"
if [ "${1:-}" = "--check" ]; then
  MODE="--dry-run --Werror"
elif [ "${1:-}" != "" ]; then
  echo "Usage: bash format-code.sh [--check]" >&2
  exit 2
fi

FILES=()
while IFS= read -r -d '' file; do
  FILES+=("$file")
done < <(find "${SCRIPT_DIR}/src" "${SCRIPT_DIR}/Tests" \
  -type f \( -name '*.h' -o -name '*.m' -o -name '*.mm' \) -print0 | sort -z)

if [ "${#FILES[@]}" -eq 0 ]; then
  exit 0
fi

# shellcheck disable=SC2086
clang-format ${MODE} "${FILES[@]}"
