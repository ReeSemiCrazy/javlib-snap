// ==UserScript==
// @name         JavLib 悬浮查询 · 选中番号出按钮
// @namespace    javlib-float
// @version      1.0.0
// @description  页面里选中任意文字（含番号的文件名/标题），旁边弹出悬浮按钮，点一下直接跳到 javlibrary 对应条目页。
// @author       -
// @match        *://*/*
// @grant        GM_registerMenuCommand
// @run-at       document-idle
// ==/UserScript==

(function () {
  'use strict';

  /* ---------------- 配置 ---------------- */
  const CFG_KEY = 'javlibFloatCfg';
  const DEFAULT_CFG = {
    domain: 'www.javlibrary.com', // javlibrary 域名
    langPath: 'cn',               // cn / ja / en
    hotkey: 'Alt+J',              // 有选区时直接打开
    maxTextLen: 240,              // 超过这个长度的选区不处理
  };

  function loadCfg() {
    try {
      return Object.assign({}, DEFAULT_CFG, JSON.parse(localStorage.getItem(CFG_KEY) || '{}'));
    } catch (e) {
      return Object.assign({}, DEFAULT_CFG);
    }
  }
  function saveCfg(patch) {
    const cfg = Object.assign(loadCfg(), patch);
    localStorage.setItem(CFG_KEY, JSON.stringify(cfg));
    return cfg;
  }
  let cfg = loadCfg();

  /* ---------------- 番号提取（规则与 Jav老司机 js.txt 的 getAvCode 一致） ---------------- */
  // 单位/噪声词：形如 XX99 但不是番号
  const UNIT_WORDS = new Set([
    'GB', 'MB', 'KB', 'TB', 'MP', 'FPS', 'HZ', 'DB', 'MS', 'PX', 'CM', 'MM',
    'KG', 'ML', 'TV', 'PC', 'CD', 'DVD', 'VHS', 'USB', 'SIM', 'LED', 'LCD', 'SVIP',
  ]);

  function normalizeNum(num) {
    let s = num;
    if (s.length > 3) {
      const stripped = s.replace(/^0+/, '');
      s = stripped.length === 0 ? s : stripped;
    }
    if (s.length < 3) s = String('000' + s).slice(-3);
    return s;
  }

  function formatCode(letters, num) {
    const L = letters.toUpperCase();
    if (UNIT_WORDS.has(L)) return null;
    if (!/^\d+$/.test(num)) return null;
    return L + '-' + normalizeNum(num);
  }

  /**
   * 从任意文本里提取番号。
   * 支持：MARR-014 / ABP999 / SSIS.001 / [HD720p] MUDR-346 xxx / 磁力链接 dn= 参数 / 中英混排
   */
  function extractCode(raw) {
    if (!raw) return null;
    let text = String(raw);

    // 磁力/ed2k/thunder 链接：优先取 dn= 里的显示名
    const dnMatch = text.match(/[?&]dn=([^&\s]+)/i);
    if (dnMatch) {
      try {
        text = decodeURIComponent(dnMatch[1]);
      } catch (e) { /* 保持原样 */ }
    }
    // 去掉扩展名（只去字母扩展名，避免把 SSIS.001 的 .001 当扩展名）
    text = text.replace(/\.[A-Za-z]{1,5}\b/g, ' ');
    text = text.replace(/[\r\n\t]+/g, ' ');
    text = text.replace(/[|/\\]+/g, ' ');

    // FC2 特例
    const fc2 = text.match(/FC2[\s\-_]*PPV[\s\-_]*(\d{5,9})/i);
    if (fc2) return 'FC2-PPV-' + fc2[1];

    // 通用：2~5 个字母 + 可选分隔符 + 2~7 位数字
    //   前视：数字后面不能再跟字母（排除 [HD720p] 里的 720p）
    //   后视：字母前面不能再是字母数字（避免 XYZABC123 里截出 ABC123）
    //   上限 5 位字母：番号前缀实际都是 2~5 位（ABP/MUDR/MARR/HEYZO...），
    //   放宽会把哈希类随机串当番号 —— 错判比漏判危险
    //   已知局限：KIN8T 这类含数字的厂牌、10MUSUME/PACOPACOMAMA 这类超长前缀不识别
    const re = /(?<![A-Za-z0-9])([A-Za-z]{2,5})[\s\-_.]?([0-9]{2,7})(?![A-Za-z])/g;
    let m;
    let fallback = null;
    while ((m = re.exec(text)) !== null) {
      const code = formatCode(m[1], m[2]);
      if (!code) continue;
      if (fallback === null) fallback = code;
      // 有明确分隔符的更可信，优先返回
      if (/[\-_.]/.test(m[0])) return code;
    }
    return fallback;
  }

  /* ---------------- 悬浮按钮 ---------------- */
  const BTN_ID = '__javlib_float_btn__';
  let btn = null;
  let hideTimer = null;

  function ensureBtn() {
    if (document.getElementById(BTN_ID)) return;
    btn = document.createElement('div');
    btn.id = BTN_ID;
    btn.textContent = 'JAV 查询';
    btn.setAttribute('role', 'button');
    btn.setAttribute('title', '点击跳转到 javlibrary');
    const s = document.createElement('style');
    s.textContent = `
      #${BTN_ID} {
        position: fixed; z-index: 2147483647;
        padding: 6px 12px; border-radius: 6px;
        background: #1c9c50; color: #fff;
        font: 600 13px/1.4 -apple-system, "Segoe UI", "Microsoft YaHei", sans-serif;
        box-shadow: 0 4px 14px rgba(0,0,0,.35);
        cursor: pointer; user-select: none; white-space: nowrap;
        pointer-events: auto;   /* 有些页面/脚本会全局设 pointer-events:none */
        transition: transform .08s ease, background .15s ease;
      }
      #${BTN_ID}:hover { background: #17a75a; transform: translateY(-1px); }
      #${BTN_ID} .code { font-weight: 800; margin-left: 6px; }
      #${BTN_ID} .dim { opacity: .8; font-weight: 400; margin-left: 6px; font-size: 12px; }
    `;
    document.documentElement.appendChild(s);
    document.documentElement.appendChild(btn);
    // 这里只负责建 DOM；点击激活的监听器统一在文件末尾挂载，
    // 千万别在这里再挂一份 click —— 一次点击会开两个标签页
    btn.addEventListener('mousedown', (e) => e.preventDefault());
  }

  function buildUrl(code) {
    const domain = String(cfg.domain).replace(/^https?:\/\//, '').replace(/\/+$/, '');
    const lang = String(cfg.langPath || 'cn').replace(/^\/+|\/+$/g, '') || 'cn';
    return `https://${domain}/${lang}/vl_searchbyid.php?keyword=${encodeURIComponent(code)}`;
  }

  function onClick() {
    if (!btn || !btn.dataset.code) return;
    const code = btn.dataset.code;
    hide();
    window.open(buildUrl(code), '_blank', 'noopener');
  }

  function hide() {
    if (btn) btn.style.display = 'none';
  }

  // 事件目标是不是我们自己的按钮（含内部元素）
  function isOurButton(t) {
    return !!(btn && t && (t === btn || btn.contains(t)));
  }

  function showFor(sel, rect) {
    ensureBtn();
    // 每次显示都把自己挪到 body 最后：z-index 相同时，后面的元素盖前面的，
    // 这样别的悬浮控件（同样用极大 z-index）就不容易压住我们
    const host = document.body || document.documentElement;
    if (btn.parentNode !== host) host.appendChild(btn);
    const code = extractCode(sel.toString());
    if (!code) { hide(); return; }

    btn.dataset.code = code;
    // 用 textContent 拼装，不走 innerHTML
    btn.textContent = '';
    btn.appendChild(document.createTextNode('JAV '));
    const c = document.createElement('span');
    c.className = 'code';
    c.textContent = code;
    btn.appendChild(c);
    const d = document.createElement('span');
    d.className = 'dim';
    d.textContent = cfg.langPath;
    btn.appendChild(d);

    // 先显示再量尺寸，然后夹到视口内
    btn.style.display = 'block';
    const bw = btn.offsetWidth;
    const bh = btn.offsetHeight;
    const margin = 8;
    let left = rect.left + rect.width / 2 - bw / 2;
    let top = rect.bottom + margin;
    if (top + bh > window.innerHeight - 4) top = Math.max(4, rect.top - bh - margin);
    left = Math.min(Math.max(4, left), window.innerWidth - bw - 4);
    top = Math.min(Math.max(4, top), window.innerHeight - bh - 4);
    btn.style.left = left + 'px';
    btn.style.top = top + 'px';
  }

  function currentRect() {
    const sel = window.getSelection();
    if (!sel || sel.isCollapsed || sel.rangeCount === 0) return null;
    const text = sel.toString().trim();
    if (!text || text.length > cfg.maxTextLen) return null;
    // 必须有实际可见的选区矩形
    const rects = sel.getRangeAt(0).getClientRects();
    let rect = null;
    for (const r of rects) {
      if (r.width > 2 && r.height > 2) { rect = r; break; }
    }
    if (!rect) rect = sel.getRangeAt(0).getBoundingClientRect();
    return { text, rect };
  }

  let debounce = null;
  function scheduleCheck() {
    clearTimeout(debounce);
    debounce = setTimeout(check, 60);
  }

  function check() {
    const info = currentRect();
    if (!info) { hide(); return; }
    showFor(info.text, info.rect);
  }

  /* ------------------------------------------------------------------
     事件绑定（这里以前有个 bug：document 捕获阶段的 mousedown 会先把按钮
     隐藏掉，按钮自己就永远收不到 click，看起来就是"点不动"）
     ------------------------------------------------------------------ */
  let pendingMouse = false;

  // 激活去重：mouseup 先于 click 触发，两者只算一次
  let lastActivate = 0;
  function activate(e) {
    if (e) { e.preventDefault(); e.stopPropagation(); }
    const now = Date.now();
    if (now - lastActivate < 600) return;
    lastActivate = now;
    onClick();
  }

  ensureBtn();   // 立即建好按钮，否则监听器挂不上去
  if (btn) {
    // stopPropagation 挡住别的脚本挂在 document 上的冒泡监听
    btn.addEventListener('mousedown', (e) => { e.preventDefault(); e.stopPropagation(); });
    btn.addEventListener('mouseup', activate);
    btn.addEventListener('click', activate);
  }

  document.addEventListener('mousedown', (e) => {
    if (isOurButton(e.target)) return;   // 点自己时不隐藏
    pendingMouse = true;
    hide();
  }, true);

  document.addEventListener('mouseup', (e) => {
    if (isOurButton(e.target)) return;
    pendingMouse = false;
    scheduleCheck();
  }, true);

  document.addEventListener('keyup', (e) => {
    if (isOurButton(e.target)) return;
    scheduleCheck();
  }, true);

  document.addEventListener('selectionchange', () => { if (!pendingMouse) scheduleCheck(); });
  window.addEventListener('scroll', () => { const i = currentRect(); if (i) showFor(i.text, i.rect); else hide(); }, true);
  window.addEventListener('resize', hide);
  window.addEventListener('blur', hide);

  document.addEventListener('keydown', (e) => {
    if (e.key === 'Escape') { hide(); return; }
    if (e.altKey && !e.ctrlKey && !e.metaKey && (e.key === 'j' || e.key === 'J')) {
      const i = currentRect();
      if (i) {
        e.preventDefault();
        const code = extractCode(i.text);
        if (code) window.open(buildUrl(code), '_blank', 'noopener');
      }
    }
  }, true);

  /* ---------------- 菜单：改域名 ---------------- */
  if (typeof GM_registerMenuCommand === 'function') {
    GM_registerMenuCommand('设置 javlib 域名 / 语言', () => {
      const d = prompt('javlibrary 域名（不含 https://）', cfg.domain);
      if (d) {
        const l = prompt('语言路径（cn / ja / en）', cfg.langPath);
        cfg = saveCfg({ domain: d.trim(), langPath: (l || cfg.langPath).trim() });
        alert('已保存：' + cfg.domain + ' / ' + cfg.langPath);
      }
    });
  }
})();
