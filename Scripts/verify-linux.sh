#!/bin/sh
# Runs, on a Linux machine, every suite that runs there: the core's and the host's
# tests, then the browser extension's tests with a real Chromium talking to the host.
#
# The Swift suites and the host's release build run in the official Swift image, so
# the machine needs no Swift of its own, only a container tool. The host is built
# with the Swift runtime linked in, as it is given to people, and then runs on the
# machine itself, where the browser starts it.
#
# LIKE_BUTTON_BUILD_DIRECTORY   where builds are kept between runs; .build-linux here by default
# LIKE_BUTTON_CONTAINER_TOOL    podman by default; docker serves as well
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

# The extension's tests keep their stores and browser profiles beside the build, on
# the file system a store is really kept on, not in a memory file system. The checkout
# is left as it was found: the packages the tests need are removed again unless they
# were already there.
cd "$repository/BrowserExtensionTests"
if [ ! -d node_modules ]; then
    trap 'rm -rf "$repository/BrowserExtensionTests/node_modules"' EXIT
    npm ci --no-audit --no-fund
fi
TMPDIR="$build/temporary" LIKE_BUTTON_HOST_EXECUTABLE="$build/swift/release/like-button-host" node --test
