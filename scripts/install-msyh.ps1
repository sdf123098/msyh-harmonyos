#requires -Version 7.0
#requires -RunAsAdministrator
<#
    install-msyh.ps1  —— 把构建好的 TTC 六件套装进系统，替换微软雅黑全家桶

    用法（管理员 pwsh）:
        sudo pwsh -NoProfile -File .\install-msyh.ps1 -Source "D:\Herta\Documents\font-build\harmonyos"

    其它参数:
        -Restore            从最近的备份还原回原版微软雅黑
        -BackupDir <path>   备份目录，默认 D:\Herta\Documents\font-build\backup
        -NoExplorerRestart  不重启资源管理器

    要点:
      * 先备份，再替换；替换失败的文件自动降级为「开机时替换」
      * 顺带把 msyhsb / msyhsl / msyhhv 三个字重注册进字体表（原系统只注册了 3 个）
      * 清 FNTCACHE.DAT 让新字体立刻生效，不必重启系统
#>
param(
    [string]$Source = 'D:\Herta\Documents\font-build\harmonyos',
    [string]$BackupDir = 'D:\Herta\Documents\font-build\backup',
    [switch]$Restore,
    [switch]$NoExplorerRestart
)

$ErrorActionPreference = 'Stop'
$FontDir = 'C:\Windows\Fonts'
$RegKey  = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Fonts'

$Slots = @(
    @{ File = 'msyh.ttc';   Reg = 'Microsoft YaHei & Microsoft YaHei UI (TrueType)' }
    @{ File = 'msyhbd.ttc'; Reg = 'Microsoft YaHei Bold & Microsoft YaHei UI Bold (TrueType)' }
    @{ File = 'msyhl.ttc';  Reg = 'Microsoft YaHei Light & Microsoft YaHei UI Light (TrueType)' }
    @{ File = 'msyhsb.ttc'; Reg = 'Microsoft YaHei Semibold & Microsoft YaHei UI Semibold (TrueType)'; Extra = $true }
    @{ File = 'msyhsl.ttc'; Reg = 'Microsoft YaHei Semilight & Microsoft YaHei UI Semilight (TrueType)'; Extra = $true }
    @{ File = 'msyhhv.ttc'; Reg = 'Microsoft YaHei Heavy & Microsoft YaHei UI Heavy (TrueType)'; Extra = $true }
)

Add-Type @"
using System;using System.Runtime.InteropServices;
public class BootMove {
  [DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true)]
  public static extern bool MoveFileExW(string src, string dst, int flags);
}
"@

function Say($m, $c = 'Gray') { Write-Host $m -ForegroundColor $c }
function Head($m) { Write-Host "`n===== $m =====" -ForegroundColor Cyan }

function Backup-Fonts {
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $dir = Join-Path $BackupDir $stamp
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    $n = 0
    foreach ($s in $Slots) {
        $p = Join-Path $FontDir $s.File
        if (Test-Path $p) {
            Copy-Item $p (Join-Path $dir $s.File) -Force
            $n++
        }
    }
    Say "  已备份 $n 个文件 -> $dir" Green
    return $dir
}

function Grant-AdminFull($path) {
    & takeown.exe /F $path /A 2>&1 | Out-Null
    & icacls.exe $path /grant "*S-1-5-32-544:F" /C 2>&1 | Out-Null
}

function Queue-BootReplace($src, $dst) {
    # MOVEFILE_DELAY_UNTIL_REBOOT(4) | MOVEFILE_REPLACE_EXISTING(1)
    $ok = [BootMove]::MoveFileExW($src, $dst, 5)
    return $ok
}

# ---------------------------------------------------------------- 还原模式
if ($Restore) {
    Head '从备份还原'
    $latest = Get-ChildItem $BackupDir -Directory -ErrorAction SilentlyContinue |
              Sort-Object Name -Descending | Select-Object -First 1
    if (-not $latest) { throw "备份目录里没有可用备份: $BackupDir" }
    Say "  使用备份: $($latest.FullName)"
    Stop-Service FontCache -Force -ErrorAction SilentlyContinue
    foreach ($s in $Slots) {
        $from = Join-Path $latest.FullName $s.File
        $to   = Join-Path $FontDir $s.File
        if (-not (Test-Path $from)) { continue }
        Grant-AdminFull $to
        Copy-Item $from $to -Force
        Say "  还原 $($s.File)" Green
    }
    Remove-Item 'C:\Windows\System32\FNTCACHE.DAT' -Force -ErrorAction SilentlyContinue
    Start-Service FontCache -ErrorAction SilentlyContinue
    if (-not $NoExplorerRestart) { Stop-Process -Name explorer -Force -ErrorAction SilentlyContinue; Start-Sleep 4; if (-not (Get-Process explorer -EA 0)) { Start-Process explorer.exe } }
    Say '`n还原完成。' Green
    return
}

# ---------------------------------------------------------------- 前置检查
Head '0. 前置检查'
if (-not (Test-Path $Source)) { throw "源目录不存在: $Source" }
$missing = @()
foreach ($s in $Slots) {
    $p = Join-Path $Source $s.File
    if (-not (Test-Path $p)) { $missing += $s.File; continue }
    $magic = [Text.Encoding]::ASCII.GetString(([IO.File]::ReadAllBytes($p))[0..3])
    if ($magic -ne 'ttcf') { throw "$($s.File) 不是 TTC 文件（magic=$magic）" }
}
if ($missing) { throw "源目录缺少: $($missing -join ', ')" }
Say "  6 个 TTC 校验通过" Green

