# publish.ps1 — 用 GitHub REST API 全自动发布并取回编译好的 dylib
# 不需要 git / gh，只要一个 PAT（classic: repo + workflow 权限）。
#
# 用法：
#   $env:GH_TOKEN = "ghp_xxx"
#   .\scripts\publish.ps1 -Owner <你的账号> -Repo ZJTKit -Tag v1.1.0
#
# 流程：建仓 → 逐个上传文件 → 触发 Actions → 轮询 → 下载 artifact → 解出 dylib 到 dist\
param(
    [string]$Owner = "",
    [string]$Repo  = "ZJTKit",
    [string]$Tag   = "v1.1.0",
    [string]$Token = $env:GH_TOKEN,
    [int]$TimeoutMin = 25
)

$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"
$root = Split-Path $PSScriptRoot -Parent
Set-Location $root

if (-not $Token) { Write-Host "[!] 缺 token：`$env:GH_TOKEN 或 -Token" -ForegroundColor Yellow; exit 1 }

$H = @{
    Authorization          = "Bearer $Token"
    Accept                 = "application/vnd.github+json"
    "User-Agent"           = "ZJTKit-publisher"
    "X-GitHub-Api-Version" = "2022-11-28"
}

function Api($method, $path, $body) {
    $p = @{ Method = $method; Uri = "https://api.github.com$path"; Headers = $H; TimeoutSec = 30 }
    if ($body) { $p.Body = ($body | ConvertTo-Json -Depth 6); $p.ContentType = "application/json" }
    Invoke-RestMethod @p
}

# 0) 身份
$me = Api GET "/user" $null
if (-not $Owner) { $Owner = $me.login }
Write-Host "账号: $Owner" -ForegroundColor Cyan

# 1) 建仓（已存在则复用）
try {
    Api GET "/repos/$Owner/$Repo" $null | Out-Null
    Write-Host "仓库已存在: $Owner/$Repo"
} catch {
    Write-Host "创建仓库 $Owner/$Repo ..."
    Api POST "/user/repos" @{ name = $Repo; private = $false; auto_init = $false } | Out-Null
    Start-Sleep -Seconds 2
}

# 2) 上传文件（跳过构建产物与 git 目录；把 workflow 放最后避免多次触发）
$files = Get-ChildItem -Recurse -File -Force | Where-Object {
    $rel = $_.FullName.Substring($root.Length + 1).Replace('\', '/')
    $rel -notmatch '^(\.git|build|dist|\.theos|packages)/' -and $rel -notmatch '(^|/)\.DS_Store$'
} | Sort-Object {
    $rel = $_.FullName.Substring($root.Length + 1).Replace('\', '/')
    if ($rel -like '.github/workflows/*') { 1 } else { 0 }
}, FullName
Write-Host "待上传文件: $($files.Count)"

$n = 0
foreach ($f in $files) {
    $n++
    $rel = $f.FullName.Substring($root.Length + 1).Replace('\', '/')
    $b64 = [Convert]::ToBase64String([IO.File]::ReadAllBytes($f.FullName))
    $body = @{ message = "add $rel"; content = $b64; branch = "main" }

    try {
        Api PUT "/repos/$Owner/$Repo/contents/$rel" $body | Out-Null
    } catch {
        # 已存在 → 取 sha 覆盖
        try {
            $cur = Api GET "/repos/$Owner/$Repo/contents/$rel`?ref=main" $null
            $body.sha = $cur.sha
            Api PUT "/repos/$Owner/$Repo/contents/$rel" $body | Out-Null
        } catch {
            Write-Host "  [!] $rel : $($_.Exception.Message)" -ForegroundColor Yellow
        }
    }
    if ($n % 10 -eq 0) { Write-Host "  已传 $n / $($files.Count)" }
}
Write-Host "上传完成" -ForegroundColor Green

# 3) 等待 push 触发或手动 dispatch workflow
Start-Sleep -Seconds 3
$runs = Api GET "/repos/$Owner/$Repo/actions/runs?per_page=5" $null
$run = $runs.workflow_runs | Where-Object { $_.head_branch -eq 'main' -and $_.status -ne 'completed' } | Select-Object -First 1
if (-not $run) {
    Api POST "/repos/$Owner/$Repo/actions/workflows/build.yml/dispatches" @{ ref = "main" } | Out-Null
    Write-Host "已触发 Actions，等待编译 ..."
} else {
    Write-Host "Push 已触发 Actions (#$($run.run_number))，等待编译 ..."
}

# 4) 轮询
for ($i = 0; $i -lt 40; $i++) {
    if ($run -and $run.status -ne 'queued') { break }
    Start-Sleep -Seconds 8
    $runs = Api GET "/repos/$Owner/$Repo/actions/runs?per_page=5" $null
    $run = $runs.workflow_runs | Where-Object { $_.head_branch -eq 'main' } | Select-Object -First 1
}
if (-not $run) { Write-Host "[!] 未找到 workflow run，去网页看：https://github.com/$Owner/$Repo/actions" -ForegroundColor Yellow; exit 2 }

Write-Host "run #$($run.run_number) : $($run.html_url)"
$deadline = (Get-Date).AddMinutes($TimeoutMin)
while ($run.status -ne 'completed' -and (Get-Date) -lt $deadline) {
    Start-Sleep -Seconds 15
    $run = Api GET "/repos/$Owner/$Repo/actions/runs/$($run.id)" $null
    Write-Host "  status=$($run.status) conclusion=$($run.conclusion)"
}
if ($run.status -ne 'completed') { Write-Host "[!] 超时" -ForegroundColor Yellow; exit 3 }
if ($run.conclusion -ne 'success') {
    Write-Host "[!] 编译失败：$($run.html_url)" -ForegroundColor Red
    exit 4
}

# 5) 下载 artifact（分别保留 macOS 与 iOS 产物，避免同名覆盖）
New-Item -ItemType Directory -Force dist | Out-Null
$arts = Api GET "/repos/$Owner/$Repo/actions/runs/$($run.id)/artifacts" $null
foreach ($a in $arts.artifacts) {
    $out = "dist/$($a.name).zip"
    & curl.exe -sL -H "Authorization: Bearer $Token" -o $out $a.archive_download_url
    if (Test-Path $out) {
        $sub = if ($a.name -match 'ios') { 'ios' } elseif ($a.name -match 'macos') { 'macos' } else { $a.name }
        $destDir = Join-Path "dist" $sub
        New-Item -ItemType Directory -Force $destDir | Out-Null
        Expand-Archive -Path $out -DestinationPath $destDir -Force
        Remove-Item -Force $out
        if ($sub -eq 'ios' -and (Test-Path "$destDir/ZJTKit.dylib")) {
            Copy-Item "$destDir/ZJTKit.dylib" "dist/ZJTKit-ios.dylib" -Force
        }
        if ($sub -eq 'macos' -and (Test-Path "$destDir/ZJTKit.dylib")) {
            Copy-Item "$destDir/ZJTKit.dylib" "dist/ZJTKit-macos.dylib" -Force
        }
        if ($sub -eq 'macos' -and (Test-Path "$destDir/zjtool")) {
            Copy-Item "$destDir/zjtool" "dist/zjtool" -Force
        }
        Write-Host "  取回 $($a.name) → dist/$sub" -ForegroundColor Green
    }
}

Write-Host "`n产物：" -ForegroundColor Cyan
Get-ChildItem dist -Recurse -File | Format-Table FullName, Length -AutoSize
Write-Host "仓库：https://github.com/$Owner/$Repo"
Write-Host "Actions：https://github.com/$Owner/$Repo/actions"
