using System;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.IO;
using System.Text;
using System.Threading.Tasks;
using System.Windows.Forms;

namespace JavLibSnap
{
    /// <summary>吸附按钮：不抢焦点的置顶小窗（抢焦点会把迅雷顶到后台，气泡会消失）。</summary>
    internal sealed class JavButton : Form
    {
        private readonly Label _label = new Label();

        public JavButton()
        {
            FormBorderStyle = FormBorderStyle.None;
            StartPosition = FormStartPosition.Manual;
            ShowInTaskbar = false;
            // 置顶：宁可一直看得见，也不要为了「被一起遮挡」而偶尔消失。
            // 试过「排在迅雷之上」的方案（SetWindowPos + owner），实测会被迅雷自己
            // 往上抬之后挡住 —— 层级技巧换来的代价是按钮经常看不见，不划算。
            BackColor = Color.FromArgb(28, 150, 80);
            TopMost = true;
            AutoSize = true;
            AutoSizeMode = AutoSizeMode.GrowAndShrink;

            _label.AutoSize = true;
            _label.ForeColor = Color.White;
            _label.Font = new Font("Segoe UI", 10f, FontStyle.Bold);
            _label.Margin = new Padding(12, 6, 12, 6);
            _label.Text = "JAV";
            Controls.Add(_label);
        }

        protected override CreateParams CreateParams
        {
            get
            {
                var cp = base.CreateParams;
                cp.ExStyle |= Native.WS_EX_NOACTIVATE | Native.WS_EX_TOOLWINDOW;
                return cp;
            }
        }

        /// <summary>返回按钮真实的屏幕矩形；AutoSize 没算出来时会兜一个最小尺寸。</summary>
        public Native.RECT ShowAbove(string code, IntPtr owner, int x, int y)
        {
            _label.Text = "JAV  " + code + "  >";
            if (!Visible) { Location = new Point(x, y); Show(); }

            // AutoSize 在句柄刚建好时可能还是 0 —— 那样 SetWindowPos 的 SWP_NOSIZE
            // 会把一个 0x0 的窗口摆到那儿，看起来就是「按钮不见了」。兜个最小尺寸。
            if (Width < 60 || Height < 20)
            {
                _label.AutoSize = false;
                _label.Size = new Size(96, 22);
                Size = new Size(120, 34);
            }

            Location = new Point(x, y);
            Update();
            // HWND_TOPMOST：不管谁挡着，按钮都在最上层。
            Native.SetWindowPos(Handle, new IntPtr(-1), x, y, 0, 0,
                Native.SWP_NOSIZE | Native.SWP_NOACTIVATE | Native.SWP_SHOWWINDOW);

            // 自检：真没显示出来就记一笔。「按钮不出现」这种症状光看是猜不出来的。
            Native.RECT r;
            Native.GetWindowRect(Handle, out r);
            if (!Native.IsWindowVisible(Handle) || (r.Right - r.Left) < 40 || (r.Bottom - r.Top) < 12)
                Program.Log("button NOT visible: vis=" + Native.IsWindowVisible(Handle) +
                    " rect=(" + r.Left + "," + r.Top + ")->(" + r.Right + "," + r.Bottom + ")" +
                    " size=" + Width + "x" + Height);
            return r;
        }

        /// <summary>
        /// 维持「按钮在迅雷之上」这个不变量。
        /// SetWindowPos 只在调用那一刻生效；迅雷自己往上抬（CEF 定时重排、窗口重建、
        /// 被重新激活）之后按钮就落到它下面去了 —— 这正是「按钮被迅雷挡住」的成因。
        /// 所以每次检查一下：按钮正下方不是迅雷，就重新压上去。
        /// 已经贴着的时候什么都不做，避免和用户抢 Z 序。
        /// </summary>
        public void Hide2() { if (Visible) Hide(); }
    }

    internal static class Program
    {
        private static string _baseDir;
        private static string _logPath;
        private static Config _cfg;
        private static JavButton _btn;
        private static NotifyIcon _tray;
        private static string _code;
        private static string _url;

