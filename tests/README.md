# tests

可复用的测试。四个层次：纯逻辑 → 剪贴板安全 → 端到端 → 隐私。

| 文件 | 做什么 | 期望结果 |
|---|---|---|
| `test-extract.js` | 番号识别单测，直接抽 `browser/javlib-float.user.js` 里的提取函数跑 19 个真实样本 | `ALL PASS (19)` |
| `../desktop/JavLibSnap.exe -SelfTest` | 桌面版同一套规则的 9 个样本 | `ALL PASS (9)` |
| `../desktop/JavLibSnap.exe -SelfTest clipboard` | 剪贴板保护逻辑的 3 条断言（见下） | `CLIPBOARD ALL PASS (3)` |
| `e2e-desktop.ps1` | 启动桌面版 → 把迅雷置前 → 点一个条目 → 期望按钮吸附到该行；截图落在 `_out/` | 日志出现 `row rect = …` + `code = XXX-NNN` |
| `no-steal-focus.ps1` | **结构性**校验「不打扰」：源码里不得出现抢焦点 / 强行置顶的 API | `NO-STEAL-FOCUS PASS` |
| `privacy-check.ps1` | 跑剪贴板自检 + 采样工具进程的 TCP 连接 + 审计日志里有没有链接原文 | `PRIVACY CHECK PASS` |
| `browser/make-testpage.ps1` | 生成测试页（内联用户脚本 + 一个同 z-index 的全屏"敌方"遮罩） | 写出 `browser/testpage.html` |
| `browser/serve.ps1` | 本地静态服务（浏览器工具和 Tampermonkey 都不让用 `file://`） | 监听 127.0.0.1:8765 |

## 剪贴板自检的 3 条断言

`desktop\JavLibSnap.exe -SelfTest clipboard` 直接验证「保护用户剪贴板」那段代码，不依赖点击、不依赖用户不干扰：

1. **非文本剪贴板不被改写** —— 放一张 17×23 的图片，验证工具判定为「跳过」且图片原样还在
2. **纯文本剪贴板可完整还原** —— 快照 → 清空 → 还原，逐字节一致
3. **还原失败时不残留下载链接** —— 就算还原不回来，剪贴板里也绝不能留下 `magnet:` 链接

跑之前会先快照用户当前剪贴板，跑完原样还回去。

## 不打扰校验（7 条结构性断言）

`tests\no-steal-focus.ps1` 断言源码里**不出现**这些：`SetForegroundWindow`、`BringWindowToTop`、`SwitchToThisWindow`、`SetActiveWindow`、`AttachThreadInput`、`TopMost = true`、`HWND_TOPMOST`。

为什么用结构性断言而不是「跑一次看前台有没有变」：行为观测会被**真人活动**污染。实测中测试跑着跑着前台就变了 —— 那是人在点，不是工具在抢。这类"不该打扰你"的承诺要么结构性保证，要么就变成一句靠运气的断言。行为部分（迅雷不在前台时走 skip 分支、定位不到行时收掉按钮）只作参考输出，不参与判定。

## 跑法

```powershell
node tests\test-extract.js
desktop\JavLibSnap.exe -SelfTest
desktop\JavLibSnap.exe -SelfTest clipboard

# 端到端（会真的动鼠标点迅雷，结束时会杀掉自己启动的实例）
powershell -File tests\e2e-desktop.ps1

# 不打扰校验（结构性，不依赖桌面状态）
powershell -File tests\no-steal-focus.ps1

# 隐私核查
powershell -File tests\privacy-check.ps1

# 浏览器版：生成页面 → 起服务 → 打开 http://127.0.0.1:8765/testpage.html
powershell -File tests\browser\make-testpage.ps1
powershell -File tests\browser\serve.ps1
```

`privacy-check.ps1` 和 e2e 都会自动选 `desktop\JavLibSnap.exe`；没有 exe 时退回 `JavLibSnap.ps1`。

## 注意

- `e2e-desktop.ps1` 会**接管鼠标**（`SetCursorPos` + 注入点击）并把迅雷窗口置前，跑之前先存好手头的事
- `privacy-check.ps1` 不再接管鼠标，通过自检做断言；它只看工具日志里有没有 `restore FAILED` 和链接原文，所以**你在旁边随便点别的程序也不会让它误报**
- 端到端脚本按 PID 结束自己启动的实例；如果你手工开着桌面版，**先关掉**，否则两份实例会抢同一个 `desktop\JavLibSnap.log`，日志会看起来错乱
- `winexe` 没有自己的控制台，自检结果同时写到 `desktop\JavLibSnap-selftest*.txt`，测试脚本读文件
- `_out/`、`browser/testpage.html`、`desktop/JavLibSnap-selftest*.txt` 是生成物，已在 `.gitignore` 里
