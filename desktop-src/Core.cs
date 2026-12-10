using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Imaging;
using System.IO;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using System.Windows.Forms;
using Windows.Globalization;
using Windows.Graphics.Imaging;
using Windows.Media.Ocr;
using Windows.Storage;
using Windows.Storage.Streams;

namespace JavLibSnap
{
    // ============================================================ 配置
    internal sealed class Config
    {
        public string JavlibDomain = "www.javlibrary.com";
        public string LangPath = "cn";
        public bool AutoOnClick = true;
        public bool PassiveWatch = true;
        public bool OcrFallback = true;
        public int ClickDelayMs = 420;
        public double ListLeftFrac = 0.15;
        public bool Debug;

        private static readonly Regex NumberOnly = new Regex(@"^\d+$", RegexOptions.Compiled);

        public static Config Load(string path)
        {
            var c = new Config();
            if (!File.Exists(path)) return c;
            try
            {
                // 极简 JSON 读取：只支持扁平字符串/布尔/数字，够用且不引第三方依赖
                foreach (var line in File.ReadAllLines(path, Encoding.UTF8))
                {
                    var m = Regex.Match(line, "\"([A-Za-z]+)\"\\s*:\\s*(.+?)\\s*,?\\s*$");
                    if (!m.Success) continue;
                    string key = m.Groups[1].Value, raw = m.Groups[2].Value.Trim().TrimEnd(',').Trim('"');
                    switch (key)
                    {
                        case "javlibDomain": c.JavlibDomain = raw; break;
                        case "langPath": c.LangPath = raw; break;
                        case "autoOnClick": c.AutoOnClick = AsBool(raw); break;
                        case "passiveWatch": c.PassiveWatch = AsBool(raw); break;
                        case "ocrFallback": c.OcrFallback = AsBool(raw); break;
                        case "clickDelayMs": int.TryParse(raw, out var ms); c.ClickDelayMs = ms; break;
                        case "listLeftFrac": double.TryParse(raw, out var f); c.ListLeftFrac = f; break;
                        case "debug": c.Debug = AsBool(raw); break;
                    }
                }
            }
            catch (Exception) { /* 配置坏了就用默认值，不让工具起不来 */ }
            return c;
        }

        public void Save(string path)
        {
            var sb = new StringBuilder();
            sb.AppendLine("{");
            sb.AppendLine("  \"javlibDomain\": \"" + JavlibDomain + "\",");
            sb.AppendLine("  \"langPath\": \"" + LangPath + "\",");
            sb.AppendLine("  \"autoOnClick\": " + (AutoOnClick ? "true" : "false") + ",");
            sb.AppendLine("  \"passiveWatch\": " + (PassiveWatch ? "true" : "false") + ",");
            sb.AppendLine("  \"ocrFallback\": " + (OcrFallback ? "true" : "false") + ",");
            sb.AppendLine("  \"clickDelayMs\": " + ClickDelayMs + ",");
            sb.AppendLine("  \"listLeftFrac\": " + ListLeftFrac.ToString(System.Globalization.CultureInfo.InvariantCulture) + ",");
            sb.AppendLine("  \"debug\": " + (Debug ? "true" : "false"));
            sb.AppendLine("}");
            File.WriteAllText(path, sb.ToString(), new UTF8Encoding(true));
        }

        private static bool AsBool(string s) =>
            s.Equals("true", StringComparison.OrdinalIgnoreCase) || s == "1";
    }

    // ============================================================ 番号提取
    // 规则与 browser/javlib-float.user.js 完全一致（tests/test-extract.js 跑的是同一套）
    internal static class AvCode
    {
        private static readonly HashSet<string> Units = new HashSet<string>(StringComparer.OrdinalIgnoreCase)
        {
            "GB","MB","KB","TB","MP","FPS","HZ","DB","MS","PX","CM","MM",
            "KG","ML","TV","PC","CD","DVD","VHS","USB","SIM","LED","LCD","SVIP"
        };

        // (?<![A-Za-z0-9]) 前面不能是字母数字；(?![A-Za-z]) 数字后面不能跟字母
        private static readonly Regex Pattern =
            new Regex(@"(?<![A-Za-z0-9])([A-Za-z]{2,5})[\s\-_.]?([0-9]{2,7})(?![A-Za-z])", RegexOptions.Compiled);

