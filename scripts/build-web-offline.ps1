# Builds the web app for OFFLINE hosting (e.g. IIS) from a SINGLE unified branch
# supporting all store designs: nyx, ramen-ibuki, ikoka, and a1-shabu.
#
# Output: build/web/  -- deploy this WHOLE folder.
#
# Usage:
#   powershell -ExecutionPolicy Bypass -File scripts/build-web-offline.ps1 -Client nyx
#   powershell -ExecutionPolicy Bypass -File scripts/build-web-offline.ps1 -Client ramen-ibuki
#   powershell -ExecutionPolicy Bypass -File scripts/build-web-offline.ps1 -Client ikoka
#   powershell -ExecutionPolicy Bypass -File scripts/build-web-offline.ps1 -Client a1-shabu
#
# How per-store config & branding work:
#   1. Resolves the store design (nyx | ramen-ibuki | ikoka | a1-shabu) from -Client.
#   2. Picks up .env.<client> (.env.nyx, .env.ramen-ibuki, .env.ikoka) if present
#      (falling back to .env), syncs it to .env, and compiles it into main.dart.js.
#   3. Injects --dart-define=CLIENT_ID=<brand> and --dart-define=BRAND=<brand> so
#      BrandConfig.current selects the right background, logo, menu hero, texts,
#      and PIN login styling at compile time.
#   4. Stamps build/web/index.html (splash logo, <title>, cache-bust ?v=...) and
#      build/web/manifest.json without dirtying web/index.html in Git.

param(
    # Store design to build: nyx | ramen-ibuki | ikoka | a1-shabu (vikings aliases to nyx).
    [string]$Client = "nyx",

    # Optional explicit env file path (defaults to .env.<client>, then .env).
    [string]$EnvFile = ""
)

$ErrorActionPreference = "Stop"
Set-Location (Join-Path $PSScriptRoot "..")

# --- 1. Resolve Brand Metadata ---
$normalized = $Client.Trim().ToLower() -replace '_', '-'
if ($normalized -match 'ramen|ibuki') {
    $BrandKey = "ramen-ibuki"
    $Brand = @{
        DisplayName    = "Ramen Ibuki"
        SplashLogo     = "assets/assets/images/ramen_ibuki_logo.jpg"
        RequiredAssets = @(
            "assets/images/ramen_ibuki.jpg",
            "assets/images/ramen_ibuki_logo.jpg",
            "assets/images/ramen_ibuki_menubg.jpg"
        )
    }
} elseif ($normalized -match 'ikoka') {
    $BrandKey = "ikoka"
    $Brand = @{
        DisplayName    = "IKOKA"
        SplashLogo     = "assets/assets/images/ikoka_logo.png"
        RequiredAssets = @(
            "assets/images/welcome_ikoka.png",
            "assets/images/ikoka_logo.png",
            "assets/images/ikoka_header.png"
        )
    }
} elseif ($normalized -match 'shabu' -or $normalized -eq 'a1') {
    $BrandKey = "a1-shabu"
    $Brand = @{
        DisplayName    = "A1 Shabu Shabu"
        SplashLogo     = "assets/assets/images/a1_shabu_logo.png"
        RequiredAssets = @(
            "assets/images/a1_shabu.jpg",
            "assets/images/a1_shabu_logo.png",
            "assets/images/a1_shabu_menubg.jpg"
        )
    }
} else {
    $BrandKey = "nyx"
    $Brand = @{
        DisplayName    = "Nyx"
        SplashLogo     = "assets/assets/images/nyx_logo.jpg"
        RequiredAssets = @(
            "assets/images/nyx.jpg",
            "assets/images/nyx_logo.jpg",
            "assets/images/menubg_v3.jpeg"
        )
    }
}

$BuildId = "$BrandKey-$(Get-Date -Format yyyyMMddHHmmss)"

# --- 2. Resolve Per-Store .env File ---
$problems = @()
if ($EnvFile -ne "") {
    $ResolvedEnvFile = $EnvFile
    if (-not (Test-Path $ResolvedEnvFile)) {
        $problems += "Specified -EnvFile '$ResolvedEnvFile' does not exist."
    }
} elseif (Test-Path ".env.$BrandKey") {
    $ResolvedEnvFile = ".env.$BrandKey"
} elseif (Test-Path ".env") {
    $ResolvedEnvFile = ".env"
    Write-Warning "'.env.$BrandKey' not found; falling back to '.env'."
} else {
    $ResolvedEnvFile = ".env.$BrandKey"
    $problems += "Missing env file: create '.env.$BrandKey' (or '.env')."
}

Write-Host "Store Brand : $($Brand.DisplayName) ($BrandKey)" -ForegroundColor Cyan
Write-Host "Env File    : $ResolvedEnvFile" -ForegroundColor Cyan
Write-Host "Build ID    : $BuildId" -ForegroundColor Cyan

# --- 3. Preflight Asset Checks ---
foreach ($asset in $Brand.RequiredAssets) {
    if (-not (Test-Path $asset)) {
        $problems += "Missing required asset for $($Brand.DisplayName): $asset"
    }
}

if ($problems.Count) {
    $problems | ForEach-Object { Write-Host "  X $_" -ForegroundColor Red }
    Write-Error "Preflight failed -- fix the items above before building."
    exit 1
}

# Sync active store env to .env so pubspec's bundled .env asset matches
if ($ResolvedEnvFile -ne ".env") {
    Copy-Item -Path $ResolvedEnvFile -Destination ".env" -Force
}

Write-Host "Preflight OK." -ForegroundColor Green

