#!/usr/bin/env bash
# Builds PedalJam's macOS installer (after PedalBeat's Tools/package-macos.sh): a signed .pkg that puts the app, with
# its AUv3 plug-in, its bass kits and Basic Pitch inside, into /Applications.
#
#   build/package/PedalJam-<version>.pkg
#
# Usage: ./Tools/package-macos.sh
#   NOTARIZE=1          notarize and staple the installer (needs `xcrun notarytool store-credentials <profile>`)
#   NOTARY_PROFILE=...  the notarytool keychain profile (default: PedalJam)
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

SCHEME="PedalJam-macOS"
TEAM="C9LBGZNZ6P"
SIGN_ID="Developer ID Application: Petar Gerov (${TEAM})"
INSTALLER_ID="Developer ID Installer: Petar Gerov (${TEAM})"
VERSION="$(grep -E '^\s*MARKETING_VERSION:' project.yml | head -1 | awk '{print $2}' | tr -d '"')"
VERSION="${VERSION:-0.1.0}"
APP_NAME="PedalJam"
PACKAGE_DIR="${ROOT}/build/package"
WORK="${PACKAGE_DIR}/work"
ARCHIVE="${WORK}/${APP_NAME}.xcarchive"
NOTARY_PROFILE="${NOTARY_PROFILE:-PedalJam}"
OUT="${PACKAGE_DIR}/${APP_NAME}-${VERSION}.pkg"

# The bass kits are gitignored (built in PedalBeat): without them the app has only the synth bass and pads.
if ! compgen -G "${ROOT}/Resources/BassKits/*.pbkit" >/dev/null; then
  echo "No bass kits in Resources/BassKits (copy them from PedalBeat): the installer would have none." >&2
  exit 1
fi

echo "==> Regenerating the Xcode project"
command -v xcodegen >/dev/null && xcodegen generate >/dev/null

for _ in 1 2 3 4 5; do rm -rf "${PACKAGE_DIR}" 2>/dev/null && break; sleep 1; done
mkdir -p "${WORK}"

echo "==> Archiving ${SCHEME} ${VERSION} (Developer ID)"
xcodebuild archive \
  -project PedalJam.xcodeproj \
  -scheme "${SCHEME}" \
  -configuration Release \
  -archivePath "${ARCHIVE}" \
  -destination "generic/platform=macOS" \
  DEVELOPMENT_TEAM="${TEAM}" \
  CODE_SIGN_STYLE=Manual \
  CODE_SIGN_IDENTITY="${SIGN_ID}" \
  OTHER_CODE_SIGN_FLAGS="--timestamp" \
  ENABLE_HARDENED_RUNTIME=YES \
  | grep -E "error:|warning: .*sign|ARCHIVE (SUCCEEDED|FAILED)" || true

APP="${ARCHIVE}/Products/Applications/${APP_NAME}.app"
APPEX="${APP}/Contents/PlugIns/PedalJamAU.appex"
[[ -d "${APP}" && -d "${APPEX}" ]] || { echo "The archive has no ${APP_NAME}.app with its plug-in" >&2; exit 1; }

echo "==> Checking what the app carries"
for part in "${APP}" "${APPEX}"; do
  res="${part}/Contents/Resources"
  [[ -d "${res}/BasicPitch" ]] || { echo "$(basename "${part}"): no Basic Pitch model" >&2; exit 1; }
  compgen -G "${res}/BassKits/*.pbkit" >/dev/null || { echo "$(basename "${part}"): no bass kits" >&2; exit 1; }
done
codesign -d --entitlements - "${APP}" 2>/dev/null | grep -q "com.apple.security.device.audio-input" \
  || { echo "The app may not use the audio input (entitlement missing)" >&2; exit 1; }

echo "==> Verifying the signature"
codesign --verify --deep --strict --verbose=2 "${APP}"
codesign -dv --verbose=4 "${APP}" 2>&1 | grep -E "Authority=Developer ID|TeamIdentifier|Runtime" || true

echo "==> Building the installer"
APP_ROOT="${WORK}/app-root"
mkdir -p "${APP_ROOT}"
ditto "${APP}" "${APP_ROOT}/${APP_NAME}.app"
# Fixed in /Applications (not moved onto another copy of PedalJam.app elsewhere on the Mac).
pkgbuild --analyze --root "${APP_ROOT}" "${WORK}/app.plist" >/dev/null
plutil -replace 0.BundleIsRelocatable -bool NO "${WORK}/app.plist"
pkgbuild --root "${APP_ROOT}" --component-plist "${WORK}/app.plist" --install-location /Applications \
  --identifier com.pedaljam.pkg.app --version "${VERSION}" "${WORK}/app.pkg" >/dev/null

RES="${WORK}/resources"
mkdir -p "${RES}"
cat > "${RES}/Welcome.txt" <<EOF
PedalJam ${VERSION} (beta)

A bass player and pads that follow the chords you play on your guitar.

• The PedalJam app, in Applications: plug your guitar into your audio interface, choose it under Audio Settings
  (the gear), press Play and play a chord.
• The PedalJam plug-in (Audio Unit, a music effect): put it on your guitar's channel in Logic, MainStage or
  GarageBand.

After installing, open PedalJam once so macOS registers the plug-in. With PedalBeat: turn on MIDI Clock Out in
PedalBeat and choose "PedalBeat Clock" under Tempo From in PedalJam.
EOF
cat > "${WORK}/PedalJam.dist" <<EOF
<?xml version="1.0" encoding="utf-8"?>
<installer-gui-script minSpecVersion="2">
  <title>PedalJam</title>
  <welcome file="Welcome.txt" mime-type="text/plain"/>
  <options customize="never" require-scripts="false" hostArchitectures="arm64,x86_64"/>
  <domains enable_localSystem="true"/>
  <allowed-os-versions><os-version min="15.0"/></allowed-os-versions>
  <choices-outline><line choice="app"/></choices-outline>
  <choice id="app" title="PedalJam" description="The PedalJam app with its Audio Unit plug-in, in Applications.">
    <pkg-ref id="com.pedaljam.pkg.app"/>
  </choice>
  <pkg-ref id="com.pedaljam.pkg.app" version="${VERSION}" onConclusion="none">app.pkg</pkg-ref>
</installer-gui-script>
EOF
productbuild --distribution "${WORK}/PedalJam.dist" --package-path "${WORK}" --resources "${RES}" \
  --sign "${INSTALLER_ID}" --timestamp "${OUT}" >/dev/null
pkgutil --check-signature "${OUT}" | sed -n "1,4p"

if [[ "${NOTARIZE:-0}" == "1" ]]; then
  echo "==> Notarizing (profile: ${NOTARY_PROFILE})"
  xcrun notarytool submit "${OUT}" --keychain-profile "${NOTARY_PROFILE}" --wait
  xcrun stapler staple "${OUT}"
  xcrun stapler validate "${OUT}"
else
  echo "==> Not notarized: other Macs warn before opening it (NOTARIZE=1 after notarytool store-credentials)"
fi

for _ in 1 2 3 4 5; do rm -rf "${WORK}" 2>/dev/null && break; sleep 1; done
echo
echo "Installer ready: ${OUT} ($(du -h "${OUT}" | cut -f1))"