        private static readonly Regex DnParam =
            new Regex(@"[?&]dn=([^&\s]+)", RegexOptions.IgnoreCase | RegexOptions.Compiled);

        private static readonly Regex Fc2 =
            new Regex(@"FC2[\s\-_]*PPV[\s\-_]*(\d{5,9})", RegexOptions.IgnoreCase | RegexOptions.Compiled);

        private static readonly Regex Ext = new Regex(@"\.[A-Za-z]{1,5}\b", RegexOptions.Compiled);
        private static readonly Regex Digits = new Regex(@"^\d+$", RegexOptions.Compiled);

        public static string FromText(string text)
        {
            if (string.IsNullOrWhiteSpace(text)) return null;

            string t = text;
            var dn = DnParam.Match(t);
            if (dn.Success)
            {
                try { t = Uri.UnescapeDataString(dn.Groups[1].Value); }
                catch { t = dn.Groups[1].Value; }
            }
            t = Ext.Replace(t, " ");
            t = Regex.Replace(t, @"[\r\n\t]+", " ");
            t = Regex.Replace(t, @"[|/\\]+", " ");

            var fc2 = Fc2.Match(t);
            if (fc2.Success) return "FC2-PPV-" + fc2.Groups[1].Value;

            string fallback = null;
            foreach (Match m in Pattern.Matches(t))
            {
                var code = Format(m.Groups[1].Value, m.Groups[2].Value);
                if (code == null) continue;
                if (fallback == null) fallback = code;
                if (m.Value.IndexOfAny(new[] { '-', '_', '.' }) >= 0) return code;
            }
            return fallback;
        }

        private static string Format(string letters, string num)
        {
            var L = letters.ToUpperInvariant();
            if (Units.Contains(L)) return null;
            var n = num.Replace('O', '0').Replace('o', '0')
                       .Replace('I', '1').Replace('l', '1');
            if (!Digits.IsMatch(n)) return null;
            if (n.Length > 3)
            {
                var stripped = n.TrimStart('0');
                if (stripped.Length > 0) n = stripped;
            }
            if (n.Length < 3) n = n.PadLeft(3, '0');
            return L + "-" + n;
        }
    }

    // ============================================================ 剪贴板
    /// <summary>
    /// 剪贴板是全局共享资源：别的进程会短暂独占它并抛「暂时无法访问」，
    /// 所有操作都要重试；而且只允许在「纯文本」时改写，否则用户复制的图片/文件会被清掉。
    /// </summary>
    internal static class ClipGuard
    {
        public sealed class Snapshot
        {
            public string Text;
            public IDataObject Obj;
            public bool TextOnly = true;
            public string[] Formats = Array.Empty<string>();
        }

        /// <summary>最后一次失败的原因和阶段。还原失败时必须能说清为什么，不能只留一句 FAILED。</summary>
        public static string LastError = "";
        public static string LastStage = "";

        private static T Retry<T>(Func<T> action, int tries, T fallback)
        {
            for (int i = 0; i < tries; i++)
            {
                try { return action(); }
                catch (Exception ex)
                {
                    LastError = ex.GetType().Name + ": " + ex.Message;
                    if (i == tries - 1) return fallback;
                    Thread.Sleep(120);
                }
            }
            return fallback;
        }

        public static string GetText() =>
            Retry(() => Clipboard.ContainsText() ? Clipboard.GetText() : null, 6, null);

        public static Snapshot Take()
        {
            var snap = new Snapshot();
            snap.Obj = Retry<IDataObject>(() => Clipboard.GetDataObject(), 6, null);
            if (snap.Obj == null) return snap;
            try
            {
                snap.Formats = snap.Obj.GetFormats();
                // 黑名单而不是白名单：白名单会被 Locale / OEMText 这类标准文本格式顶掉
                foreach (var f in snap.Formats)
                {
                    if (Regex.IsMatch(f, "FileDrop|Bitmap|Image|Metafile|Audio|Video|Media|Ole|Shell|Palette|Device",
                                       RegexOptions.IgnoreCase))
                    { snap.TextOnly = false; break; }
                }
                if (snap.Obj.GetDataPresent(DataFormats.UnicodeText)) snap.Text = GetText();
            }
            catch { snap.TextOnly = false; }
            return snap;
        }

        public static void Clear() => Retry(() => { Clipboard.Clear(); return true; }, 6, false);