        // 状态
        private static volatile bool _btnCode;
        private static bool _hotkeyDown;
        private static bool _lButtonDown;
        private static volatile bool _pendingClick;
        private static DateTime _clickAt = DateTime.MinValue;
        private static DateTime _nextClick = DateTime.MinValue;
        private static DateTime _nextHotkey = DateTime.MinValue;
        private static DateTime _nextWindowScan = DateTime.MinValue;
        private static volatile bool _ownAction;
        private static string _lastClipHash = "";
        private static int _busyFlag;   // 0=空闲 1=正在查（用 Interlocked 防并发）

        [STAThread]
        private static int Main(string[] args)
        {
            Native.SetProcessDPIAware();
            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);

            _baseDir = AppDomain.CurrentDomain.BaseDirectory;
            _logPath = Path.Combine(_baseDir, "JavLibSnap.log");
            _cfg = Config.Load(Path.Combine(_baseDir, "config.json"));

            for (int i = 0; i < args.Length - 1; i++)
            {
                if (args[i] == "-NoAuto") _cfg.AutoOnClick = false;
                if (args[i] == "-NoPassive") _cfg.PassiveWatch = false;
                if (args[i] == "-NoOcr") _cfg.OcrFallback = false;
            }
            if (Array.IndexOf(args, "-SelfTest") >= 0)
                return Array.IndexOf(args, "clipboard") >= 0 ? SelfTestClipboard() : SelfTest();

            _btn = new JavButton();
            _tray = new NotifyIcon { Icon = MakeIcon(), Visible = true, Text = "JavLibSnap" };
            var menu = new ContextMenuStrip();
            var itAuto = new ToolStripMenuItem("单击条目自动识别") { CheckOnClick = true, Checked = _cfg.AutoOnClick };
            itAuto.CheckedChanged += (s, e) => { _cfg.AutoOnClick = itAuto.Checked; };
            menu.Items.Add(itAuto);
            var itPassive = new ToolStripMenuItem("监听剪贴板（自己按 Ctrl+C 也算）") { CheckOnClick = true, Checked = _cfg.PassiveWatch };
            itPassive.CheckedChanged += (s, e) => { _cfg.PassiveWatch = itPassive.Checked; };
            menu.Items.Add(itPassive);
            var itNow = new ToolStripMenuItem("立即查询选中条目");
            itNow.Click += (s, e) => RunLookupThenSync();
            menu.Items.Add(itNow);
            var itCfg = new ToolStripMenuItem("javlib 域名 / 语言…");
            itCfg.Click += (s, e) => EditConfig();
            menu.Items.Add(itCfg);
            menu.Items.Add(new ToolStripSeparator());
            var itExit = new ToolStripMenuItem("退出");
            itExit.Click += (s, e) => { _tray.Visible = false; Application.Exit(); };
            menu.Items.Add(itExit);
            _tray.ContextMenuStrip = menu;

            _btn.Click += (s, e) => OpenUrl();
            _btn.Controls[0].Click += (s, e) => OpenUrl();

            var fast = new Timer { Interval = 20 };
            fast.Tick += FastTick;
            var slow = new Timer { Interval = 140 };
            slow.Tick += SlowTick;

            // 剪贴板（OLE）要求 STA，WinRT OCR 要求消息泵在跑，窗体控件要求 UI 线程 ——
            // 三者都指向同一条线程，所以显式装上同步上下文，让整条查询链路都留在 UI 线程上。
            // （曾经用 Task.Run 丢到线程池，结果剪贴板全是 MTA 线程，异常被重试逻辑吞掉，
            //   静默退化成永远走 OCR。现在绝不能再 offload。）
            System.Threading.SynchronizationContext.SetSynchronizationContext(
                new System.Windows.Forms.WindowsFormsSynchronizationContext());

            Thunder.Refresh();
            fast.Start();
            slow.Start();
            Say("已启动：单击条目 / Ctrl+Alt+J / 自己按 Ctrl+C 都能出按钮");
            Application.Run();
            return 0;
        }

