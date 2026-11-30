#!/bin/zsh
# Publishes the Mac app to the GitHub release v<version>: Nikxel.dmg to install
# it, and Nikxel-mac.zip, which installed copies update from (Updater.swift).
#
# Release Windows first (`cd windows && GH_TOKEN=... npm run release`): it
# creates v<version>, and this adds the Mac files to it. Bump the version in
# both Nikxel.app/Contents/Info.plist and windows/package.json, and commit.
set -e
cd "$(dirname "$0")"
VER=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' Nikxel.app/Contents/Info.plist)
WINVER=$(grep -m1 '"version"' windows/package.json | cut -d'"' -f4)
[ "$VER" = "$WINVER" ] || { echo "Info.plist says $VER but windows/package.json says $WINVER"; exit 1; }
[ -z "$(git status --porcelain -uno)" ] || { echo "Commit first: the release is built from HEAD."; exit 1; }

# A fresh clone of HEAD: committed code only, so no private/ (owner build).
T=$(mktemp -d)
git clone -q . "$T/nikxel"
(cd "$T/nikxel" && RELEASE=1 ./build.sh)
APP="$T/nikxel/Nikxel.app"
# Installed copies only accept an update signed by the same certificate.
codesign -dvv "$APP" 2>&1 | grep -q '^Authority=Nikxel$' ||
  { echo "Not signed with the Nikxel certificate; installed copies would refuse this update."; exit 1; }

ditto -c -k --keepParent "$APP" "$T/Nikxel-mac.zip"
mkdir "$T/dmg" && ditto "$APP" "$T/dmg/Nikxel.app" && ln -s /Applications "$T/dmg/Applications"
hdiutil create -quiet -volname Nikxel -srcfolder "$T/dmg" -format UDZO "$T/Nikxel.dmg"

REPO=nikhildhanda04/nikxel
gh release view "v$VER" -R $REPO >/dev/null 2>&1 || gh release create "v$VER" -R $REPO --title "Nikxel $VER" --notes ""
gh release upload "v$VER" -R $REPO "$T/Nikxel-mac.zip" "$T/Nikxel.dmg" --clobber
rm -rf "$T"
echo "Published Nikxel $VER for Mac."