        /// <summary>
        /// 恢复用户原本的剪贴板。这是整个工具里唯一会「动用户数据」的操作，
        /// 所以比别处更舍得花时间：依次尝试
        ///   1. SetDataObject(obj, copy:true)  —— 完整保真，但某些格式不可序列化时会抛
        ///   2. SetDataObject(obj, copy:false)  —— 不复制，交给系统按引用传递，成功率高得多
        ///   3. SetText(text)                  —— 至少把纯文本内容还回去
        ///   4. Clear()                        —— 兜底：宁可让剪贴板空着，
        ///                                         也不能把我们复制来的下载链接留在里面
        /// 每一步都重试，总预算约 3 秒 —— 别的进程（尤其是迅雷自己）会短暂独占剪贴板。
        /// </summary>
        public static bool Restore(Snapshot snap)
        {
            if (snap == null) return true;

            // 纯文本快照：直接 SetText 最可靠。GetDataObject() 返回的是 COM 代理，
            // 重新 SetDataObject 回去时可能「不报错但内容不对」，文本走精确路径。
            LastStage = "SetText(exact)";
            if (snap.TextOnly && snap.Text != null &&
                Retry(() => { Clipboard.SetText(snap.Text); return true; }, 8, false)) return true;

            // 图片 / 文件等：只能完整还原对象
            LastStage = "SetDataObject(copy:true)";
            if (snap.Obj != null &&
                Retry(() => { Clipboard.SetDataObject(snap.Obj, true); return true; }, 8, false)) return true;
            LastStage = "SetDataObject(copy:false)";
            if (snap.Obj != null &&
                Retry(() => { Clipboard.SetDataObject(snap.Obj, false); return true; }, 8, false)) return true;
            LastStage = "SetText(fallback)";
            if (snap.Text != null &&
                Retry(() => { Clipboard.SetText(snap.Text); return true; }, 8, false)) return true;
            LastStage = "Clear(last resort)";
            return Retry(() => { Clipboard.Clear(); return true; }, 8, false);
        }

        public static string Hash(string s)
        {
            using (var sha = System.Security.Cryptography.SHA256.Create())
                return BitConverter.ToString(sha.ComputeHash(Encoding.UTF8.GetBytes(s))).Replace("-", "").ToLowerInvariant();
        }
    }

    // ============================================================ OCR（本机识别包，不联网）
    internal static class OcrHelper
    {
        private static OcrEngine _engine;

        public static OcrEngine Engine
        {
            get
            {
                if (_engine != null) return _engine;
                try { _engine = OcrEngine.TryCreateFromLanguage(new Language("en-US")); }
                catch { _engine = null; }
                return _engine;
            }
        }

        public static async Task<string> RecognizeAsync(Bitmap bmp)
        {
            var engine = Engine;
            if (engine == null) return string.Empty;

            using (var ms = new MemoryStream())
            {
                bmp.Save(ms, ImageFormat.Png);
                ms.Position = 0;

                using (IRandomAccessStream stream = ms.AsRandomAccessStream())
                {
                    var decoder = await BitmapDecoder.CreateAsync(stream);
                    var software = await decoder.GetSoftwareBitmapAsync();
                    var result = await engine.RecognizeAsync(software);
                    return result.Text;
                }
            }
            // 注意：这里必须用 await，不能 .GetAwaiter().GetResult()。
            // WinRT 异步的完成回调要投递回本线程的消息队列，同步等待会把消息泵卡死。
        }
    }

    // ============================================================ 屏幕读取
    internal sealed class ScreenGrab
    {
        public byte[] Pixels;
        public int Stride, Width, Height, X, Y;

        public static ScreenGrab Take(int x, int y, int w, int h)
        {
            using (var bmp = new Bitmap(w, h))
            {
                using (var g = Graphics.FromImage(bmp))
                    g.CopyFromScreen(x, y, 0, 0, new Size(w, h), CopyPixelOperation.SourceCopy);

                var data = bmp.LockBits(new Rectangle(0, 0, w, h), ImageLockMode.ReadOnly, PixelFormat.Format32bppArgb);
                var bytes = new byte[data.Stride * h];
                System.Runtime.InteropServices.Marshal.Copy(data.Scan0, bytes, 0, bytes.Length);
                bmp.UnlockBits(data);
                return new ScreenGrab { Pixels = bytes, Stride = data.Stride, Width = w, Height = h, X = x, Y = y };
            }
        }
    }

