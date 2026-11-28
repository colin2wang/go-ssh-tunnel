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

# Ensure bun is used for the frontend build (frontend deps installed via bun)
if (-not (Get-Command bun -ErrorAction SilentlyContinue)) {
    Write-Host "bun not found! Install it first: https://bun.sh" -ForegroundColor Red
    exit 1
}

# Ensure the Wails v3 CLI is available
if (-not (Get-Command wails3 -ErrorAction SilentlyContinue)) {
    Write-Host "wails3 not found! Install it first: go install github.com/wailsapp/wails/v3/cmd/wails3@v3.1.0" -ForegroundColor Red
    exit 1
}

# Ensure go-winres is available (embeds icon + manifest + version info into a single syso)
if (-not (Get-Command go-winres -ErrorAction SilentlyContinue)) {
    Write-Host "go-winres not found! Install it first: go install github.com/tc-hib/go-winres@latest" -ForegroundColor Red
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

bun install --cwd frontend
if ($LASTEXITCODE -ne 0) {
    Write-Host "Frontend install failed!" -ForegroundColor Red
    exit 1
}

Push-Location frontend
bun run build
$frontendBuildExit = $LASTEXITCODE
Pop-Location
if ($frontendBuildExit -ne 0) {
    Write-Host "Frontend build failed!" -ForegroundColor Red
    exit 1
}

# Generate a single syso with icon + manifest + version info (png -> ico -> syso).
# go-winres embeds everything in one .rsrc section; adding a second syso would
# fail linking with "too many .rsrc sections".
# The icon MUST be resource ID 3: Wails v3 loads the window icon with
# LoadIconWithResourceID(instance, 3) ("App icon ID is 3" in wails source).
New-Item -ItemType Directory -Path build\darwin, build\windows -Force | Out-Null
wails3 generate icons -input build/appicon.png -windowsfilename build/windows/icon.ico
if ($LASTEXITCODE -ne 0) {
    Write-Host "Icon generation failed!" -ForegroundColor Red
    exit 1
}
$winres = @{
    "RT_GROUP_ICON" = @{
        "#3"  = @{ "0409" = "build/windows/icon.ico" }
    }
    "RT_MANIFEST"   = @{
        "#1"  = @{
            "0409" = @{
                # structured manifest (winres generates the XML); a raw file path
                # string embeds bytes the Windows loader rejects with a SxS error
                "identity"              = @{ "name" = "com.ssh-tunnel.app"; "version" = "$Version.0" }
                "minimum-os"            = "win7"
                "execution-level"       = "as invoker"
                "dpi-awareness"         = "per monitor v2"
                "use-common-controls-v6" = $true
            }
        }
    }
    "RT_VERSION"    = @{
        "#1"  = @{
            "0409" = @{
                "fixed" = @{ "file_version" = "$Version.0"; "product_version" = "$Version.0" }
                "info"  = @{
                    "0409" = @{
                        "FileDescription"  = "SSH Tunnel Manager"
                        "FileVersion"      = $Version
                        "ProductName"      = "ssh-tunnel"
                        "ProductVersion"   = $Version
                        "OriginalFilename" = "ssh-tunnel.exe"
                        "LegalCopyright"   = "Copyright (c) 2026"
                    }
                }
            }
        }
    }
} | ConvertTo-Json -Depth 6
# winres.json is written to the repo root: resource paths resolve relative to its directory
# Write WITHOUT BOM: Windows PowerShell's utf8 encoding adds one, which breaks go-winres' JSON parser
[System.IO.File]::WriteAllText("$PWD\winres.json", $winres, (New-Object System.Text.UTF8Encoding($false)))
go-winres make --in winres.json --arch amd64 --out rsrc
if ($LASTEXITCODE -ne 0) {
    Write-Host "Syso generation failed!" -ForegroundColor Red
    exit 1
}

go build -trimpath -ldflags $ldflags -o "$DeployDir\ssh-tunnel.exe" .
if ($LASTEXITCODE -ne 0) {
    Write-Host "Build failed!" -ForegroundColor Red
    exit 1
}

# Remove generated syso and temp winres.json (kept out of the tree after build)
Remove-Item rsrc_windows_amd64.syso -ErrorAction SilentlyContinue
Remove-Item winres.json -ErrorAction SilentlyContinue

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
