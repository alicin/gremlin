#!/bin/bash
set -euo pipefail

[[ "$(uname -s)" == Darwin ]] || exit 0

src="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
app="/Applications/Gremlin.app"
# Where install.sh used to put it.
old_app="$HOME/Applications/Gremlin.app"
lsregister=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
identity="Gremlin Code Signing"
keychain="$HOME/Library/Keychains/login.keychain-db"
domain="gui/$(id -u)"

# Google Drive runs through this rclone. Bump the version and both checksums together, from the release's SHA256SUMS.
rclone_version=1.76.1
rclone_sha256_arm64=f8a11796fca19cf93e8f2ea9975c63ce976b48975af3f3ccf734441479eac292
rclone_sha256_amd64=e87e6578a46f1f4fc6c47f06cc998b738c6ef4499ead8409f1a85fef63386213

if [[ ! -w /Applications ]]; then
    echo "gremlin: can't write to /Applications, install from an admin account" >&2
    exit 1
fi

if ! xcrun --find swiftc >/dev/null 2>&1; then
    echo "gremlin: swiftc not found, run xcode-select --install" >&2
    exit 1
fi

build="$(mktemp -d)"
trap 'rm -rf "$build"' EXIT

# Screen Recording grants follow the signing certificate, so a stable one keeps the grant across rebuilds.
# An Apple Development certificate also keeps keychain access: macOS ties that to the team, not to each build.
apple_identity=$(security find-identity -v -p codesigning "$keychain" | awk '/"Apple Development: / { print $2; exit }')
if [[ -n "$apple_identity" ]]; then
    identity=$apple_identity
elif ! security find-identity -p codesigning "$keychain" | grep -q "\"$identity\""; then
    echo "Creating the \"$identity\" certificate in the login keychain..."
    # macOS's own openssl: `security import` rejects the PKCS#12 that Homebrew's OpenSSL 3+ writes.
    /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
        -keyout "$build/key.pem" -out "$build/cert.pem" -subj "/CN=$identity" \
        -addext "keyUsage=critical,digitalSignature" \
        -addext "extendedKeyUsage=critical,codeSigning" \
        -addext "basicConstraints=critical,CA:false" 2>/dev/null
    /usr/bin/openssl pkcs12 -export -inkey "$build/key.pem" -in "$build/cert.pem" \
        -name "$identity" -out "$build/identity.p12" -passout pass:gremlin
    security import "$build/identity.p12" -k "$keychain" -P gremlin -T /usr/bin/codesign >/dev/null
fi

case "$(uname -m)" in
    arm64) rclone_arch=arm64 rclone_sha256=$rclone_sha256_arm64 ;;
    x86_64) rclone_arch=amd64 rclone_sha256=$rclone_sha256_amd64 ;;
    *) echo "gremlin: no rclone for $(uname -m)" >&2; exit 1 ;;
esac
rclone_zip="rclone-v$rclone_version-osx-$rclone_arch.zip"
rclone_cache="$HOME/Library/Caches/Gremlin/$rclone_zip"
if [[ ! -f "$rclone_cache" ]] || ! echo "$rclone_sha256  $rclone_cache" | shasum -a 256 -c -s; then
    echo "Downloading rclone $rclone_version..."
    mkdir -p "$(dirname "$rclone_cache")"
    curl -fsSL --proto =https -o "$build/$rclone_zip" "https://downloads.rclone.org/v$rclone_version/$rclone_zip"
    if ! echo "$rclone_sha256  $build/$rclone_zip" | shasum -a 256 -c -s; then
        echo "gremlin: $rclone_zip doesn't match its checksum, not installing it" >&2
        exit 1
    fi
    mv "$build/$rclone_zip" "$rclone_cache"
fi

echo "Building Gremlin..."
mkdir -p "$build/Gremlin.app/Contents/MacOS" "$build/Gremlin.app/Contents/Resources" "$build/Gremlin.app/Contents/Helpers"
cp "$src/Info.plist" "$build/Gremlin.app/Contents/Info.plist"
cp "$src/AppIcon.icns" "$build/Gremlin.app/Contents/Resources/AppIcon.icns"
unzip -q -j "$rclone_cache" "*/rclone" -d "$build/rclone"
install -m 755 "$build/rclone/rclone" "$build/Gremlin.app/Contents/Helpers/rclone"
xcrun swiftc -O "$src"/*.swift -o "$build/Gremlin.app/Contents/MacOS/gremlin"
codesign --force --keychain "$keychain" --sign "$identity" "$build/Gremlin.app/Contents/Helpers/rclone"
codesign --force --keychain "$keychain" --sign "$identity" "$build/Gremlin.app"

pluck_agent="$HOME/Library/LaunchAgents/com.bunniesinc.pluck.plist"
if [[ -e "$pluck_agent" || -e "$HOME/Applications/Pluck.app" ]]; then
    echo "Removing Pluck, Gremlin replaces it..."
    launchctl bootout "$domain/com.bunniesinc.pluck" 2>/dev/null || true
    rm -rf "$HOME/Applications/Pluck.app" "$pluck_agent"
    pluck_removed=1
fi

echo "Installing to ${app/#$HOME/~}..."
pkill -x gremlin 2>/dev/null || true
while pgrep -x gremlin >/dev/null; do sleep 0.2; done
rm -rf "$app"
mv "$build/Gremlin.app" "$app"
if [[ -e "$old_app" ]]; then
    "$lsregister" -u "$old_app" 2>/dev/null || true
    rm -rf "$old_app"
fi
# Notifications and the Dock look the icon up by bundle ID, so the copy here is the one Launch Services should know.
"$lsregister" -f "$app"
open "$app"

echo "Gremlin is running in the menu bar"
if [[ -n "${pluck_removed:-}" ]]; then
    echo "Remove Pluck from System Settings > Privacy & Security > Screen Recording, and allow Gremlin when it asks"
fi
