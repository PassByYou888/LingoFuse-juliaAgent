param(
    [switch]$SkipBuild,
    [switch]$Clean,
    [string]$JuliaPath,
    [string]$BinaryDir
)

$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot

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

if (-not $SkipBuild) {
    & (Join-Path $root 'build.ps1') -Clean:$Clean -JuliaPath $JuliaPath -BinaryDir $BinaryDir
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
}

$julia = Resolve-Julia
$binaryDir = Resolve-BinaryDir
$env:PATH = "$binaryDir;$env:PATH"

Push-Location $root
try {
    & $julia '--project=.' '--startup-file=no' '--threads=2' 'test/runtests.jl'
    if ($LASTEXITCODE -ne 0) {
        Write-Error 'Julia client self test failed'
        exit $LASTEXITCODE
    }
} finally {
    Pop-Location
}

Write-Host 'Julia client self test passed.'
exit 0