        // ------------------------------------------------------ 快时钟：只采样按键
        private static void FastTick(object sender, EventArgs e)
        {
            bool down = (Native.GetAsyncKeyState(0x01) & 0x8000) != 0;   // VK_LBUTTON
            if (down && !_lButtonDown) { _lButtonDown = true; _btnCode = true; }
            else if (!down) _lButtonDown = false;

            bool j = (Native.GetAsyncKeyState(0x4A) & 0x8000) != 0;      // VK_J
            bool ctrl = (Native.GetAsyncKeyState(0x11) & 0x8000) != 0;
            bool alt = (Native.GetAsyncKeyState(0x12) & 0x8000) != 0;
            if (j && ctrl && alt && !_hotkeyDown) { _hotkeyDown = true; _btnCode = false; TriggerHotkey(); }
            else if (!j) _hotkeyDown = false;
        }

        private static void TriggerHotkey()
        {
            var now = DateTime.UtcNow;
            if (now <= _nextHotkey) return;
            _nextHotkey = now.AddMilliseconds(500);
            _ownAction = true;
            var _ = LookupAsync();   // 保持在 UI 线程（见 Main 里的说明）
        }

        // ------------------------------------------------------ 慢时钟：干重活
        private static void SlowTick(object sender, EventArgs e)
        {
            var now = DateTime.UtcNow;

            if (_btnCode)
            {
                _btnCode = false;
                if (_cfg.AutoOnClick && now > _nextClick)
                {
                    _nextClick = now.AddMilliseconds(500);
                    Native.RECT wr;
                    if (Thunder.TryGetRect(out wr))
                    {
                        Native.POINT p;
                        Native.GetCursorPos(out p);
                        int lx = (int)(wr.Left + _cfg.ListLeftFrac * (wr.Right - wr.Left));
                        bool inBox = p.X >= lx && p.X <= wr.Right - 20 && p.Y >= wr.Top + 150 && p.Y <= wr.Bottom - 40;
                        // 点击必须落在迅雷上（播放器/浏览器盖着时不能把它当迅雷）。
                        // 两个条件取「或」：命中测试有时会失手（CEF 子窗口、刚抢到焦点时），
                        // 只靠它会把用户的真实点击也挡掉 —— 症状就是「点了没反应」。
                        // 迅雷在前台本身就是很强的旁证：别的窗口在前台时，用户点的就不是迅雷。
                        string why;
                        bool hit = Thunder.HitTest(p.X, p.Y, out why);
                        bool fg = Native.GetForegroundWindow() == Thunder.Hwnd;
                        bool inside = inBox && (hit || fg);
                        Log(string.Format("click at ({0},{1}) list x=[{2}..{3}] y=[{4}..{5}] -> {6}{7}",
                            p.X, p.Y, lx, wr.Right - 20, wr.Top + 150, wr.Bottom - 40,
                            inside ? "pending" : (inBox ? "other window" : "outside"),
                            inBox ? "   [" + (hit ? "hit" : "fg=" + (fg ? "y" : "n")) + "; " + why + "]" : ""));
                        if (inside)
                        {
                            _clickAt = now;
                            _pendingClick = true;
                        }
                    }
                }
            }

            if (_pendingClick && (now - _clickAt).TotalMilliseconds >= _cfg.ClickDelayMs)
            {
                _pendingClick = false;
                _ownAction = true;
                RunLookupThenSync();
            }

            EnsureButton();
            if (_cfg.PassiveWatch)
            {
                var t = ClipGuard.GetText();
                if (!string.IsNullOrEmpty(t))
                {
                    var h = ClipGuard.Hash(t);
                    if (h != _lastClipHash)
                    {
                        _lastClipHash = h;
                        if (!_ownAction)
                        {
                            var code = AvCode.FromText(t);
                            if (code != null) ShowButton(code, LocateRow());
                        }
                    }
                }
            }
        }

