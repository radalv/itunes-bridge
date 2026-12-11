# Builds the Classipod fork (the phone app) as an APK.
#   .\build-phone.ps1            release APK; prints where it is
#   .\build-phone.ps1 -Install   also installs it on the phone plugged in over USB
#   .\build-phone.ps1 -Test      runs the sync unit tests only
#   .\build-phone.ps1 -Get       mirrors sources and runs pub get only
param([switch]$Install, [switch]$Test, [switch]$Get)
$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
if (-not $env:JAVA_HOME) { $env:JAVA_HOME = "$env:USERPROFILE\Android\jdk17" }
if (-not $env:ANDROID_HOME) { $env:ANDROID_HOME = "$env:USERPROFILE\Android\Sdk" }
$flutterBin = if ($env:FLUTTER_ROOT) { "$env:FLUTTER_ROOT\bin" } else { "$env:USERPROFILE\flutter\bin" }
if (($env:Path -split ';') -notcontains $flutterBin) { $env:Path = "$flutterBin;$env:Path" }

# Gradle and the NDK break in long paths, so build from a short mirror.
$app = "$root\classipod"
if ($root.Length -gt 80) {
  $app = Join-Path $env:USERPROFILE 'MusicSyncBuild\classipod'
  Write-Host "== Mirroring sources to $app" -ForegroundColor DarkGray
  robocopy "$root\classipod" $app /MIR /XD build .dart_tool .git ios macos linux windows web fastlane /NFL /NDL /NJH /NJS /NP | Out-Null
  if ($LASTEXITCODE -ge 8) { throw "Copying sources failed (robocopy $LASTEXITCODE)" }
}

Push-Location $app
$ErrorActionPreference = 'Continue'   # flutter writes progress to stderr
try {
  flutter pub get --suppress-analytics
  if ($LASTEXITCODE -ne 0) { throw "pub get failed" }
  if ($Get) { return }
  if ($Test) {
    flutter test --no-pub test/unit_tests/sync
    if ($LASTEXITCODE -ne 0) { throw "Tests failed" }
    return
  }
  flutter build apk --release --flavor production --target-platform android-arm64,android-arm
  if ($LASTEXITCODE -ne 0) { throw "APK build failed" }
  $apk = "$app\build\app\outputs\flutter-apk\app-production-release.apk"
  Write-Host "Built: $apk" -ForegroundColor Green
  if ($Install) {
    adb install -r $apk
    if ($LASTEXITCODE -ne 0) { throw "Install failed" }
  }
} finally { Pop-Location }