    // ============================================================ 迅雷窗口与行定位
    internal sealed class RowRect
    {
        public int TitleTop, TitleBottom, TitleLeft, TitleRight;
        public int X, Y, W, H;
        public int ListX, ListY, ListW, ListH;
    }

    internal static class Thunder
    {
        private static readonly string ThunderTitle = "迅雷";
        private static IntPtr _hwnd = IntPtr.Zero;
        private static HashSet<uint> _pids = new HashSet<uint>();   // 命中测试要用，不能只存在局部

        public static IntPtr Hwnd => _hwnd;

        public static bool Refresh()
        {
            var pids = new HashSet<uint>();   // 命中测试要用，不能只存在局部
            foreach (var p in Process.GetProcessesByName("thunder"))
            {
                try { pids.Add((uint)p.Id); p.Dispose(); } catch { }
            }
            _pids = pids;
            if (pids.Count == 0) { _hwnd = IntPtr.Zero; return false; }

            // 迅雷会留一个同名（标题也是「迅雷」）的隐藏窗口，直接取枚举到的最后一个
            // 会拿到它 —— 那块屏幕区域上什么都没有，行定位必然失败。
            // 所以这里在前台优先、其次面积最大的可见窗口里挑。
            var fg = Native.GetForegroundWindow();
            IntPtr best = IntPtr.Zero;
            long bestScore = 0;
            Native.EnumProc cb = (h, l) =>
            {
                uint pid;
                Native.GetWindowThreadProcessId(h, out pid);
                if (!pids.Contains(pid)) return true;
                if (!Native.IsWindowVisible(h) || Native.TitleOf(h) != ThunderTitle) return true;
                Native.RECT r;
                if (!Native.GetWindowRect(h, out r)) return true;
                long area = (long)(r.Right - r.Left) * (r.Bottom - r.Top);
                if (area < 200L * 200L) return true;
                if (h == fg) area += long.MaxValue / 4;
                if (area > bestScore) { bestScore = area; best = h; }
                return true;
            };
            Native.EnumWindows(cb, IntPtr.Zero);
            _hwnd = best;
            return _hwnd != IntPtr.Zero;
        }

        /// <summary>
        /// 这个屏幕坐标上是不是迅雷自己的窗口。
        /// 用它把「点在别的窗口上的点击」挡掉 —— 比如播放器盖在迅雷上时，
        /// 用户点的其实是播放器，不该触发查询（更不该被误判成迅雷里的某一行）。
        /// </summary>
        public static bool HitTest(int x, int y)
        {
            string why;
            return HitTest(x, y, out why);
        }

        /// <summary>
        /// 这个屏幕坐标上是不是迅雷自己的窗口。out why 带上判定依据 ——
        /// 这个判断一旦出错，症状是「点了没反应」，光看结果根本猜不出是哪一步错的。
        /// </summary>
        public static bool HitTest(int x, int y, out string why)
        {
            if (_pids.Count == 0 && !Refresh())
            {
                why = "no thunder process";
                return false;
            }
            var h = Native.WindowFromPoint(new Native.POINT { X = x, Y = y });
            if (h == IntPtr.Zero)
            {
                why = "no window at point";
                return false;
            }
            var root = Native.GetAncestor(h, Native.GA_ROOT);
            uint pid;
            Native.GetWindowThreadProcessId(root, out pid);
            bool mine = _pids.Contains(pid);
            why = string.Format("hit hwnd={0} root={1} pid={2} cls={3} title={4} pids={5} {6}",
                h, root, pid, Native.ClassOf(root), Native.TitleOf(root), _pids.Count, mine ? "MINE" : "not mine");
            return mine;
        }
        public static bool TryGetRect(out Native.RECT rect)
        {
            rect = new Native.RECT();
            // 缓存的句柄会作废：迅雷重启 / 窗口重建 / 显示分辨率变化都会让旧坐标失效。
            // 所以每次都复核一次，不合格立刻重新枚举，而不是拿旧几何继续算。
            if (_hwnd != IntPtr.Zero &&
                Native.IsWindow(_hwnd) &&
                Native.IsWindowVisible(_hwnd) &&
                Native.GetWindowRect(_hwnd, out rect) &&
                (rect.Right - rect.Left) >= 200 &&
                (rect.Bottom - rect.Top) >= 200)
                return true;
            _hwnd = IntPtr.Zero;
            if (!Refresh()) return false;
            return Native.GetWindowRect(_hwnd, out rect);
        }

