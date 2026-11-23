#!/bin/sh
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

"$container" run --rm --volume "$repository":/source --workdir /source --volume "$build/swift":/build "$image" sh -c '
    set -eu
    swift test --scratch-path /build
    swift build --configuration release --product like-button-host --static-swift-stdlib --scratch-path /build
'

# The checkout is left as it was found: the packages the tests need are removed again
# unless they were already there.
removes_extension_packages=false
removes_page_packages=false
remove_installed_packages() {
    if "$removes_extension_packages"; then rm -rf "$repository/BrowserExtensionTests/node_modules"; fi
    if "$removes_page_packages"; then rm -rf "$repository/PageTests/node_modules"; fi
}
trap remove_installed_packages EXIT

# The extension's tests keep their stores and browser profiles beside the build, on
# the file system a store is really kept on, not in a memory file system.
cd "$repository/BrowserExtensionTests"
if [ ! -d node_modules ]; then
    removes_extension_packages=true
    npm ci --no-audit --no-fund
fi
TMPDIR="$build/temporary" LIKE_BUTTON_EVERY_TEST_REQUIRED=1 \
    LIKE_BUTTON_HOST_EXECUTABLE="$build/swift/release/like-button-host" node --test

cd "$repository/PageTests"
if [ ! -d node_modules ]; then
    removes_page_packages=true
    npm ci --no-audit --no-fund
fi
LIKE_BUTTON_EVERY_TEST_REQUIRED=1 node --test
