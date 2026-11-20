# Runs, on a Windows machine, every suite that runs there: the core's and the host's
# tests, with the Swift toolchain installed for the person signed in.
#
# LIKE_BUTTON_BUILD_DIRECTORY   where builds are kept between runs; .build-windows here by default
$ErrorActionPreference = 'Stop'

$repository = Split-Path -Parent $PSScriptRoot
$build = if ($env:LIKE_BUTTON_BUILD_DIRECTORY) { $env:LIKE_BUTTON_BUILD_DIRECTORY } else { Join-Path $repository '.build-windows' }

# A toolchain installed after the calling program started is not in its environment,
# so what the toolchain needs is read as the account records it now.
$env:Path = [Environment]::GetEnvironmentVariable('Path', 'Machine') + ';' + [Environment]::GetEnvironmentVariable('Path', 'User')
foreach ($name in 'SDKROOT', 'DEVELOPER_DIR') {
    $value = [Environment]::GetEnvironmentVariable($name, 'User')
    if (-not $value) { $value = [Environment]::GetEnvironmentVariable($name, 'Machine') }
    if ($value) { Set-Item -Path "Env:$name" -Value $value }
}

Set-Location -LiteralPath $repository
swift test --scratch-path (Join-Path $build 'swift')
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
swift build --configuration release --product like-button-host --static-swift-stdlib --scratch-path (Join-Path $build 'swift')
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
