# Builds the iTunes bridge, then the Flutter Windows app with the bridge bundled in.
#   .\build.ps1            release build; prints where music_sync.exe is
#   .\build.ps1 -Run       debug build, then start the app
#   .\build.ps1 -Test      run the unit tests only
param([switch]$Run, [switch]$Test)
$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot

if (-not $Test) {
  Write-Host "== Building itunes-bridge" -ForegroundColor Cyan
  dotnet publish "$root\itunes-bridge\ItunesBridge.csproj" -c Release -r win-x64 --self-contained false `
    -p:PublishSingleFile=true -o "$root\itunes-bridge\publish" -nologo -v q
  if ($LASTEXITCODE -ne 0) { throw "Bridge build failed" }
}

# The C++ toolchain fails ("No CMAKE_CXX_COMPILER could be found") when the
# project sits in a long path, because its build paths pass Windows' 260-character
# limit, and it sees through junctions and subst drives. So when the path is
# long, mirror the sources to a short folder and build there.
$buildRoot = $root
if ($root.Length -gt 80) {
  $buildRoot = Join-Path $env:USERPROFILE 'MusicSyncBuild'
  Write-Host "== Mirroring sources to $buildRoot (project path is too long for the C++ tools)" -ForegroundColor DarkGray
  robocopy "$root\desktop" "$buildRoot\desktop" /MIR /XD build .dart_tool ephemeral /NFL /NDL /NJH /NJS /NP | Out-Null
  if ($LASTEXITCODE -ge 8) { throw "Copying sources failed (robocopy $LASTEXITCODE)" }
  robocopy "$root\itunes-bridge\publish" "$buildRoot\itunes-bridge\publish" /MIR /NFL /NDL /NJH /NJS /NP | Out-Null
  if ($LASTEXITCODE -ge 8) { throw "Copying the bridge failed (robocopy $LASTEXITCODE)" }
}

Push-Location "$buildRoot\desktop"
$ErrorActionPreference = 'Continue'   # flutter writes progress to stderr
try {
  if ($Test) {
    Write-Host "== Running tests" -ForegroundColor Cyan
    flutter test
    if ($LASTEXITCODE -ne 0) { throw "Tests failed" }
  } elseif ($Run) {
    Write-Host "== Running app (debug)" -ForegroundColor Cyan
    flutter run -d windows
  } else {
    Write-Host "== Building app (release)" -ForegroundColor Cyan
    flutter build windows --release
    if ($LASTEXITCODE -ne 0) { throw "App build failed" }
    Write-Host "Built: $buildRoot\desktop\build\windows\x64\runner\Release\music_sync.exe" -ForegroundColor Green
  }
} finally { Pop-Location }
