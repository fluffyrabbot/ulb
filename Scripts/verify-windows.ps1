# Runs, on a Windows machine, every suite that runs there: the core's and the host's
# tests, then the browser extension's tests with a real Chromium talking to the host,
# then the page's tests in Chromium and WebKit.
# The machine needs the Swift toolchain installed for the person signed in, and Node.
#
# Every test is required (LIKE_BUTTON_EVERY_TEST_REQUIRED): a machine with no host built
# or with a browser missing from Playwright's cache fails here, where a run by hand
# passes such tests over.
#
# The host is built for release against the Swift runtime's libraries, which the
# toolchain installs: the Windows toolchain has no static form of the networking
# library's own dependencies, so the runtime cannot be linked in as it is on Linux.
#
# LIKE_BUTTON_BUILD_DIRECTORY   where builds are kept between runs; .build-windows here by default
$ErrorActionPreference = 'Stop'

$repository = Split-Path -Parent $PSScriptRoot
$build = if ($env:LIKE_BUTTON_BUILD_DIRECTORY) { $env:LIKE_BUTTON_BUILD_DIRECTORY } else { Join-Path $repository '.build-windows' }
$scratch = Join-Path $build 'swift'
$extensionTests = Join-Path $repository 'BrowserExtensionTests'
$pageTests = Join-Path $repository 'PageTests'

# A toolchain installed after the calling program started is not in its environment,
# so what the toolchain needs is read as the account records it now.
$env:Path = [Environment]::GetEnvironmentVariable('Path', 'Machine') + ';' + [Environment]::GetEnvironmentVariable('Path', 'User')
foreach ($name in 'SDKROOT', 'DEVELOPER_DIR') {
    $value = [Environment]::GetEnvironmentVariable($name, 'User')
    if (-not $value) { $value = [Environment]::GetEnvironmentVariable($name, 'Machine') }
    if ($value) { Set-Item -Path "Env:$name" -Value $value }
}

# The checkout is left as it was found. The package manager writes the description of
# the core's resources into the directory it is run from, and the extension's and the
# page's tests need their packages; all are removed again unless they were already there.
$resourceDescription = Join-Path $repository 'Info.plist'
$packages = Join-Path $extensionTests 'node_modules'
$pagePackages = Join-Path $pageTests 'node_modules'
$hadResourceDescription = Test-Path -LiteralPath $resourceDescription
$hadPackages = Test-Path -LiteralPath $packages
$hadPagePackages = Test-Path -LiteralPath $pagePackages

$status = 1
try {
    # One pass through the steps, left at the first that fails.
    do {
        Set-Location -LiteralPath $repository
        swift test --scratch-path $scratch
        $status = $LASTEXITCODE
        if ($status -ne 0) { break }
        swift build --configuration release --product like-button-host --scratch-path $scratch
        $status = $LASTEXITCODE
        if ($status -ne 0) { break }
        $products = swift build --configuration release --scratch-path $scratch --show-bin-path
        $status = $LASTEXITCODE
        if ($status -ne 0) { break }

        Set-Location -LiteralPath $extensionTests
        if (-not $hadPackages) {
            npm ci --no-audit --no-fund
            $status = $LASTEXITCODE
            if ($status -ne 0) { break }
        }
        # A browser on Windows finds the host through a registry key of the person signed
        # in, which every test file sets for itself, so the files run one at a time.
        $env:LIKE_BUTTON_HOST_EXECUTABLE = Join-Path $products 'like-button-host.exe'
        $env:LIKE_BUTTON_EVERY_TEST_REQUIRED = '1'
        node --test --test-concurrency=1
        $status = $LASTEXITCODE
        if ($status -ne 0) { break }

        Set-Location -LiteralPath $pageTests
        if (-not $hadPagePackages) {
            npm ci --no-audit --no-fund
            $status = $LASTEXITCODE
            if ($status -ne 0) { break }
        }
        node --test
        $status = $LASTEXITCODE
    } while ($false)
} finally {
    Set-Location -LiteralPath $repository
    if (-not $hadPackages -and (Test-Path -LiteralPath $packages)) { Remove-Item -LiteralPath $packages -Recurse -Force }
    if (-not $hadPagePackages -and (Test-Path -LiteralPath $pagePackages)) { Remove-Item -LiteralPath $pagePackages -Recurse -Force }
    if (-not $hadResourceDescription -and (Test-Path -LiteralPath $resourceDescription)) { Remove-Item -LiteralPath $resourceDescription -Force }
}
exit $status
