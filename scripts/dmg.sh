#!/bin/bash
# build/Shitsuji.dmg: başkasına verilecek kopya. Geliştirici sertifikası e-posta adresini taşıdığı için
# bu kopya kimliksiz (ad-hoc) imzalanır; kimliksiz imzada kitaplık denetimi takım kimliği bulamadığından runtime seçeneği yoktur.
set -euo pipefail
cd "$(dirname "$0")/.."
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT; A="$T/dmg/Shitsuji.app"; O=build/Shitsuji.dmg
mkdir "$T/dmg"; ditto build/Shitsuji.app "$A"; xattr -cr "$A"
rm -rf "$A"/Contents/Frameworks/*.framework/Versions/A/{Headers,Modules} "$A"/Contents/Frameworks/*.framework/{Headers,Modules}
# Hata ayıklama kayıtları derleyenin klasör yollarını (dolayısıyla adını) taşır.
# Üzerine yazılan imzanın eskisi dosyanın sonunda kalabildiğinden önce tümüyle sökülür.
for f in "$A"/Contents/MacOS/* "$A"/Contents/Frameworks/*.framework/Versions/A/{whisper,llama}; do
  [ -f "$f" ] || continue; codesign --remove-signature "$f"; strip -S -x "$f" 2>/dev/null
done
for f in Frameworks/whisper.framework Frameworks/llama.framework MacOS/Ear MacOS/Mind; do codesign --force -s - "$A/Contents/$f"; done
codesign --force --entitlements App/app.entitlements -s - "$A"; codesign --verify --deep --strict "$A"
! LC_ALL=C grep -rqaF -e "$HOME" -e "Apple Development" -e "Developer ID" "$A" || { echo "pakette kişisel iz kaldı"; exit 1; }
cp LICENSE LICENSE-MIT.txt "App/Read me first.txt" "App/Önce oku.txt" "$T/dmg/"; ln -s /Applications "$T/dmg/Applications"
rm -f "$O"; hdiutil create -volname "Shitsuji" -srcfolder "$T/dmg" -fs APFS -format ULMO -quiet "$O"
echo "hazır: $O ($(du -h "$O" | cut -f1))"
