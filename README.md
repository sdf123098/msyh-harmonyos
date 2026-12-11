# 微软雅黑 → HarmonyOS Sans 替换包

把 Windows 11 的微软雅黑全家桶（6 个字重）换成 **HarmonyOS Sans SC**，做成一套可以原地替换 `C:\Windows\Fonts\msyh*.ttc` 的 TTC 文件。

![对比预览](docs/preview.png)

左：Win11 24H2 原版微软雅黑（18.79 MB / 30209 字形）　右：本仓库构建产物（7.88 MB / 29221 字形）

---

## 这东西解决什么问题

网上流传的「微软雅黑换字体」包，绝大多数是用 **High-Logic FontCreator** 重新导出原版雅黑改名，或者拿别的字体改名塞进去。这条路会踩两个坑，第二个坑直接把系统 UI 搞卡：

### 坑 1：字形池被压成同一个

把 `msyh.ttc` / `msyhbd.ttc` / `msyhl.ttc` 三个字重做成同一个字形池，只改 name table。结果**粗细根本没区别**。判断方法：读一下三个文件的 `maxp.numGlyphs`，如果都是同一个数字，就是假的。

### 坑 2：丢了 `cmap` 的 (3,10) 子表 → UI 卡死

原版雅黑的 `cmap` 有 `(3,1)` 和 `(3,10)` 两张表，后者是 **UCS-4 / 增补平面**映射。FontCreator 重新导出时默认会「精简」，把 `(3,10)` 砍掉。

后果：Win11 shell（开始菜单、资源管理器、搜索框）会去查 BMP 之外的码位（emoji 变体、罕用字、variation selector）。查不到 → DirectWrite 沿回退链反复重试 → **渲染线程卡在那里**。

典型症状：

| 现象 | 原因 |
|---|---|
| 点开始菜单应用卡十几秒 | shell 同步等待激活，渲染线程被字体回退拖住 |
| 开始菜单点了不缩回 | `StartMenuExperienceHost` 的 UI 线程被阻塞 |
| 资源管理器转圈 | 同一个 shell UI 线程 |
| `TextInputHost` / `ctfmon` CPU 异常高 | 文本渲染路径反复回退 |

实测数据（出问题的机器）：

```
TextInputHost   128.5 秒 CPU
ctfmon           73.7 秒 CPU
explorer        179.3 秒 CPU
```

### 坑 3：`unitsPerEm` 不一致导致行高错乱

微软雅黑是 `upm = 2048`，HarmonyOS Sans 是 `upm = 1000`。直接把 2167 这种绝对度量搬过去，行高会变成两倍。

| | 微软雅黑 | 缩放后（×0.4883） |
|---|---|---|
| hhea 上/下伸 | 2167 / -536 | **1058 / -262** |
| typo 上/下伸 | 1663 / -519 | **812 / -253** |
| usWin 上/下伸 | 2167 / 536 | **1058 / 271** |

---

## 本仓库的做法

`scripts/build-msyh.py` 在构建时处理全部三件事：

1. **合成 `cmap (3,10)`** —— 从 BMP 映射生成 format 4 子表，补齐 UCS-4 入口
2. **度量归一化** —— `--metrics-from` 指定原版 `msyh.ttc`，按 `unitsPerEm` 比例缩放
3. **复刻 nameID 布局** —— 原版雅黑不是标准的 family/subfamily 命名：
   - `nameID 1` = `Microsoft YaHei` + 字重词（如 `Microsoft YaHei Bold`）
   - `nameID 2` 恒为 `Regular`
   - `nameID 16` = 基础族名 `Microsoft YaHei`
   - `nameID 17` = 字重词
   
   弄错这套，Windows 认不出 Bold/Light 变体，全部渲染成 Regular。

每个 TTC 内含两个 face：`face0 = Microsoft YaHei`、`face1 = Microsoft YaHei UI`。Win11 外壳大量使用 UI 变体，两个都要有。

---

## 目录结构

```
.
├── dist/                          # 构建产物，可直接安装
│   ├── msyh.ttc        Regular    400
│   ├── msyhbd.ttc      Bold       700
│   ├── msyhl.ttc       Light      300
│   ├── msyhsb.ttc      Semibold   600
│   ├── msyhsl.ttc      Semilight  350
│   └── msyhhv.ttc      Heavy      900
├── scripts/
│   ├── build-msyh.py              # 构建器
│   ├── install-msyh.ps1           # 安装 / 回滚
│   └── verify-msyh.ps1            # 六项验收
├── docs/preview.png
└── LICENSE-HarmonyOSSans.txt
```

---

