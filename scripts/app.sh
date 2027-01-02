#!/bin/bash
# build/Shitsuji.app üretir ve imzalar. DEV=1 verilirse geliştirme araçları da derlenir.
set -euo pipefail
cd "$(dirname "$0")/.."
scripts/b.sh
B=$(swift build -c release --show-bin-path); A=build/Shitsuji.app
rm -rf "$A"; mkdir -p "$A/Contents/"{MacOS,Frameworks,Resources}
cp "$B/Shitsuji" "$B/Ear" "$B/Mind" "$A/Contents/MacOS/"
for f in whisper llama; do ditto "$B/$f.framework" "$A/Contents/Frameworks/$f.framework"; done
cp App/Info.plist "$A/Contents/Info.plist"; cp -R App/*.lproj "$A/Contents/Resources/"
cp LICENSE LICENSE-MIT.txt "$A/Contents/Resources/"
swift scripts/icon.swift build/AppIcon.iconset && iconutil -c icns build/AppIcon.iconset -o "$A/Contents/Resources/AppIcon.icns"
ID=${SIGN_ID:-$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development|Developer ID/{print $2; exit}')}; ID=${ID:--}
# Sertifika yoksa kimliksiz imzalanır; o zaman runtime seçeneği kitaplıkların yüklenmesini engeller.
RT=(--options runtime); [ "$ID" = - ] && RT=()
for f in Frameworks/whisper.framework Frameworks/llama.framework MacOS/Ear MacOS/Mind; do codesign --force ${RT[@]+"${RT[@]}"} --timestamp=none -s "$ID" "$A/Contents/$f"; done
codesign --force ${RT[@]+"${RT[@]}"} --timestamp=none --entitlements App/app.entitlements -s "$ID" "$A"
codesign --verify --deep --strict "$A" && echo "hazır: $A ($(du -sh "$A" | cut -f1))"
