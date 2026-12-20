<#
  把上游 xiaoyang111222/cn-math-taxonomy 的数据单向同步到本仓库 belliod/math2026。

  设计原则：
    * 只覆盖指定目录（默认 data/），站点壳（index.html、assets/、explore/、diagnose/ 等）保持本仓库的旧版本，不会被上游覆盖；
    * 默认只预览差异，不动工作区；
    * 加 -Apply 才真正 checkout + commit + push；
    * 加 -BumpServiceWorker 会顺手把 sw.js 里的 VERSION 加一，避免浏览器 PWA 缓存读到旧数据。

  用法：
    pwsh -File scripts/sync-upstream.ps1                       # 预览：上游改了哪些数据文件
    pwsh -File scripts/sync-upstream.ps1 -Apply                # 同步 data/ 并推送到 origin
    pwsh -File scripts/sync-upstream.ps1 -Apply -BumpServiceWorker
    pwsh -File scripts/sync-upstream.ps1 -Only data,docs -Apply
#>
param(
  [switch]$Apply,
  [switch]$BumpServiceWorker,
  [string[]]$Only = @('data'),
  [string]$UpstreamUrl = 'https://github.com/xiaoyang111222/cn-math-taxonomy.git',
  [string]$UpstreamRemote = 'upstream',
  [string]$OriginRemote = 'origin',
  [string]$OriginBranch = 'main'
)

$ErrorActionPreference = 'Stop'

function Invoke-Git {
  param([Parameter(ValueFromRemainingArguments = $true)][string[]]$GitArgs)
  $out = & git @GitArgs 2>&1
  if ($LASTEXITCODE -ne 0) { throw ("git " + ($GitArgs -join ' ') + " 失败：" + [Environment]::NewLine + ($out -join [Environment]::NewLine)) }
  return $out
}

$root = (Invoke-Git rev-parse --show-toplevel) | Select-Object -First 1
Set-Location $root
Write-Host "仓库：$root"

# 1. 确保 upstream 远程存在且地址正确
$remotes = (Invoke-Git remote) -split "`n"
if ($remotes -notcontains $UpstreamRemote) {
  Invoke-Git remote add $UpstreamRemote $UpstreamUrl | Out-Null
  Write-Host "已添加远程 $UpstreamRemote -> $UpstreamUrl"
} else {
  Invoke-Git remote set-url $UpstreamRemote $UpstreamUrl | Out-Null
}

# 2. 抓取上游
Write-Host "抓取 $UpstreamUrl ..."
Invoke-Git fetch $UpstreamRemote --prune | Out-Null
$upRef = $null
foreach ($candidate in @("$UpstreamRemote/main", "$UpstreamRemote/master")) {
  & git rev-parse --verify --quiet $candidate *> $null
  if ($LASTEXITCODE -eq 0) { $upRef = $candidate; break }
}
if (-not $upRef) { throw "找不到上游分支：$UpstreamRemote/main 或 /master" }
$upHead = (Invoke-Git log -1 --format='%h %ad %s' --date=short $upRef) -join ' '
Write-Host "上游最新：$upHead"

# 3. 差异预览
$diffArgs = @('diff', '--stat', 'HEAD', $upRef, '--') + $Only
$stat = & git @diffArgs 2>&1
if (-not $stat) {
  Write-Host "没有差异，本仓库的 $($Only -join ', ') 已是最新。"
  exit 0
}
Write-Host ""
Write-Host "=== 上游相对本仓库的改动 ==="
$stat | ForEach-Object { Write-Host $_ }

if (-not $Apply) {
  Write-Host ""
  Write-Host "当前为预览模式，未改动任何文件。确认无误后加 -Apply 执行同步。"
  exit 0
}

# 4. 打快照，方便回滚
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$backup = Join-Path $root ".sync-backup/$stamp"
foreach ($p in $Only) {
  $src = Join-Path $root $p
  if (Test-Path -LiteralPath $src) {
    New-Item -ItemType Directory -Force -Path $backup | Out-Null
    Copy-Item -LiteralPath $src -Destination (Join-Path $backup $p) -Recurse -Force
  }
}
Write-Host ""
Write-Host "本地快照：$backup"

# 5. 用上游内容覆盖指定目录
$checkoutArgs = @('checkout', $upRef, '--') + $Only
Invoke-Git @checkoutArgs | Out-Null

# 6. 可选：刷新 service worker 版本号
if ($BumpServiceWorker) {
  $swPath = Join-Path $root 'sw.js'
  if (Test-Path -LiteralPath $swPath) {
    $sw = Get-Content -LiteralPath $swPath -Raw -Encoding UTF8
    $m = [regex]::Match($sw, "var\s+VERSION\s*=\s*'v(\d+)'")
    if ($m.Success) {
      $next = [int]$m.Groups[1].Value + 1
      $sw2 = $sw -replace "var\s+VERSION\s*=\s*'v\d+'", "var VERSION = 'v$next'"
      Set-Content -LiteralPath $swPath -Value $sw2 -Encoding UTF8 -NoNewline
      Write-Host "sw.js VERSION -> v$next"
    }
  }
}

# 7. 关键数据文件自检
$core = @('data/topics.json', 'data/dependencies.json', 'data/questions.json', 'data/cn-curriculum-standards.json')
foreach ($f in $core) {
  $full = Join-Path $root $f
  if (-not (Test-Path -LiteralPath $full)) { throw "缺少站点依赖的核心数据文件：$f" }
  $kb = [math]::Round((Get-Item -LiteralPath $full).Length / 1KB)
  Write-Host ("  {0,-42} {1,8} KB" -f $f, $kb)
}

# 8. 提交并推送
Invoke-Git add -A -- $Only | Out-Null
if ($BumpServiceWorker) { & git add -- sw.js | Out-Null }
& git diff --cached --quiet
if ($LASTEXITCODE -eq 0) {
  Write-Host "没有可提交的变化。"
  exit 0
}
$msg = "sync: 同步上游数据 ($stamp)"
Invoke-Git commit -m $msg | Out-Null
Invoke-Git push $OriginRemote $OriginBranch | Out-Null
Write-Host ""
Write-Host "已推送：$msg"
Write-Host "GitHub Pages 会在 1 分钟左右自动重建。"
