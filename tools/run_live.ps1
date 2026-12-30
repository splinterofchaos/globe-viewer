# Runs a copy of the app from a temporary folder, so that the build can
# replace the app's own file while the copy runs (Windows keeps the file
# of a running program locked). `zig build run-live` runs this.
#
# The app keeps settings.json beside its executable: the copy is given the
# app's, and what it leaves is brought back. The assets are found from the
# app's own folder, which is made the copy's working directory.
param(
    [Parameter(Mandatory = $true)][string]$Exe,
    [Parameter(ValueFromRemainingArguments = $true)][string[]]$Rest
)
$ErrorActionPreference = 'Stop'
$home_dir = Split-Path -Parent $Exe
$settings = Join-Path $home_dir 'settings.json'
$live = Join-Path ([System.IO.Path]::GetTempPath()) ('globe-live-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $live | Out-Null
$status = 1
try {
    $copy = Join-Path $live (Split-Path -Leaf $Exe)
    Copy-Item -LiteralPath $Exe -Destination $copy
    if (Test-Path -LiteralPath $settings) { Copy-Item -LiteralPath $settings -Destination $live }
    $start = @{ FilePath = $copy; Wait = $true; PassThru = $true; NoNewWindow = $true; WorkingDirectory = $home_dir }
    if ($Rest) { $start.ArgumentList = $Rest }
    $status = (Start-Process @start).ExitCode
    $left = Join-Path $live 'settings.json'
    if (Test-Path -LiteralPath $left) { Copy-Item -LiteralPath $left -Destination $settings -Force }
} finally {
    Remove-Item -LiteralPath $live -Recurse -Force -ErrorAction SilentlyContinue
}
exit $status
