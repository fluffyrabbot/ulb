#!/bin/sh
# SPDX-License-Identifier: MIT
# Runs, on a Linux machine, every suite that runs there: the core's and the host's
# tests, then the browser extension's tests with a real Chromium talking to the host,
# then the page's tests in Chromium and WebKit, or in those of them that
# LIKE_BUTTON_PAGE_ENGINES names: Playwright builds its WebKit for a few distributions,
# and on another it cannot start.
#
# Every test is required (LIKE_BUTTON_EVERY_TEST_REQUIRED): a machine with no host built
# or with a browser missing from Playwright's cache fails here, where a run by hand
# passes such tests over.
#
# The Swift suites and the host's release build run in the official Swift image, so
# the machine needs no Swift of its own, only a container tool. The host is built
# with the Swift runtime linked in, as it is given to people, and then runs on the
# machine itself, where the browser starts it.
#
# LIKE_BUTTON_BUILD_DIRECTORY   where builds are kept between runs; .build-linux here by default
# LIKE_BUTTON_CONTAINER_TOOL    podman by default; docker serves as well
# LIKE_BUTTON_PAGE_ENGINES      the browsers the page's tests run in, separated by commas; both by default
set -eu

repository=$(cd "$(dirname "$0")/.." && pwd)
build=${LIKE_BUTTON_BUILD_DIRECTORY:-$repository/.build-linux}
container=${LIKE_BUTTON_CONTAINER_TOOL:-podman}
image=docker.io/library/swift:6.4

mkdir -p "$build/swift" "$build/temporary"
build=$(cd "$build" && pwd)

"$container" run --rm --volume "$repository":/source --workdir /source --volume "$build/swift":/build "$image" sh -c '
    set -eu
    swift test --scratch-path /build
    swift build --configuration release --product like-button-host --static-swift-stdlib --scratch-path /build
'

# The checkout is left as it was found: workspace packages are removed again unless
# they were already present.
removes_node_modules=false
verification_directory=$(mktemp -d "$build/temporary/package.XXXXXXXX")
clean_up() {
    rm -rf "$verification_directory"
    if "$removes_node_modules"; then rm -rf "$repository/node_modules"; fi
}
trap clean_up EXIT

cd "$repository"
LIKE_BUTTON_RELEASE_PRODUCTS_DIRECTORY="$build/swift/release" \
    sh Scripts/package-linux.sh "$verification_directory"
mkdir "$verification_directory/extracted"
set -- "$verification_directory"/universal-like-button-*-linux-*.tar.gz
test "$#" -eq 1
tar -xzf "$1" -C "$verification_directory/extracted"
package="$verification_directory/extracted/universal-like-button"
test -x "$package/like-button-host"
set -- "$package"/UniversalLikeButton_LikeButtonCore.*
test "$#" -eq 1
test -s "$1/TablerIcons/tabler-icons.ttf"
test -s "$1/TablerIcons/tabler-icons.json"
test -s "$1/TablerIcons/LICENSE"
test -s "$1/FluentEmoji/fluent-emoji.json"
test -s "$1/FluentEmoji/LICENSE"
test -s "$package/BrowserExtension/manifest.json"
test -s "$package/BrowserExtension/LICENSE"
mkdir "$verification_directory/store"
"$package/like-button-host" export --store "$verification_directory/store"

if [ ! -d "$repository/node_modules" ]; then
    removes_node_modules=true
    npm ci --no-audit --no-fund
fi

# The extension's tests keep their stores and browser profiles beside the build, on
# the file system a store is really kept on, not in a memory file system.
TMPDIR="$build/temporary" LIKE_BUTTON_EVERY_TEST_REQUIRED=1 \
    LIKE_BUTTON_HOST_EXECUTABLE="$package/like-button-host" \
    npm --workspace=BrowserExtensionTests test

LIKE_BUTTON_EVERY_TEST_REQUIRED=1 npm --workspace=PageTests test