$pending = Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending'
if ($pending) {
    Say '  !! CBS\RebootPending 存在：下次开机会把系统字体还原成原版微软雅黑' Yellow
    Say '     建议先重启一次，再运行本脚本，否则本次替换会在重启后被覆盖。' Yellow
}
$queue = Get-ChildItem 'C:\Windows\WinSxS\Temp\PendingRenames' -Force -ErrorAction SilentlyContinue
if ($queue) {
    Say "  !! PendingRenames 有 $($queue.Count) 个待落地文件（含字体），重启后会覆盖本次替换" Yellow
}

# ---------------------------------------------------------------- 备份
Head '1. 备份现有字体'
$bk = Backup-Fonts

# ---------------------------------------------------------------- 替换
Head '2. 替换字体文件'
Stop-Service FontCache -Force -ErrorAction SilentlyContinue
Say '  FontCache 已停止'

$failed = @()
foreach ($s in $Slots) {
    $src = Join-Path $Source $s.File
    $dst = Join-Path $FontDir $s.File
    try {
        if (Test-Path $dst) { Grant-AdminFull $dst }
        Copy-Item $src $dst -Force -ErrorAction Stop
        $mb = [math]::Round((Get-Item $dst).Length / 1MB, 2)
        Say ("  {0,-12} OK   {1,6} MB" -f $s.File, $mb) Green
    } catch {
        Say ("  {0,-12} 直接替换失败：{1}" -f $s.File, $_.Exception.Message) Yellow
        $failed += $s
    }
}

# 失败的回退到开机替换（需要源文件保留到重启）
if ($failed) {
    Head '2b. 降级为开机时替换'
    $stage = Join-Path $env:ProgramData 'FontSwap'
    New-Item -ItemType Directory -Path $stage -Force | Out-Null
    foreach ($s in $failed) {
        $tmp = Join-Path $stage $s.File
        Copy-Item (Join-Path $Source $s.File) $tmp -Force
        $dst = Join-Path $FontDir $s.File
        if (Queue-BootReplace $tmp $dst) { Say "  $($s.File) 已排队，重启后生效" Green }
        else { Say "  $($s.File) 排队失败（错误 $([ComponentModel.Win32Exception]::new([Runtime.InteropServices.Marshal]::GetLastWin32Error()).Message)）" Red }
    }
}

# ---------------------------------------------------------------- 注册字重
Head '3. 注册字体（补上原本缺失的三个字重）'
foreach ($s in $Slots) {
    $dst = Join-Path $FontDir $s.File
    if (-not (Test-Path $dst)) { continue }
    $cur = (Get-ItemProperty $RegKey -Name $s.Reg -ErrorAction SilentlyContinue).($s.Reg)
    if ($cur -ne $s.File) {
        New-ItemProperty -Path $RegKey -Name $s.Reg -Value $s.File -PropertyType String -Force | Out-Null
        Say "  写入 $($s.Reg) -> $($s.File)" Green
    } else {
        Say "  已存在 $($s.File)" DarkGray
    }
}

# 通知系统字体已变更
# AddFontResourceExW 在 gdi32.dll（不是 user32.dll），且免重启需要 FR_PRIVATE 之外用 0 即可
Add-Type -Namespace Gdi -Name FontNotify -MemberDefinition @'
[DllImport("gdi32.dll", CharSet=CharSet.Unicode, SetLastError=true)]
public static extern int AddFontResourceExW(string lpFileName, uint fl, IntPtr pdv);
[DllImport("gdi32.dll", CharSet=CharSet.Unicode, SetLastError=true)]
public static extern bool RemoveFontResourceExW(string lpFileName, uint fl, IntPtr pdv);
'@ -ErrorAction SilentlyContinue
foreach ($s in $Slots) {
    $dst = Join-Path $FontDir $s.File
    if (Test-Path $dst) { [void][Shell32.FontNotify]::AddFontResourceW($dst) }
}
Say '  已加载新字体资源'

# ---------------------------------------------------------------- 缓存
Head '4. 重建字体缓存'
Remove-Item 'C:\Windows\System32\FNTCACHE.DAT' -Force -ErrorAction SilentlyContinue
Start-Service FontCache -ErrorAction SilentlyContinue
Say "  FontCache: $((Get-Service FontCache).Status)"

# ---------------------------------------------------------------- 收尾
if (-not $NoExplorerRestart) {
    Head '5. 重启资源管理器'
    Stop-Process -Name explorer -Force -ErrorAction SilentlyContinue
    Start-Sleep -Seconds 4
    if (-not (Get-Process explorer -ErrorAction SilentlyContinue)) { Start-Process explorer.exe }
    Say '  explorer 已重启' Green
}

Head '结果'
foreach ($s in $Slots) {
    $dst = Join-Path $FontDir $s.File
    if (Test-Path $dst) {
        $i = Get-Item $dst
        Say ("  {0,-12} {1,6} MB  {2}" -f $s.File, [math]::Round($i.Length/1MB,2), $i.LastWriteTime)
    }
}
Say "`n备份在: $bk" Cyan
Say '如果开始菜单/资源管理器的中文仍是旧样子，注销一次或重启即可完全生效。' Cyan
if ($pending) {
    Say '!! 提醒：RebootPending 还在，下次重启会还原成原版雅黑。要保住本次替换，先重启、再重跑本脚本。' Yellow
}