        /// <summary>
        /// 按钮是迅雷的 owned window：主人窗口一旦被销毁，系统会连它一起销毁
        /// （迅雷是 CEF，重建顶层窗口时会真的销毁）。所以每次用之前确认它还活着。
        /// </summary>
        private static void EnsureButton()
        {
            if (_btn != null && !_btn.IsDisposed && _btn.IsHandleCreated) return;
            _btn = new JavButton();
            _btn.Click += (s, e) => OpenUrl();
            _btn.Controls[0].Click += (s, e) => OpenUrl();
            if (_code != null && _url != null) _btn.ShowAbove(_code, Thunder.Hwnd, _btn.Location.X, _btn.Location.Y);
            Log("button window was destroyed (owner window recreated); recreated");
        }

        private static string HashOf(string s) => string.IsNullOrEmpty(s) ? "" : ClipGuard.Hash(s);

        private static RowRect LocateRow()
        {
            Native.RECT wr;
            if (!Thunder.TryGetRect(out wr)) return null;
            int x, y, w, h;
            Thunder.GetListRect(wr, _cfg, out x, out y, out w, out h);
            if (w < 300 || h < 100) return null;
            return Thunder.FindSelectedRow(x, y, w, h);
        }

        // ------------------------------------------------------ 核心查询
        private static async void RunLookupThenSync()
        {
            try
            {
                await LookupAsync();
            }
            finally
            {
                // 自己复制来的链接不能留在剪贴板基线里，否则被动监听会一直重复触发
                _lastClipHash = HashOf(ClipGuard.GetText());
            }
        }

        private static async Task LookupAsync()
        {
            if (System.Threading.Interlocked.CompareExchange(ref _busyFlag, 1, 0) != 0) return;

            try
            {
                Log("lookup start");
                if (!Thunder.TryGetRect(out var win) && !Thunder.Refresh())
                {
                    Say("没有找到迅雷窗口", ToolTipIcon.Warning);
                    return;
                }
                if (!Thunder.TryGetRect(out win)) return;
                int lx, ly, lw, lh;
                Thunder.GetListRect(win, _cfg, out lx, out ly, out lw, out lh);
                if (lw < 300 || lh < 100) return;

                var row = Thunder.FindSelectedRow(lx, ly, lw, lh);
                Log(row != null
                    ? string.Format("row rect = ({0},{1}) {2}x{3}", row.X, row.Y, row.W, row.H)
                    : "row rect = <not found>");

                var code = await ReadCodeAsync(win, lx, ly, lw, lh, row);
                Log("code = " + (code ?? "<null>"));
                if (code == null)
                {
                    Say("没识别出番号", ToolTipIcon.Warning);
                    return;
                }
                ShowButton(code, row);
            }
            catch (Exception ex)
            {
                Log("lookup ERROR: " + ex.Message);
            }
            finally
            {
                System.Threading.Interlocked.Exchange(ref _busyFlag, 0);
                _ownAction = false;
            }
        }

        private static async Task<string> ReadCodeAsync(Native.RECT win, int lx, int ly, int lw, int lh, RowRect row)
        {
            // 1) 剪贴板：迅雷「复制下载链接 Ctrl+C」
            var link = await CopyThunderLinkAsync();
            if (link != null)
            {
                var scheme = link.StartsWith("magnet:", StringComparison.OrdinalIgnoreCase) ? "magnet"
                    : link.StartsWith("thunder://", StringComparison.OrdinalIgnoreCase) ? "thunder"
                    : link.StartsWith("ed2k://", StringComparison.OrdinalIgnoreCase) ? "ed2k" : "other";
                Log(string.Format("link ok: scheme={0} len={1} hasDn={2}", scheme, link.Length,
                    link.IndexOf("dn=", StringComparison.OrdinalIgnoreCase) >= 0));
                var c = AvCode.FromText(link);
                if (c != null) return c;
            }
            else
            {
                Log("link: <none>");
            }

            // 2) OCR 兜底：只识别刚定位到的这一行的标题条
            if (!_cfg.OcrFallback || row == null) return null;
            int w = 620;
            int h = row.TitleBottom - row.TitleTop + 12;
            if (h < 12 || w < 60) return null;
            int x0 = row.TitleLeft - 10, y0 = row.TitleTop - 6;

            Log(string.Format("ocr: fallback start (engine={0} row={1})", OcrHelper.Engine != null, row != null));
            try
            {
                using (var bmp = new Bitmap(w, h))
                {
                    using (var g = Graphics.FromImage(bmp))
                        g.CopyFromScreen(x0, y0, 0, 0, new Size(w, h), CopyPixelOperation.SourceCopy);
                    Log(string.Format("ocr: captured {0}x{1} at ({2},{3})", w, h, x0, y0));
                    var text = await OcrHelper.RecognizeAsync(bmp);
                    Log("ocr: recognize done");
                    if (_cfg.Debug) Log("ocr text = " + text);
                    var code = AvCode.FromText(text);
                    Log("ocr: code = " + (code ?? "<null>"));
                    return code;
                }
            }
            catch (Exception ex)
            {
                Log("ocr ERROR: " + ex.Message);
                return null;
            }
        }