# --- 4. Clean & Build Web ---
Write-Host "Cleaning..." -ForegroundColor Cyan
flutter clean | Out-Null
flutter pub get | Out-Null

Write-Host "Building web for $($Brand.DisplayName) (offline CanvasKit, compiled-in config, no service worker)..." -ForegroundColor Cyan
flutter build web --release --no-web-resources-cdn --dart-define-from-file=$ResolvedEnvFile --pwa-strategy=none --dart-define=CLIENT_ID=$BrandKey --dart-define=BRAND=$BrandKey
if ($LASTEXITCODE -ne 0) { Write-Error "flutter build failed."; exit 1 }

# --- 5. Stamp build/web/index.html, manifest.json, and flutter_bootstrap.js ---
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)

$indexPath = (Resolve-Path "build/web/index.html").Path
$indexContent = [System.IO.File]::ReadAllText($indexPath, $utf8NoBom)
$indexContent = $indexContent -replace '__BUILD_ID__', $BuildId
$indexContent = $indexContent -replace 'class="splash-logo"\s+src="[^"]+"', "class=`"splash-logo`" src=`"$($Brand.SplashLogo)`""
$indexContent = $indexContent -replace '<title>[^<]+</title>', "<title>$($Brand.DisplayName)</title>"
$indexContent = $indexContent -replace 'name="apple-mobile-web-app-title"\s+content="[^"]+"', "name=`"apple-mobile-web-app-title`" content=`"$($Brand.DisplayName)`""
[System.IO.File]::WriteAllText($indexPath, $indexContent, $utf8NoBom)

$manifestPath = "build/web/manifest.json"
if (Test-Path $manifestPath) {
    $resolvedManifest = (Resolve-Path $manifestPath).Path
    $m = [System.IO.File]::ReadAllText($resolvedManifest, $utf8NoBom) | ConvertFrom-Json
    $m.name = $Brand.DisplayName
    $m.short_name = $Brand.DisplayName
    [System.IO.File]::WriteAllText($resolvedManifest, ($m | ConvertTo-Json -Depth 5), $utf8NoBom)
}

$bootstrapPath = (Resolve-Path "build/web/flutter_bootstrap.js").Path
$bootstrapContent = [System.IO.File]::ReadAllText($bootstrapPath, $utf8NoBom) -replace '"main\.dart\.js"', "`"main.dart.js?v=$BuildId`""
[System.IO.File]::WriteAllText($bootstrapPath, $bootstrapContent, $utf8NoBom)

$versionPath = "build/web/version.json"
if (Test-Path $versionPath) {
    $resolvedVersionPath = (Resolve-Path $versionPath).Path
    $v = [System.IO.File]::ReadAllText($resolvedVersionPath, $utf8NoBom) | ConvertFrom-Json
    $v | Add-Member -NotePropertyName client -NotePropertyValue $BrandKey -Force
    $v | Add-Member -NotePropertyName brand -NotePropertyValue $Brand.DisplayName -Force
    $v | Add-Member -NotePropertyName build_id -NotePropertyValue $BuildId -Force
    [System.IO.File]::WriteAllText($resolvedVersionPath, ($v | ConvertTo-Json), $utf8NoBom)
}

# --- 6. Verify Offline Build Integrity ---
$bootstrap = "build/web/flutter_bootstrap.js"
$hasLocalFlag = Select-String -Path $bootstrap -Pattern 'useLocalCanvasKit":true' -Quiet
$hasCanvasKit = (Test-Path "build/web/canvaskit/canvaskit.js") -and
                (Test-Path "build/web/canvaskit/canvaskit.wasm") -and
                (Test-Path "build/web/canvaskit/chromium/canvaskit.wasm") -and
                (Test-Path "build/web/canvaskit/webparagraph/canvaskit.wasm")
$hasWebConfig = Test-Path "build/web/web.config"

if (-not $hasLocalFlag) {
    Write-Error "useLocalCanvasKit flag MISSING from $bootstrap -- build would use the gstatic CDN. Aborting."
    exit 1
}
if (-not (Select-String -Path "build/web/index.html" -Pattern "flutter_bootstrap.js\?v=$BuildId" -Quiet)) {
    Write-Error "index.html cache-bust stamp missing. Aborting."
    exit 1
}
if (-not (Select-String -Path "build/web/index.html" -Pattern ([regex]::Escape($Brand.SplashLogo)) -Quiet)) {
    Write-Error "index.html splash logo was not stamped with $($Brand.SplashLogo). Aborting."
    exit 1
}
if (-not (Select-String -Path $bootstrap -Pattern "main.dart.js\?v=$BuildId" -Quiet)) {
    Write-Error "main.dart.js cache-bust stamp missing from $bootstrap. Aborting."
    exit 1
}
if ($hasWebConfig -and -not (Select-String -Path "build/web/web.config" -Pattern 'Cache-Control' -Quiet)) {
    Write-Error "web.config has no Cache-Control headers -- stores would share stale caches. Aborting."
    exit 1
}
if (-not $hasCanvasKit) {
    Write-Error "CanvasKit files missing from build/web/canvaskit/. Aborting."
    exit 1
}

Write-Host "OK: Built $($Brand.DisplayName) ($BrandKey) with local CanvasKit + stamped splash." -ForegroundColor Green
if ($hasWebConfig) { Write-Host "OK: web.config present (IIS MIME types + SPA routing)." -ForegroundColor Green }
else { Write-Warning "web.config not found in build output -- IIS will 404 on .wasm." }

Write-Host ""
Write-Host "Deploy the ENTIRE build/web/ folder to IIS (incl. canvaskit/ and web.config)." -ForegroundColor Green
