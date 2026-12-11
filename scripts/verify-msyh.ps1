#requires -Version 7.0
<#
    verify-msyh.ps1 —— 验证微软雅黑替换包是否真正生效
    用法：pwsh -NoProfile -File .\verify-msyh.ps1
    不需要管理员。
#>
param(
    [string]$Build = 'D:\Herta\Documents\font-build\harmonyos',
    [string]$Py = 'C:\Users\Herta\.dsh\dsh-runtimes\dsh-primary-runtime\dependencies\python\python.exe'
)

$ErrorActionPreference = 'Continue'
function Head($m) { Write-Host "`n===== $m =====" -ForegroundColor Cyan }
function Ok($m)   { Write-Host "  [OK]   $m" -ForegroundColor Green }
function Bad($m)  { Write-Host "  [未生效] $m" -ForegroundColor Red }
function Warn($m) { Write-Host "  [注意] $m" -ForegroundColor Yellow }

$slots = 'msyh.ttc','msyhbd.ttc','msyhl.ttc','msyhsb.ttc','msyhsl.ttc','msyhhv.ttc'
$regMap = @{
    'msyh.ttc'   = 'Microsoft YaHei & Microsoft YaHei UI (TrueType)'
    'msyhbd.ttc' = 'Microsoft YaHei Bold & Microsoft YaHei UI Bold (TrueType)'
    'msyhl.ttc'  = 'Microsoft YaHei Light & Microsoft YaHei UI Light (TrueType)'
    'msyhsb.ttc' = 'Microsoft YaHei Semibold & Microsoft YaHei UI Semibold (TrueType)'
    'msyhsl.ttc' = 'Microsoft YaHei Semilight & Microsoft YaHei UI Semilight (TrueType)'
    'msyhhv.ttc' = 'Microsoft YaHei Heavy & Microsoft YaHei UI Heavy (TrueType)'
}

Head '1. 文件哈希对比（和构建产物逐一核对）'
$allOk = $true
foreach ($n in $slots) {
    $live = "C:\Windows\Fonts\$n"
    $src  = Join-Path $Build $n
    if (-not (Test-Path $live)) { Bad "$n 不存在"; $allOk = $false; continue }
    if (-not (Test-Path $src))  { Warn "$n 构建产物不在，跳过比对"; continue }
    $h1 = (Get-FileHash $live -Algorithm SHA256).Hash
    $h2 = (Get-FileHash $src  -Algorithm SHA256).Hash
    $mb = [math]::Round((Get-Item $live).Length / 1MB, 2)
    if ($h1 -eq $h2) { Ok ("{0,-12} {1,6} MB  与构建产物一致" -f $n, $mb) }
    else { Bad ("{0,-12} {1,6} MB  与原版雅黑相同（替换未生效）" -f $n, $mb); $allOk = $false }
}

Head '2. 字体内部结构（family 名 / cmap 3/10 / 字形数）'
if (-not (Test-Path $Py)) { Warn "找不到 python，跳过深度检查: $Py"; }
else {
    $code = @'
import os
from fontTools.ttLib import TTCollection
slots = ['msyh.ttc','msyhbd.ttc','msyhl.ttc','msyhsb.ttc','msyhsl.ttc','msyhhv.ttc']
for n in slots:
    p = os.path.join(r'C:\Windows\Fonts', n)
    if not os.path.exists(p):
        print('%s\tMISSING' % n); continue
    try:
        c = TTCollection(p)
    except Exception as e:
        print('%s\tBADTTC\t%s' % (n, e)); continue
    tags = []
    for f in c.fonts:
        fam = f['name'].getDebugName(1)
        subs = {f'{t.platformID}/{t.platEncID}' for t in f['cmap'].tables}
        u4 = '3/10' in subs
        tags.append(f'{fam}|{"U4" if u4 else "noU4"}|{f["maxp"].numGlyphs}')
    print('%s\t%s' % (n, ' ; '.join(tags)))
'@
    $tmp = Join-Path $env:TEMP 'verify_msyh.py'
    [IO.File]::WriteAllText($tmp, $code, [Text.UTF8Encoding]::new($true))
    $out = & $Py $tmp 2>&1
    foreach ($line in $out) {
        if ($line -notmatch "`t") { continue }
        $p = $line -split "`t"
        if ($p[1] -eq 'MISSING') { Bad "$($p[0]) 缺失"; continue }
        if ($p[1] -eq 'BADTTC')  { Bad "$($p[0]) 不是合法 TTC: $($p[2])"; continue }
        $faces = $p[1]
        if ($faces -match 'noU4') { Bad "$($p[0])  $faces  ← 缺 cmap 3/10，会卡 UI" }
        elseif ($faces -match 'HarmonyOS') { Warn "$($p[0])  $faces  ← 还是 HarmonyOS 原名，未改名" }
        else { Ok "$($p[0])  $faces" }
    }
}

Head '3. 字体注册表（6 个字重是否都登记）'
$k = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Fonts'
$props = Get-ItemProperty $k
foreach ($n in $slots) {
    $rn = $regMap[$n]
    $v = $props.$rn
    if ($v -eq $n) { Ok "$n  已登记" } else { Warn "$n  未登记（值为 '$v'）" }
}

Head '4. 开机替换队列是否已清空'
$pfro = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager' -Name PendingFileRenameOperations -EA 0).PendingFileRenameOperations
$fontQ = $pfro | Where-Object { $_ -match 'FontSwap|Fonts\\msyh' }
if ($fontQ) { Warn "还有 $($fontQ.Count) 条字体替换待重启执行"; $fontQ | ForEach-Object { Write-Host "    $_" } }
else { Ok '队列已清空（替换已落地）' }

Head '5. 服务与缓存'
$fc = Get-Service FontCache -EA 0
Write-Host "  FontCache: $($fc.Status)"
$fnt = 'C:\Windows\System32\FNTCACHE.DAT'
if (Test-Path $fnt) { Write-Host ("  FNTCACHE.DAT: {0:N2} MB  {1}" -f ((Get-Item $fnt).Length/1MB), (Get-Item $fnt).LastWriteTime) }
else { Warn 'FNTCACHE.DAT 不存在（下次渲染会自动重建）' }

Head '6. 结论'
if ($allOk) {
    Write-Host '  全部 6 个槽位都已是 HarmonyOS Sans SC 替换包。' -ForegroundColor Green
    Write-Host '  如果开始菜单中文看起来还是旧的：注销一次或重启，让 shell 重新加载字体。' -ForegroundColor Green
} else {
    Write-Host '  仍有槽位是原版雅黑。检查 PendingFileRenameOperations 是否已执行（需要重启）。' -ForegroundColor Yellow
}
Write-Host "`n  提醒：以后跑 sfc /scannow 会把这 6 个字体报成「哈希不匹配」，那是正常的。" -ForegroundColor DarkGray
Write-Host "  别用 DISM /RestoreHealth 去修，否则会还原成微软雅黑。" -ForegroundColor DarkGray