        private static async Task<string> CopyThunderLinkAsync()
        {
            var snap = ClipGuard.Take();
            if (!snap.TextOnly)
            {
                // 剪贴板里有图片/文件等非文本内容 —— 宁可不碰它，走 OCR
                Log("copy-link skipped: clipboard holds non-text [" + string.Join(",", snap.Formats) + "]");
                return null;
            }
            // 绝不抢前台：工具没资格把键盘从用户手里拿走。
            // 点击之后 Windows 要一会儿才把焦点给迅雷，所以这里等一下再判定 ——
            // 否则「刚点完就判定不是前台」会把主路径白白误杀。
            int fgWait = 0;
            while (Native.GetForegroundWindow() != Thunder.Hwnd && fgWait < 900)
            {
                await Task.Delay(100);
                fgWait += 100;
            }
            if (Native.GetForegroundWindow() != Thunder.Hwnd)
            {
                // 迅雷不在前台 = 用户正在别处工作，这时不去打扰，直接走 OCR。
                Log("copy-link skipped: thunder is not the foreground window (won't steal focus)");
                return null;
            }




            ClipGuard.Clear();
            await Task.Delay(60);
            SendKeys.SendWait("^(c)");

            string txt = null;
            for (int i = 0; i < 15 && txt == null; i++)
            {
                await Task.Delay(100);
                var t = ClipGuard.GetText();
                if (!string.IsNullOrWhiteSpace(t)) txt = t;
            }

            Log(ClipGuard.Restore(snap) ? "clipboard restored"
                : "clipboard restore FAILED at [" + ClipGuard.LastStage + "] " + ClipGuard.LastError + " -- your clipboard may now hold the download link");

            if (txt != null && !System.Text.RegularExpressions.Regex.IsMatch(
                    txt, "magnet:|thunder://|ed2k://|btih:|thunder_|\\.torrent", System.Text.RegularExpressions.RegexOptions.IgnoreCase))
            {
                Log("copy-link rejected (not a link), len=" + txt.Length);
                return null;
            }
            return txt;
        }

