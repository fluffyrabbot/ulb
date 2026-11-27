#!/bin/sh
# SPDX-License-Identifier: MIT
# Run on Linux with Swift, or inside the Swift container used by verify-linux.sh.
set -eu

[ "$(uname -s)" = Linux ] || { echo "Build the Linux package on Linux." >&2; exit 1; }
repository=$(cd "$(dirname "$0")/.." && pwd)
cd "$repository"
scratch=${LIKE_BUTTON_BUILD_DIRECTORY:-"$repository/.build-linux"}/swift
output=${1:-"$repository/build/linux"}
mkdir -p "$output"
output=$(cd "$output" && pwd)
stage=$(mktemp -d "$output/.package.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT

swift build -c release --product like-button-host --static-swift-stdlib --scratch-path "$scratch"
products=$(swift build -c release --show-bin-path --scratch-path "$scratch")
version=$(sed -n 's/^[[:space:]]*CFBundleShortVersionString: "\([^"]*\)".*/\1/p' project.yml)
test -n "$version"
archive="universal-like-button-$version-linux-$(uname -m).tar.gz"
package="$stage/universal-like-button"
mkdir -p "$package/BrowserExtension/icons"
install -m 755 "$products/like-button-host" "$package/like-button-host"
strip --strip-debug "$package/like-button-host"
set -- "$products"/UniversalLikeButton_LikeButtonCore.*/TablerIcons
[ "$#" -eq 1 ] || { echo "Expected one SwiftPM icon bundle." >&2; exit 1; }
for resource in tabler-icons.ttf tabler-icons.json LICENSE; do
    test -s "$1/$resource" || { echo "Missing SwiftPM resource: $resource" >&2; exit 1; }
done
fluent_dir="$(dirname "$1")/FluentEmoji"
for resource in fluent-emoji.json LICENSE; do
    test -s "$fluent_dir/$resource" || { echo "Missing SwiftPM resource: FluentEmoji/$resource" >&2; exit 1; }
done
cp -R "$(dirname "$1")" "$package/"

# Keep the unpacked manifest's public key so the installed host recognises its ID.
cp BrowserExtension/*.js BrowserExtension/*.html BrowserExtension/*.css BrowserExtension/manifest.json "$package/BrowserExtension/"
cp BrowserExtension/icons/*.png "$package/BrowserExtension/icons/"
cp README.md "$package/"
tar -czf "$stage/$archive" -C "$stage" universal-like-button
mv "$stage/$archive" "$output/$archive"
sha256sum "$output/$archive"
