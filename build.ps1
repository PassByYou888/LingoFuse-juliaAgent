param(
    [switch]$Clean,
    [string]$JuliaPath,
    [string]$BinaryDir
)

$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
$tempDir = Join-Path $root 'temp'

if ($Clean -and (Test-Path -LiteralPath $tempDir)) {
    Get-ChildItem -LiteralPath $tempDir -Force -ErrorAction SilentlyContinue | ForEach-Object {
        Remove-Item -LiteralPath $_.FullName -Recurse -Force -ErrorAction SilentlyContinue
    }
}
New-Item -ItemType Directory -Force -Path $tempDir | Out-Null

function Resolve-Julia {
    $candidates = @()
    if ($JuliaPath) { $candidates += $JuliaPath }
    if ($env:LF_JULIA) { $candidates += $env:LF_JULIA }
    $cmd = Get-Command julia.exe -ErrorAction SilentlyContinue
    if ($cmd) { $candidates += $cmd.Source }
    $patterns = @(
        (Join-Path $env:LOCALAPPDATA 'Programs\Julia-*\bin\julia.exe'),
        (Join-Path $env:ProgramFiles 'Julia-*\bin\julia.exe')
    )
    foreach ($pattern in $patterns) {
        $candidates += @(Get-ChildItem -Path $pattern -ErrorAction SilentlyContinue |
            Sort-Object FullName -Descending | ForEach-Object { $_.FullName })
    }
    foreach ($item in ($candidates | Select-Object -Unique)) {
        if ($item -and (Test-Path -LiteralPath $item)) { return (Resolve-Path -LiteralPath $item).Path }
    }
    throw 'julia.exe not found; set LF_JULIA or install Julia 1.10+'
}

function Resolve-BinaryDir {
    $candidates = @()
    if ($BinaryDir) { $candidates += $BinaryDir }
    if ($env:LF_BINARY) { $candidates += $env:LF_BINARY }
    foreach ($entry in ($env:PATH -split ';')) {
        if ($entry -and (Test-Path -LiteralPath (Join-Path $entry 'LingoFuse64.dll'))) {
            $candidates += $entry
        }
    }
    foreach ($dir in $candidates) {
        if ($dir -and (Test-Path -LiteralPath (Join-Path $dir 'LingoFuse64.dll'))) {
            return (Resolve-Path -LiteralPath $dir).Path
        }
    }
    throw 'LingoFuse64.dll not found; add it to PATH or set LF_BINARY'
}

$julia = Resolve-Julia
$binaryDir = Resolve-BinaryDir
$shim = Join-Path $root 'c_ext\real\lf_shim_real.dll'
if (-not (Test-Path -LiteralPath $shim)) {
    throw 'c_ext/real/lf_shim_real.dll is missing; rebuild the shim or restore the tracked DLL'
}
$env:PATH = "$binaryDir;$env:PATH"

Push-Location $root
try {
    & $julia '--project=.' '--startup-file=no' '-e' 'using Pkg; Pkg.instantiate(); using ZAgentHub; println("ZAgentHub package loaded.")'
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
    & $julia '--project=.' '--startup-file=no' 'src/z_agenthub_probe.jl' '--help'
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
} finally {
    Pop-Location
}

Write-Host 'Build complete.'
exit 0