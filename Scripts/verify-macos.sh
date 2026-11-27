#!/bin/sh
# SPDX-License-Identifier: MIT
# Runs, on macOS, every suite that runs there, one after another and with every test
# required (LIKE_BUTTON_EVERY_TEST_REQUIRED): the package's tests, a build of the
# application, the browser extension's tests and the page's tests.
#
# The application is built into .build/xcode, apart from build/, which holds the copy a
# person runs and a browser starts as its host: a run here leaves that copy alone, and
# the extension's tests are given the one built here.
set -eu

[ "$(uname -s)" = Darwin ] || { echo "Run verify-macos.sh on macOS." >&2; exit 1; }

repository=$(cd "$(dirname "$0")/.." && pwd)
cd "$repository"

swift test
xcodegen generate
derived="$repository/.build/xcode"
# Signed with APPLE_SIGNING_IDENTITY, or the keychain's Apple Development identity; never ad hoc.
identity=$(node Scripts/signing-identity.mjs)
xcodebuild -project UniversalLikeButton.xcodeproj -scheme UniversalLikeButton -derivedDataPath "$derived" -configuration Debug -quiet \
    APPLE_SIGNING_IDENTITY="$identity" build

removes_node_modules=false
cleanup() {
    if "$removes_node_modules"; then rm -rf "$repository/node_modules"; fi
}
trap cleanup EXIT

if [ ! -d "$repository/node_modules" ]; then
    removes_node_modules=true
    npm ci --no-audit --no-fund
fi

LIKE_BUTTON_EVERY_TEST_REQUIRED=1 \
    LIKE_BUTTON_HOST_EXECUTABLE="$derived/Build/Products/Debug/Universal Like Button.app/Contents/MacOS/Universal Like Button" \
    npm --workspace=BrowserExtensionTests test
LIKE_BUTTON_EVERY_TEST_REQUIRED=1 npm --workspace=PageTests test
