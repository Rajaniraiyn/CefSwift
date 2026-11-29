#!/bin/bash
# Builds the example as 1.0 and 1.1, makes an appcast with Sparkle's
# generate_appcast, serves it on 127.0.0.1 and opens 1.0, which finds 1.1.
#
#   Examples/SparkleUpdates/demo.sh               # then App menu › Check for Updates…
#   Examples/SparkleUpdates/demo.sh --unattended  # installs 1.1 with no clicks, checks it
#
# A throwaway EdDSA key pair is made for each run, in .build/demo with
# everything else, so the demo never touches the keychain. A real app makes
# its pair once with Sparkle's generate_keys, which keeps the private key in
# the login keychain.
set -euo pipefail
cd "$(dirname "$0")"

port=${PORT:-8754}
demo=.build/demo
app=SparkleExample.app

swift package resolve
bin=.build/artifacts/sparkle/Sparkle/bin

rm -rf "$demo"
mkdir -p "$demo/updates" "$demo/installed"
# Ed25519, as generate_keys makes: the private seed for generate_appcast's
# --ed-key-file, the public key for the Info.plist.
keys=$(swift - <<'SWIFT'
import CryptoKit
let key = Curve25519.Signing.PrivateKey()
print(key.rawRepresentation.base64EncodedString(), key.publicKey.rawRepresentation.base64EncodedString())
SWIFT
)
echo "${keys% *}" > "$demo/private-key"
key=${keys#* }
# A local feed over HTTP: NSAllowsLocalNetworking lets the app load it.
# A real app names an HTTPS feed in cefapp.json's infoPlist instead.
cat > "$demo/updates.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>SUFeedURL</key><string>http://127.0.0.1:$port/appcast.xml</string>
  <key>SUPublicEDKey</key><string>$key</string>
  <key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>
</dict></plist>
PLIST

bundle() {  # version build
    swift package --allow-writing-to-package-directory --allow-network-connections all \
        cef bundle --product SparkleExample --version "$1" --build "$2" --info-plist "$demo/updates.plist"
    ditto -c -k --sequesterRsrc --keepParent "dist/$app" "$demo/updates/SparkleExample-$1.zip"
}
bundle 1.0 1
ditto "dist/$app" "$demo/installed/$app"
bundle 1.1 2

# Signs each archive with the private key, writes appcast.xml and makes the
# 1.0 → 1.1 delta.
"$bin/generate_appcast" --ed-key-file "$demo/private-key" "$demo/updates"
ls -l "$demo/updates"

python3 -m http.server "$port" --bind 127.0.0.1 --directory "$demo/updates" >"$demo/server.log" 2>&1 &
server=$!
trap 'kill $server 2>/dev/null' EXIT
sleep 1

installed="$demo/installed/$app"
version() { /usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$installed/Contents/Info.plist"; }

if [[ ${1:-} != --unattended ]]; then
    open "$installed"
    echo "Serving the appcast on http://127.0.0.1:$port/appcast.xml; 1.0 is open."
    echo "App menu › Check for Updates… installs 1.1. Press Return to stop the server."
    read -r
    exit 0
fi

"$PWD/$installed/Contents/MacOS/SparkleExample" -installUpdateNow YES >"$demo/app.log" 2>&1 &
for _ in $(seq 1 180); do
    [ "$(version)" = 1.1 ] && break
    sleep 1
done
sleep 5  # Sparkle relaunches the new version
pkill -f "$PWD/$installed/Contents/MacOS/SparkleExample" || true
grep -E 'GET /' "$demo/server.log" || true
echo "Installed: $(version)"
if [ "$(version)" != 1.1 ]; then echo "The update did not install." >&2; exit 1; fi
codesign --verify --strict --deep "$installed"
echo "Updated to 1.1; signature valid."
