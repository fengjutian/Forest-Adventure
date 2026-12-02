<#
.SYNOPSIS
    构建 Forest Adventure 的 Windows 发布版本。

.DESCRIPTION
    流程：导入资源 → 运行冒烟测试 → （可选）长跑稳定性测试 → 导出可执行文件。
    首次在新克隆上运行时需要先执行导入步骤，Godot 才会生成全局类缓存，
    否则以 class_name 声明的脚本无法被解析。

.PARAMETER GodotExe
    Godot 可执行文件路径。默认取 $env:GODOT_EXE，其次在常见安装位置查找。

.PARAMETER OutputDir
    导出目录，默认仓库根目录下的 build/。

.PARAMETER SkipTest
    跳过冒烟测试（不推荐）。

.PARAMETER SkipExport
    只做导入与测试，不执行导出。用于没有安装导出模板的机器或 CI。

.PARAMETER DebugBuild
    导出调试版本而非发布版本。

.PARAMETER PerfMinutes
    长跑稳定性测试的时长（分钟）。0 = 不跑（默认）。
    大于 0 时会在导出前跑一次长跑并做判定，不达标则终止构建。
    这是 M4 退出条件「连续运行 60 分钟无崩溃或严重内存增长」的验证入口，
    详见 docs/performance-and-stability.md。

.EXAMPLE
    .\tools\build_windows.ps1
    .\tools\build_windows.ps1 -GodotExe 'D:\Godot\Godot_v4.6-stable_win64.exe'
    .\tools\build_windows.ps1 -SkipExport
    .\tools\build_windows.ps1 -PerfMinutes 60
#>
[CmdletBinding()]
param(
    [string]$GodotExe = $env:GODOT_EXE,
    [string]$OutputDir = '',
    [switch]$SkipTest,
    [switch]$SkipExport,
    [switch]$DebugBuild,
    # 长跑稳定性测试的时长（分钟）。0 = 不跑（默认）。
    # 发布前跑一次：.\tools\build_windows.ps1 -PerfMinutes 60
    [int]$PerfMinutes = 0
)

$ErrorActionPreference = 'Stop'

$RepoRoot = Split-Path -Parent $PSScriptRoot
$GameDir = Join-Path $RepoRoot 'game'
if ([string]::IsNullOrWhiteSpace($OutputDir)) {
    $OutputDir = Join-Path $RepoRoot 'build'
}

function Resolve-Godot {
    param([string]$Hint)

    if ($Hint -and (Test-Path $Hint)) { return (ConvertTo-PreferredVariant (Resolve-Path $Hint).Path) }

    $onPath = Get-Command godot -ErrorAction SilentlyContinue
    if ($onPath) { return (ConvertTo-PreferredVariant $onPath.Source) }

    $candidates = @(
        'C:\Godot_v4.6-stable_win64.exe\Godot_v4.6-stable_win64.exe',
        'C:\Program Files\Godot\Godot_v4.6-stable_win64.exe',
        'D:\Program Files\Godot\Godot_v4.6-stable_win64.exe'
    )
    foreach ($candidate in $candidates) {
        if (Test-Path $candidate) { return (ConvertTo-PreferredVariant $candidate) }
    }

    $found = Get-ChildItem 'C:\', 'D:\' -Filter 'Godot*_win64.exe' -Depth 2 -ErrorAction SilentlyContinue |
        Where-Object { -not $_.PSIsContainer } | Select-Object -First 1
    if ($found) { return (ConvertTo-PreferredVariant $found.FullName) }

    throw '未找到 Godot 可执行文件。请用 -GodotExe 指定路径，或设置 $env:GODOT_EXE。'
}

# Windows 上 GUI 子系统的 Godot 不会可靠地传回退出码，优先使用 console 变体。
function ConvertTo-PreferredVariant {
    param([string]$Path)

    $consoleVariant = Join-Path (Split-Path -Parent $Path) ((Split-Path -Leaf $Path) -replace '_win64\.exe$', '_win64_console.exe')
    if (Test-Path $consoleVariant) { return $consoleVariant }
    return $Path
}

