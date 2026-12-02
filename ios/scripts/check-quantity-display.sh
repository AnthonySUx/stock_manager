#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/../.."

# Catch adjacent number/unit interpolations and the equivalent string concatenation.
if git grep -nE -e '\)\\\([^)"[:space:]]*[Uu]nit\)' \
    -e 'fmt\(.*\)\)[[:space:]]*\\\([^)"[:space:]]*[Uu]nit\)' \
    -e 'fmt\([^)]*\)[[:space:]]*\+[[:space:]]*[^[:space:]]*[Uu]nit' -- 'ios/*.swift'; then
    exit 1
else
    grep_status=$?
    if [[ $grep_status -ne 1 ]]; then
        exit "$grep_status"
    fi
fi