## 安装

要求：Windows 11 + PowerShell 7（`pwsh`）+ 管理员权限。Windows 11 自带的 `sudo.exe` 就够用。

```pwsh
cd scripts
sudo pwsh -NoProfile -File .\install-msyh.ps1 -Source "..\dist"
```

脚本会：

1. 备份现有 6 个文件到 `font-build\backup\<时间戳>\`
2. 停 `FontCache`，对目标文件 `takeown` + `icacls`
3. 覆盖；失败的文件自动降级为**开机替换**（见下）
4. 把 `msyhsb` / `msyhsl` / `msyhhv` 三个字重**注册进字体表**（原系统只注册了 3 个，这三个文件一直是死的）
5. 清 `FNTCACHE.DAT`，重启 `explorer`

### 为什么 `msyh.ttc` 这三个必须重启

```
请求的操作无法在使用用户映射区域打开的文件上执行
= ERROR_USER_MAPPED_FILE (1224)
```

`fontdrvhost.exe` 把字体文件**内存映射**了。只要还有进程在映射，任何写入——包括管理员 + `takeown`——都会被内核拒绝。这不是权限问题。

脚本用 `MoveFileEx` + `MOVEFILE_DELAY_UNTIL_REBOOT` 排进 `PendingFileRenameOperations`，由 `smss.exe` 在**开机最早期、任何字体加载之前**执行。效果等价于进 PE 替换，但不需要 U 盘。

### 回滚

```pwsh
sudo pwsh -NoProfile -File .\install-msyh.ps1 -Restore
```

### 验收

```pwsh
pwsh -NoProfile -File .\verify-msyh.ps1
```

六项检查：文件哈希 vs 构建产物、字体内部结构（family 名 / `cmap 3/10` / 字形数）、注册表登记、开机队列是否清空、服务与缓存、结论。

正常输出：

```
===== 1. 文件哈希对比（和构建产物逐一核对） =====
  [OK]   msyh.ttc       7.88 MB  与构建产物一致
  ...
===== 2. 字体内部结构（family 名 / cmap 3/10 / 字形数） =====
  [OK]   msyh.ttc  Microsoft YaHei|U4|29221 ; Microsoft YaHei UI|U4|29221
```

---

## 已知行为

**`sfc /scannow` 会把这 6 个字体报成「哈希不匹配」。** 这是必然的——你主动替换了受系统保护的字体文件。

- **不要**用 `DISM /Online /Cleanup-Image /RestoreHealth` 去修，它会把字体还原成微软雅黑
- Windows 功能更新后可能覆盖回原版，重跑一次安装器即可
- `CBS\RebootPending` 存在时先重启再装，否则 CBS 的还原任务会在下次开机把替换覆盖掉

---

## 换成别的字体

```pwsh
python scripts\build-msyh.py `
  --regular   "MiSans-Regular.ttf" `
  --bold      "MiSans-Bold.ttf" `
  --light     "MiSans-Light.ttf" `
  --metrics-from "C:\Windows\WinSxS\<...>\msyh.ttc" `
  --out ".\dist"
```

`--metrics-from` 建议指向原版 `msyh.ttc`（18.79 MB 那个）。缺省时不做度量归一化。

已测试可用作源：

| 字体 | 字重数 | 备注 |
|---|---|---|
| HarmonyOS Sans SC | 6 | 本仓库默认 |
| MiSans | 10 | 更接近苹方 |
| 思源黑体 / Noto Sans SC | 7 / 可变 | 覆盖最全 |
| 阿里巴巴普惠体 3.0 | 9 | 字面较大 |

---

## 授权说明

`dist/` 中的字体文件由 **HarmonyOS Sans SC** 构建而来。

- HarmonyOS Sans 版权归 **Huawei Device Co., Ltd.**，许可协议原文见 [`LICENSE-HarmonyOSSans.txt`](LICENSE-HarmonyOSSans.txt)
- 许可协议第 2 条允许使用、复制、嵌入、打包并以**未修改**的形式随软件再分发，但**不得修改**字体或其任何组件，也**不得单独再分发**
- 本仓库的构建产物对源字体做了以下改动：改写 name table、合成 `cmap (3,10)` 子表、按比例调整纵向度量
- 因此本仓库与其产物仅供**个人自用与技术研究**，请勿用于商业分发。需要使用请自行从[华为官方](https://developer.harmonyos.com/cn/docs/design/des-guides/font-0000001157868583)获取 HarmonyOS Sans 并用 `scripts/build-msyh.py` 在本地构建

`scripts/` 下的构建与安装脚本为原创代码，可自由使用。