        public static bool IsForeground()
        {
            return _hwnd != IntPtr.Zero && Native.GetForegroundWindow() == _hwnd;
        }

        /// <summary>列表区的可视矩形，用于「没定位到行时把按钮放在迅雷里的固定位置」。</summary>
        public static bool TryGetListRect(Config cfg, out int x, out int y, out int w, out int h)
        {
            x = y = w = h = 0;
            Native.RECT win;
            if (!TryGetRect(out win)) return false;
            GetListRect(win, cfg, out x, out y, out w, out h);
            return w >= 300 && h >= 100;
        }

        public static void GetListRect(Native.RECT win, Config cfg, out int x, out int y, out int w, out int h)
        {
            x = (int)(win.Left + cfg.ListLeftFrac * (win.Right - win.Left));
            y = (int)(win.Top + 150);
            w = (int)(win.Right - 20 - x);
            h = (int)(win.Bottom - 40 - y);
        }

        /// <summary>
        /// 靠「亮像素文字带」定位行：不依赖颜色（选中底色和列表底色只差几个灰阶）。
        /// 锚点 = 鼠标位置；候选带里取最靠左的（每行最左是文件夹图标，只有标题带包含它）。
        /// </summary>
        public static RowRect FindSelectedRow(int listX, int listY, int listW, int listH)
        {
            Native.POINT cur;
            Native.GetCursorPos(out cur);
            int anchor = cur.Y - listY;
            int yFrom = Math.Max(0, anchor - 150);
            int yTo = Math.Min(listH - 1, anchor + 150);

            var grab = ScreenGrab.Take(listX, listY, listW, listH);
            var B = grab.Pixels;
            int S = grab.Stride, W = grab.Width, H = grab.Height;

            var bands = new List<int[]>();
            int run = -1, runMinX = 0, runMaxX = 0, runMaxX2 = 0;
            for (int y = yFrom; y <= yTo; y++)
            {
                int cnt = 0, mn = int.MaxValue, mx = -1, mx2 = -1;
                if (y < H)
                {
                    int off = y * S;
                    for (int x = 0; x < W; x += 3)
                    {
                        int i = off + x * 4;
                        int lum = (B[i + 2] * 30 + B[i + 1] * 59 + B[i] * 11) / 100;
                        if (lum <= 135) continue;
                        cnt++;
                        if (x < mn) mn = x;
                        if (x > mx) mx = x;
                        // 标题右边界只看左侧这一段：每行右侧的播放/下载图标和标题同高，
                        // 会把边界拉到最右边
                        if (x <= 900 && x > mx2) mx2 = x;
                    }
                }
                if (cnt > 4)
                {
                    if (run < 0) { run = y; runMinX = mn; runMaxX = mx; runMaxX2 = mx2; }
                    else
                    {
                        if (mn < runMinX) runMinX = mn;
                        if (mx > runMaxX) runMaxX = mx;
                        if (y - run < 12 && mx2 > runMaxX2) runMaxX2 = mx2;
                    }
                }
                else if (run >= 0)
                {
                    if (y - run >= 10) bands.Add(new[] { run, y, (run + y) / 2, runMinX, runMaxX, runMaxX2 });
                    run = -1;
                }
            }

            if (bands.Count == 0) return null;
            int[] best = null; int bestD = 0;
            foreach (var b in bands)
            {
                int d = Math.Abs(b[2] - anchor);
                if (d > 110) continue;
                if (best == null || b[3] < best[3] || (b[3] == best[3] && d < bestD)) { best = b; bestD = d; }
            }
            if (best == null) return null;

            int rowBottom = listY + best[1] + 120;
            foreach (var b in bands)
            {
                if (b[0] > best[0] + 20) { rowBottom = listY + b[0] - 20; break; }
            }
            int rowTop = listY + best[0] - 20;

            return new RowRect
            {
                TitleTop = listY + best[0],
                TitleBottom = listY + best[1],
                TitleLeft = listX + best[3],
                TitleRight = listX + best[5],
                X = listX + best[3],
                Y = rowTop,
                W = best[4] - best[3],
                H = rowBottom - rowTop,
                ListX = listX, ListY = listY, ListW = listW, ListH = listH
            };
        }
    }

}
