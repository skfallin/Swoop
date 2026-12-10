#!/bin/bash
# Build, sign, notarize and publish a GitHub release.
#   CODESIGN_IDENTITY  signing identity (a "Developer ID Application" one for notarization)
#   NOTARY_PROFILE     keychain profile from `xcrun notarytool store-credentials` (omit to skip notarization)
#   REPO               GitHub repo (default: skfallin/Swoop)
#   DRAFT=1            create the release as a draft
set -e
trap 'rm -f build/Swoop-notarize.zip' EXIT
cd "$(dirname "$0")/.."

REPO="${REPO:-skfallin/Swoop}"
VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Info.plist)
APP="build/Swoop.app"
DMG="build/Swoop-${VERSION}.dmg"

if [[ -n "${NOTARY_PROFILE}" && "${CODESIGN_IDENTITY}" != "Developer ID Application"* ]]; then
  echo "Error: notarization needs a 'Developer ID Application' CODESIGN_IDENTITY." >&2
  exit 1
fi

notarize() {
  xcrun notarytool submit "$1" --keychain-profile "${NOTARY_PROFILE}" --wait
  xcrun stapler staple "$2"
}

./dist/build.sh --clean
codesign --verify --deep --strict "${APP}"

if [[ -n "${NOTARY_PROFILE}" ]]; then
  ditto -c -k --keepParent "${APP}" build/Swoop-notarize.zip
  notarize build/Swoop-notarize.zip "${APP}"
fi

./dist/deploy-to-dmg.sh

if [[ -n "${NOTARY_PROFILE}" ]]; then
  codesign --force --timestamp --sign "${CODESIGN_IDENTITY}" "${DMG}"
  notarize "${DMG}" "${DMG}"
  spctl -a -t open --context context:primary-signature -v "${DMG}"
fi

shasum -a 256 "${DMG}"

NOTES="Swoop ${VERSION}"
[[ -z "${NOTARY_PROFILE}" ]] && NOTES+=$'\n\nNot notarized yet: on first launch right-click Swoop.app → Open, or run `xattr -dr com.apple.quarantine /Applications/Swoop.app`.'

gh release create "v${VERSION}" "${DMG}" -R "${REPO}" --title "Swoop ${VERSION}" \
  --notes "${NOTES}" --generate-notes $([[ "${DRAFT}" == 1 ]] && echo --draft)
