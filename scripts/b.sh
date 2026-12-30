#!/bin/bash
# Kısa çıktı veren derleme: yalnızca hatalar; hata varsa 1 döner.
cd "$(dirname "$0")/.."; L=$(mktemp); swift build -c release "$@" >"$L" 2>&1; R=$?
[ $R -ne 0 ] && grep -E 'error' "$L" | sort -u | head -30 || echo "derlendi"
rm -f "$L"; exit $R