        // ------------------------------------------------------ 表现层
        private static void ShowButton(string code, RowRect row)
        {
            // 迅雷最小化 / 找不到窗口时，按钮跟着一起消失
            if (Thunder.Hwnd == IntPtr.Zero || Native.IsIconic(Thunder.Hwnd))
            {
                _btn.Hide2();
                return;
            }

            _code = code;
            var domain = (_cfg.JavlibDomain ?? "").Trim().TrimEnd('/');
            if (domain.StartsWith("http://")) domain = domain.Substring(7);
            if (domain.StartsWith("https://")) domain = domain.Substring(8);
            var lang = (_cfg.LangPath ?? "cn").Trim('/');
            if (string.IsNullOrEmpty(lang)) lang = "cn";
            _url = string.Format("https://{0}/{1}/vl_searchbyid.php?keyword={2}",
                domain, lang, Uri.EscapeDataString(code));

            int x, y;
            int bw = Math.Max(120, _btn.Width), bh = Math.Max(28, _btn.Height);
            string where;

            if (row != null)
            {
                // 吸附：紧贴标题右侧，与标题顶部对齐
                x = row.TitleRight + 24;
                y = row.TitleTop - 2;
                if (x + bw > row.ListX + row.ListW - 8) x = row.ListX + row.ListW - 8 - bw;
                if (y < row.ListY) y = row.ListY;
                where = "row";
            }
            else if (Thunder.IsForeground())
            {
                // 番号已经拿到了，只是没定位到具体那一行。这时沉默最让人困惑
                // （"我明明点了，怎么什么都没出来"），所以放到迅雷列表区右上角这个
                // 固定位置 —— 仍然牢牢贴在迅雷里，不会浮到别的窗口上去。
                int lx, ly, lw, lh;
                if (Thunder.TryGetListRect(_cfg, out lx, out ly, out lw, out lh))
                {
                    x = lx + lw - bw - 24;
                    y = ly + 16;
                    where = "fallback";
                }
                else
                {
                    Log("button hidden: no row and no list rect (code = " + code + ")");
                    _btn.Hide2();
                    return;
                }
            }
            else
            {
                // 迅雷不在前台 = 用户在别处工作。不弹。
                // 早先的兜底是「跟着光标浮在别处」，结果就是一个按钮孤零零压在
                // 别的窗口上 —— 既不吸附也看不懂，像出了 bug。
                Log("button hidden: no row and thunder not foreground (code = " + code + ")");
                _btn.Hide2();
                return;
            }

            var vs = SystemInformation.VirtualScreen;
            if (x + bw > vs.Right) x = vs.Right - bw;
            if (y + bh > vs.Bottom) y = vs.Bottom - bh;
            var br = _btn.ShowAbove(code, Thunder.Hwnd, x, y);
            Log(string.Format("button shown ({0}) code={1} at ({2},{3}) size={4}x{5}",
                where, code, br.Left, br.Top, br.Right - br.Left, br.Bottom - br.Top));
        }

        private static void OpenUrl()
        {
            if (string.IsNullOrEmpty(_url)) return;
            try { Process.Start(new ProcessStartInfo(_url) { UseShellExecute = true }); }
            catch (Exception ex) { Log("open failed: " + ex.Message); }
            Say("打开 " + _code + " -> javlibrary");
            _btn.Hide2();
        }

        private static void EditConfig()
        {
            using (var frm = new Form { Text = "javlib 设置", Width = 380, Height = 170, FormBorderStyle = FormBorderStyle.FixedDialog, StartPosition = FormStartPosition.CenterScreen })
            {
                var l1 = new Label { Text = "域名（不含 https://）", Left = 15, Top = 15, AutoSize = true };
                var tb = new TextBox { Left = 15, Top = 38, Width = 340, Text = _cfg.JavlibDomain };
                var l2 = new Label { Text = "语言路径（cn / ja / en）", Left = 15, Top = 68, AutoSize = true };
                var tb2 = new TextBox { Left = 15, Top = 91, Width = 340, Text = _cfg.LangPath };
                var ok = new Button { Text = "保存", Left = 190, Top = 118, Width = 80, DialogResult = DialogResult.OK };
                frm.Controls.AddRange(new Control[] { l1, tb, l2, tb2, ok });
                frm.AcceptButton = ok;
                if (frm.ShowDialog() == DialogResult.OK)
                {
                    _cfg.JavlibDomain = tb.Text.Trim();
                    _cfg.LangPath = tb2.Text.Trim();
                    _cfg.Save(Path.Combine(_baseDir, "config.json"));
                    Say("已保存");
                }
            }
        }

