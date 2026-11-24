param(
    [string]$Version = "1.1.1",
    [string]$DeployDir = "build\bin"
)

$ErrorActionPreference = "Stop"

# Ensure GOPATH/bin is in PATH (for go-winres and other Go tools)
$gopathBin = "$env:GOPATH\bin"
if (-not $gopathBin -or $gopathBin -eq "\bin") { $gopathBin = "$env:USERPROFILE\go\bin" }
if ($env:PATH -notlike "*$gopathBin*") {
    $env:PATH = "$gopathBin;$env:PATH"
}

# Ensure pnpm is used for the frontend build (frontend deps installed via pnpm)
if (-not (Get-Command pnpm -ErrorAction SilentlyContinue)) {
    Write-Host "pnpm not found! Install it first: npm install -g pnpm" -ForegroundColor Red
    exit 1
}

# Ensure the Wails v3 CLI is available
if (-not (Get-Command wails3 -ErrorAction SilentlyContinue)) {
    Write-Host "wails3 not found! Install it first: go install github.com/wailsapp/wails/v3/cmd/wails3@v3.1.0" -ForegroundColor Red
    exit 1
}

Write-Host "=== SSH Tunnel Builder ===" -ForegroundColor Cyan
Write-Host ""

# 1. Create directories
Write-Host "[1/3] Creating directories..." -ForegroundColor Yellow
if (-not (Test-Path $DeployDir)) {
    New-Item -ItemType Directory -Path $DeployDir -Force | Out-Null
    Write-Host "  Created: $DeployDir"
}

# 2. Build frontend + binary with Wails v3 (output stays in build\bin)
Write-Host "[2/3] Building with wails3..." -ForegroundColor Yellow
$timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
$ldflags = "-s -w -H windowsgui -X 'main.version=$Version' -X 'main.buildTime=$timestamp'"

wails3 generate bindings
if ($LASTEXITCODE -ne 0) {
    Write-Host "Generate bindings failed!" -ForegroundColor Red
    exit 1
}

pnpm --dir frontend install
if ($LASTEXITCODE -ne 0) {
    Write-Host "Frontend install failed!" -ForegroundColor Red
    exit 1
}

pnpm --dir frontend run build
if ($LASTEXITCODE -ne 0) {
    Write-Host "Frontend build failed!" -ForegroundColor Red
    exit 1
}

# Generate Windows exe icon from build/appicon.png (png -> ico -> syso)
# (build/darwin must exist or the icons step exits 1 while building the mac icns)
New-Item -ItemType Directory -Path build\darwin, build\windows -Force | Out-Null
wails3 generate icons -input build/appicon.png -windowsfilename build/windows/icon.ico
if ($LASTEXITCODE -ne 0) {
    Write-Host "Icon generation failed!" -ForegroundColor Red
    exit 1
}
wails3 generate syso -arch amd64 -icon build/windows/icon.ico -manifest build/windows/wails.exe.manifest -out wails_windows_amd64.syso
if ($LASTEXITCODE -ne 0) {
    Write-Host "Syso generation failed!" -ForegroundColor Red
    exit 1
}

go build -trimpath -ldflags $ldflags -o "$DeployDir\ssh-tunnel.exe" .
if ($LASTEXITCODE -ne 0) {
    Write-Host "Build failed!" -ForegroundColor Red
    exit 1
}

# Remove generated syso (gitignored, kept out of the tree after build)
Remove-Item wails_windows_amd64.syso -ErrorAction SilentlyContinue

# 3. Create config files next to the binary
Write-Host "[3/3] Creating config files..." -ForegroundColor Yellow

# Copy config.yaml: use existing if present, otherwise use main config
if (Test-Path "$DeployDir\config.yaml") {
    Write-Host "  Skipped: config.yaml (already exists)"
} elseif (Test-Path "configs\config.yaml") {
    Copy-Item "configs\config.yaml" "$DeployDir\config.yaml" -Force
    Write-Host "  Created: config.yaml (from configs/config.yaml)"
} else {
    Copy-Item "configs\config-example.yaml" "$DeployDir\config.yaml" -Force
    Write-Host "  Created: config.yaml (from example)"
}

# Create password.txt placeholder (only if not exists)
if (-not (Test-Path "$DeployDir\password.txt")) {
    "# Put your SSH password here (plain text)" | Out-File -FilePath "$DeployDir\password.txt" -Encoding ascii -Force
    Write-Host "  Created: password.txt (placeholder)"
} else {
    Write-Host "  Skipped: password.txt (already exists)"
}

# Summary
Write-Host ""
Write-Host "Build complete!" -ForegroundColor Green
Write-Host ""

$size = (Get-Item "$DeployDir\ssh-tunnel.exe").Length / 1MB
Write-Host "Deploy package: $DeployDir\" -ForegroundColor Cyan
Write-Host "  ssh-tunnel.exe  ($([math]::Round($size, 1)) MB)"
Write-Host "  config.yaml"
Write-Host "  password.txt (edit this!)"
Write-Host ""
Write-Host "Next steps:" -ForegroundColor Yellow
Write-Host "  1. Edit $DeployDir\password.txt with your SSH password"
Write-Host "  2. Edit $DeployDir\config.yaml if needed"
Write-Host "  3. Run $DeployDir\ssh-tunnel.exe"