function Invoke-Godot {
    param([string[]]$GodotArgs, [string]$Label)

    Write-Host "==> $Label" -ForegroundColor Cyan
    & $Godot @GodotArgs
    $code = $LASTEXITCODE
    if ($null -eq $code) {
        # **取不到退出码 = 这一步的结果无法验证**，不能当成成功。
        # 早先这里直接当 0 处理，等于「没看见失败」就算过——
        # 一个失败了的步骤会安静地让构建继续。
        #
        # 正常情况下不会走到这里：`Resolve-Godot` 会优先挑同目录下的
        # `*_win64_console.exe`，console 版一定会设置退出码。
        # 只有把 GUI 版单独拷走时才会没有退出码。
        throw ("$Label 无法验证结果：Godot 没有返回退出码。" +
            "请确认安装目录里有 `*_win64_console.exe`（Godot 官方包自带），" +
            "或用 -GodotExe 指向它。")
    }
    if ($code -ne 0) {
        throw "$Label 失败（退出码 $code）。"
    }
}

$Godot = Resolve-Godot -Hint $GodotExe
Write-Host "Godot: $Godot" -ForegroundColor DarkGray

# 1. 导入资源，生成 .godot/ 缓存与全局类注册表
Invoke-Godot -GodotArgs @('--headless', '--path', $GameDir, '--import') -Label '导入资源'

# 2. 冒烟测试
if (-not $SkipTest) {
    $testOutput = & $Godot --headless --path $GameDir 'res://tests/test_smoke.tscn' 2>&1 | Out-String
    $testOutput = $testOutput -replace "`e\[[0-9;]*m", ''
    $pass = ([regex]::Matches($testOutput, 'PASS')).Count
    $fail = ([regex]::Matches($testOutput, 'FAIL')).Count
    Write-Host $testOutput
    if ($fail -gt 0) {
        throw "冒烟测试存在 $fail 项失败，终止构建。"
    }
    Write-Host "冒烟测试通过（$pass 项）" -ForegroundColor Green
}

# 3. 长跑稳定性（M4 退出条件：连续运行无严重内存增长）。默认不跑。
#    带窗口跑一次才判得了帧率，所以这里用带窗口的跑法。
if ($PerfMinutes -gt 0) {
    $perfOut = Join-Path $OutputDir 'perf'
    New-Item -ItemType Directory -Force -Path $perfOut | Out-Null
    $soakJson = Join-Path $perfOut 'soak.json'
    Write-Host "长跑稳定性测试：$PerfMinutes 分钟（带窗口，1080p）" -ForegroundColor DarkGray
    & $Godot --path $GameDir 'res://tests/soak_world.tscn' -- --minutes $PerfMinutes --out $soakJson
    if ($LASTEXITCODE -ne 0) {
        throw "长跑测试未正常结束（退出码 $LASTEXITCODE），终止构建。"
    }
    & python (Join-Path $RepoRoot 'tools\perf_baseline.py') --current $soakJson
    if ($LASTEXITCODE -ne 0) {
        throw "长跑判定不达标（退出码 $LASTEXITCODE），终止构建。"
    }
    Write-Host '长跑判定通过' -ForegroundColor Green
}

# 4. 导出
New-Item -ItemType Directory -Force -Path $OutputDir | Out-Null
$exportPath = Join-Path $OutputDir 'ForestAdventure.exe'

if ($SkipExport) {
    Write-Host ''
    Write-Host '已跳过导出（-SkipExport）。导入与测试均已通过。' -ForegroundColor Yellow
    exit 0
}

# 导出模板是独立下载的，前置检查可以给出比 Godot 更清晰的提示
$templateDir = Join-Path $env:APPDATA 'Godot\export_templates\4.6.stable'
$requiredTemplates = @('windows_release_x86_64.exe')
if ($DebugBuild) { $requiredTemplates = @('windows_debug_x86_64.exe') }
$missing = @()
foreach ($template in $requiredTemplates) {
    if (-not (Test-Path (Join-Path $templateDir $template))) { $missing += $template }
}
if ($missing.Count -gt 0) {
    throw "缺少 Godot 导出模板：$($missing -join ', ')`n" +
          "请用 Godot 管理器 → 编辑器 → 管理导出模板，安装 4.6 stable 版本。`n" +
          "模板目录：$templateDir`n" +
          "若只需要验证工程可用性，可用 -SkipExport 跳过导出。"
}

$mode = 'Windows Desktop'
Write-Host "==> 导出 $mode → $exportPath" -ForegroundColor Cyan
& $Godot --headless --path $GameDir --export-release $mode $exportPath
if ($LASTEXITCODE -ne 0) {
    throw "导出失败（退出码 $LASTEXITCODE）。"
}

if (-not (Test-Path $exportPath)) {
    throw "导出未生成预期文件：$exportPath"
}

$exe = Get-Item $exportPath
Write-Host ""
Write-Host "构建完成：$($exe.FullName)  ($([math]::Round($exe.Length / 1MB, 1)) MB)" -ForegroundColor Green