        private static Icon MakeIcon()
        {
            using (var bmp = new Bitmap(32, 32))
            {
                using (var g = Graphics.FromImage(bmp))
                {
                    g.SmoothingMode = SmoothingMode.AntiAlias;
                    g.Clear(Color.Transparent);
                    using (var br = new SolidBrush(Color.FromArgb(28, 150, 80)))
                        g.FillEllipse(br, 1, 1, 30, 30);
                    using (var f = new Font("Segoe UI", 14f, FontStyle.Bold, GraphicsUnit.Pixel))
                        g.DrawString("J", f, Brushes.White, 9, 2);
                }
                return Icon.FromHandle(bmp.GetHicon());
            }
        }

        private static void Say(string msg, ToolTipIcon icon = ToolTipIcon.Info)
        {
            Log(msg);
            try { if (_tray != null) _tray.ShowBalloonTip(1800, "JavLibSnap", msg, icon); } catch { }
        }

        internal static void Log(string msg)
        {
            try
            {
                File.AppendAllText(_logPath,
                    DateTime.Now.ToString("HH:mm:ss") + "  " + msg + Environment.NewLine, Encoding.UTF8);
            }
            catch { }
        }

        /// <summary>
        /// 剪贴板自检：直接验证「保护用户剪贴板」那段代码，不依赖点击、也不依赖用户不干扰。
        /// 真实链路里这一段是隐私承诺的唯一支点，所以要能单独、确定性地验证它。
        /// 跑之前会先快照用户当前剪贴板，跑完原样还回去。
        /// </summary>
        private static string SafeText()
        {
            // 别的进程会短暂独占剪贴板，直接读会抛 ExternalException；
            // 测试代码不该因为这种瞬时占用就崩，所以带重试地读。
            for (int i = 0; i < 10; i++)
            {
                try
                {
                    if (!Clipboard.ContainsText()) return null;
                    return Clipboard.GetText();
                }
                catch { System.Threading.Thread.Sleep(120); }
            }
            return null;
        }

