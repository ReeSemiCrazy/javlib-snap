# javlib-snap

把「迅雷里的下载条目」和「javlibrary 条目页」用番号连起来的小工具。两个成品，共用同一套番号识别规则。

| 成品 | 位置 | 作用 |
|---|---|---|
| **桌面版** | `desktop/` | 迅雷里**选中一个条目**，条目右边自动冒出绿色按钮，点一下跳转 javlibrary |
| **浏览器版** | `browser/` | 任意网页**选中一段含番号的文字**，旁边弹出按钮跳转 |

番号从哪来：**迅雷的「复制下载链接 Ctrl+C」**（磁力链接 `dn=` 参数里就是任务名）。不靠 OCR，零误读。

桌面版是编译好的单文件 exe（40 KB，零运行时依赖），**从 [Releases](../../releases) 下载**；仓库里只放源码和一份 PowerShell 版作对照/回退。

---

## 快速上手

### 桌面版

1. 到 [Releases](../../releases) 下载 `javlib-snap-v*.zip`，解压到任意目录
2. 双击 `启动JavLibSnap.bat`（托盘出现绿色 J 图标，无控制台窗口）
3. 迅雷里**单击选中**一个任务 → 标题右边出现 `JAV 番号 >` → 点它

其它触发：`Ctrl+Alt+J` 立即查询光标所在行；或你自己按 `Ctrl+C`（被动监听，不碰你的剪贴板）。托盘菜单可改域名/语言、开关各功能、退出。

工具**不打扰**你：不抢前台（迅雷不在前台就跳过取链接、只在迅雷里出现）。按钮是置顶的 —— 宁可一直看得见，也不要为了"和迅雷一起被遮挡"而偶尔消失。

### 浏览器版

1. 装 [Tampermonkey](https://www.tampermonkey.net/)
2. 新建脚本，把 `browser/javlib-float.user.js` 内容整段粘进去保存
3. 页面上双击/拖选含番号的文字 → 弹按钮；`Alt+J` 可直接打开

---

## 目录结构

```
├─ desktop/                 桌面版运行文件
│  ├─ JavLibSnap.ps1            PowerShell 版（对照/回退用）
│  ├─ 启动JavLibSnap.bat        启动器（有 exe 走 exe，没有则退回 ps1）
│  └─ config.example.json       配置模板
│     （JavLibSnap.exe 不入库，从 Releases 下载后放到这里）
├─ desktop-src/             桌面版 C# 源码
│  ├─ Native.cs                 Win32 互操作（窗口枚举/按键/DPI/置顶）
│  ├─ Core.cs                   配置、番号规则、剪贴板、OCR、行定位
│  ├─ App.cs                    托盘、悬浮按钮、两个时钟、查询主流程
│  └─ build.ps1                 一键编译到 desktop\JavLibSnap.exe
├─ browser/                 浏览器版成品
│  └─ javlib-float.user.js      Tampermonkey 用户脚本
├─ docs/                    文档
│  ├─ 桌面版说明.md              桌面版完整手册（原理/配置/编译/排错）
│  ├─ 浏览器版说明.md            浏览器版安装/用法/规则
│  └─ 调研记录.md                为什么最终没走 UIA/无障碍路线（含踩坑记录）
├─ tests/                   可复用的测试
│  ├─ test-extract.js           番号识别单测（node，19 例）
│  ├─ e2e-desktop.ps1           桌面版端到端：点条目 → 期望按钮吸附
│  ├─ privacy-check.ps1         隐私核查：剪贴板自检 + 无出网 + 日志审计
│  └─ browser/                  浏览器版测试台（本地静态服务 + 测试页）
├─ reference/               第三方参考素材（不入库，见下方说明）
│  └─ js.txt                 用户脚本「JAV老司机」v3.8.9，仅本地阅读
└─ scratch/                  一次性探测脚本（已 gitignore，结论见 docs/调研记录.md）
```

---

## 编译桌面版

Release 里的 exe 是这么编出来的；改了 `desktop-src/*.cs` 之后自己重编：

```powershell
powershell -File desktop-src\build.ps1
```

产物落在 `desktop\JavLibSnap.exe`（已 gitignore，不会被误提交）。

脚本会自动找编译器（Visual Studio / VS Build Tools 的 Roslyn `csc.exe`，退回 .NET Framework 自带的）、找 .NET Framework 4.8 参考程序集、找 Windows SDK 的合并版 `Windows.winmd`。缺 `Windows.winmd` 时会自动编出**无 OCR 版本**（磁力链接没有 `dn=` 时就认不出番号），并在结束时提示。

编译前请先从托盘退出正在运行的 JavLibSnap —— exe 被占用时覆盖会失败。

---

## 跑测试

```powershell
# 番号识别单测（桌面版和浏览器版同一套规则）
node tests\test-extract.js                    # 期望 ALL PASS (19)
desktop\JavLibSnap.exe -SelfTest              # 期望 ALL PASS (9)

# 剪贴板安全自检（确定性，不依赖点击）
desktop\JavLibSnap.exe -SelfTest clipboard    # 期望 CLIPBOARD ALL PASS (3)

# 桌面版端到端（会真的点迅雷条目，输出截图到 tests\_out\）
powershell -File tests\e2e-desktop.ps1

# 不打扰校验（结构性：源码里不得抢焦点 / 置顶）
powershell -File tests\no-steal-focus.ps1

# 隐私核查（剪贴板自检 + 采样出网连接 + 日志审计）
powershell -File tests\privacy-check.ps1

# 浏览器版测试台
powershell -File tests\browser\make-testpage.ps1
powershell -File tests\browser\serve.ps1      # 然后浏览器打开 http://127.0.0.1:8765/testpage.html
```

> 跑 e2e / privacy 之前先退掉手工开着的 JavLibSnap，否则多份实例会抢同一个 `desktop\JavLibSnap.log`，日志看起来像乱序重复。

---

## 隐私边界（实测结论）

| 数据 | 落盘 | 出网 |
|---|---|---|
| 屏幕像素 | ❌ 只在内存，用完释放 | ❌ |
| OCR 文本（兜底时才产生） | ❌ 默认不记（`debug:true` 才记） | ❌ Windows 本机识别包 |
| 磁力链接 | ❌ 日志只记协议/长度/有无 `dn=` | ❌ |
| 剪贴板内容 | ❌ 只存内存快照用于还原，日志零记录 | ❌ |
| 番号 | 日志里只记番号本身 | ✅ 仅当你点按钮，作为 URL 参数发给 javlibrary |

唯一出网点是有意为之的功能本身。`tests/privacy-check.ps1` 会实测「零 TCP 连接」，并且逐条断言剪贴板保护逻辑。

---

## 第三方素材

`reference/js.txt`（用户脚本「JAV老司机」v3.8.9，作者 Hobby）**只在本机作阅读参考，不随本仓库分发**，已在 `.gitignore` 中排除。本项目的番号识别是重新实现的，与该脚本不共享代码；具体差异见 [docs/调研记录.md](docs/调研记录.md)。

---

## 许可证

[MIT](LICENSE)。软件按「现状」提供，不附带任何担保。

本项目只是把**已经在浏览器里能看到的信息**做成一次点击的快捷方式：不抓取、不存储、不代理任何内容，也不绕过任何站点限制。使用时请自行遵守所在地区法律和目标站点的服务条款。仓库内容涉及成人向站点的技术集成，请自行判断是否适合你。

