# push-to-github.ps1 — 在本机有 git/gh 时一键建仓并发布 Release
#
# 用法（PowerShell）：
#   winget install --id Git.Git -e
#   winget install --id GitHub.cli -e
#   gh auth login
#   .\scripts\push-to-github.ps1 -Repo ZJTKit -Tag v1.1.0
#
param(
    [string]$Repo = "ZJTKit",
    [string]$Tag  = "v1.1.0",
    [ValidateSet("public", "private")][string]$Visibility = "public",
    [string]$Owner = ""
)

$ErrorActionPreference = "Stop"
Set-Location (Split-Path $PSScriptRoot -Parent)

function Need($exe, $hint) {
    if (-not (Get-Command $exe -ErrorAction SilentlyContinue)) {
        Write-Host "[!] 缺少 $exe —— $hint" -ForegroundColor Yellow
        exit 1
    }
}
Need git "winget install --id Git.Git -e"
Need gh  "winget install --id GitHub.cli -e"

gh auth status *> $null
if ($LASTEXITCODE -ne 0) { Write-Host "[!] 先执行 gh auth login" -ForegroundColor Yellow; exit 1 }

if (-not (Test-Path .git)) {
    git init | Out-Null
    git branch -M main
}
git add -A
git -c user.name="ZJTKit" -c user.email="zjtkit@local" commit -m "ZJTKit $Tag" 2>$null
git tag -f $Tag

$full = if ($Owner) { "$Owner/$Repo" } else { $Repo }
gh repo view $full *> $null
if ($LASTEXITCODE -ne 0) {
    gh repo create $full --$Visibility --source=. --remote=origin --push
} else {
    git remote get-url origin *> $null
    if ($LASTEXITCODE -ne 0) { git remote add origin "https://github.com/$full.git" }
    git push -u origin main --tags
}

# 打包 release 资产
$dist = "dist"
New-Item -ItemType Directory -Force $dist | Out-Null
$zip = Join-Path $dist "ZJTKit-$Tag-src.zip"
if (Test-Path $zip) { Remove-Item $zip }
Compress-Archive -Path "ZJTKit\*" -DestinationPath $zip
$hash = (Get-FileHash $zip -Algorithm SHA256).Hash.ToLower()
"$hash  $(Split-Path $zip -Leaf)" | Set-Content (Join-Path $dist "SHA256SUMS.txt")

gh release create $Tag $zip (Join-Path $dist "SHA256SUMS.txt") `
   --title "ZJTKit $Tag" `
   --notes-file CHANGELOG.md `
   --latest

Write-Host "`n完成：https://github.com/$full/releases/tag/$Tag" -ForegroundColor Green