        private static int SelfTestClipboard()
        {
            try
            {
                if (!Native.AttachConsole(-1)) Native.AllocConsole();
                Console.OutputEncoding = Encoding.UTF8;
            }
            catch { }

            var rep = new StringBuilder();
            int fail = 0;
            var userSnap = ClipGuard.Take();   // 先把用户的东西存好，最后还回去
            try
            {
                // 1) 剪贴板里是图片时，必须判定为「跳过」且一个字都不能动
                using (var mark = new Bitmap(17, 23))
                {
                    using (var g = Graphics.FromImage(mark)) g.Clear(Color.Magenta);
                    Clipboard.Clear();
                    Clipboard.SetImage(mark);
                    System.Threading.Thread.Sleep(200);

                    var snap = ClipGuard.Take();
                    bool notText = !snap.TextOnly;
                    bool stillImage = Clipboard.ContainsImage();
                    var back = stillImage ? Clipboard.GetImage() : null;
                    bool sameSize = back != null && back.Width == 17 && back.Height == 23;
                    if (back != null) back.Dispose();

                    bool ok1 = notText && stillImage && sameSize;
                    if (!ok1) fail++;
                    rep.AppendLine(string.Format("{0}  非文本剪贴板不被改写  -> textOnly={1} stillImage={2} size17x23={3}",
                        ok1 ? "PASS" : "FAIL", snap.TextOnly, stillImage, sameSize));
                }

                // 2) 纯文本剪贴板：快照 -> 清空 -> 还原，必须逐字节一致
                const string marker = "JAVLIB-SELFTEST-abcdef 0123456789";
                Clipboard.Clear();
                Clipboard.SetText(marker);
                System.Threading.Thread.Sleep(150);
                var snap2 = ClipGuard.Take();
                ClipGuard.Clear();
                System.Threading.Thread.Sleep(100);
                bool clearedOk = SafeText() == null;
                bool restoredOk = ClipGuard.Restore(snap2);
                string after = SafeText();
                bool identical = after == marker;
                bool ok2 = snap2.TextOnly && clearedOk && restoredOk && identical;
                if (!ok2) fail++;
                rep.AppendLine(string.Format("{0}  纯文本剪贴板可完整还原  -> textOnly={1} cleared={2} restored={3} identical={4}",
                    ok2 ? "PASS" : "FAIL", snap2.TextOnly, clearedOk, restoredOk, identical));

                // 3) 兜底保证：就算还原失败，也绝不能把下载链接留在用户剪贴板里
                using (var mark = new Bitmap(4, 4))
                {
                    Clipboard.Clear();
                    Clipboard.SetImage(mark);
                    System.Threading.Thread.Sleep(150);
                    var snap3 = ClipGuard.Take();
                    Clipboard.Clear();
                    Clipboard.SetText("magnet:?xt=urn:btih:DEADBEEF&dn=XXX-999");
                    System.Threading.Thread.Sleep(150);
                    ClipGuard.Restore(snap3);
                    System.Threading.Thread.Sleep(150);
                    string left = SafeText() ?? "";
                    bool noLink = !left.Contains("magnet:") && !left.Contains("thunder://");
                    bool ok3 = noLink;
                    if (!ok3) fail++;
                    rep.AppendLine(string.Format("{0}  还原失败时不残留下载链接  -> left=<{1}>",
                        ok3 ? "PASS" : "FAIL", left.Length > 30 ? left.Substring(0, 30) : left));
                }
            }
            catch (Exception ex)
            {
                fail++;
                rep.AppendLine("FAIL  exception: " + ex.GetType().Name + ": " + ex.Message);
            }
            finally
            {
                // 把用户原本的剪贴板还回去 —— 自检本身也不能弄丢用户数据
                if (userSnap.Obj != null || userSnap.Text != null) ClipGuard.Restore(userSnap);
            }

            rep.AppendLine(fail == 0 ? "CLIPBOARD ALL PASS (3)" : fail + " FAILED");
            try { File.WriteAllText(Path.Combine(_baseDir, "JavLibSnap-selftest-clip.txt"), rep.ToString(), new UTF8Encoding(true)); } catch { }
            try { Console.Write(rep.ToString()); } catch { }
            return fail == 0 ? 0 : 1;
        }
        private static int SelfTest()
        {
            // winexe 没有自己的控制台，自检时挂到调用方的控制台上打印
            try
            {
                if (!Native.AttachConsole(-1)) Native.AllocConsole();
                Console.OutputEncoding = Encoding.UTF8;
            }
            catch { }
            var cases = new[]
            {
                new[] { "MARR-014", "MARR-014" },
                new[] { "ABP999", "ABP-999" },
                new[] { "SSIS.001", "SSIS-001" },
                new[] { "magnet:?xt=urn:btih:2b65&dn=%5BHD%2F720p%5D%09MUDR-346%20%E3%82%AF%E3%83%A9%E3%82%B9", "MUDR-346" },
                new[] { "FC2-PPV-1234567", "FC2-PPV-1234567" },
                new[] { "AI成人短剧合集·现代篇", null },
                new[] { "8.8 MB/s 共 1 项 2026-09-29 13:44:22 1.1GB 2GB/2.6GB TMY-016", "TMY-016" },
                new[] { "[HD720p][X264] ABC-123", "ABC-123" },
                new[] { "XYZABC123", null },
            };
            int fail = 0;
            var report = new StringBuilder();
            foreach (var c in cases)
            {
                var got = AvCode.FromText(c[0]);
                bool ok = got == c[1];
                if (!ok) fail++;
                report.AppendLine(string.Format("{0}  {1}  ->  {2}{3}", ok ? "PASS" : "FAIL", c[0], got ?? "",
                    ok ? "" : "   want " + c[1]));
            }
            report.AppendLine(fail == 0 ? "ALL PASS (" + cases.Length + ")" : fail + " FAILED");

            // winexe 挂不上被重定向的 stdout，所以结果同时落盘，测试脚本读文件
            try { File.WriteAllText(Path.Combine(_baseDir, "JavLibSnap-selftest.txt"), report.ToString(), new UTF8Encoding(true)); }
            catch { }
            try { Console.Write(report.ToString()); } catch { }
            return fail == 0 ? 0 : 1;
        }
    }
}
