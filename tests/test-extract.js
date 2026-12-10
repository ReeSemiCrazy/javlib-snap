// 抽出 javlib-float.js 里的番号提取逻辑跑真实样本
const fs = require('fs');
const path = require('path');
const src = fs.readFileSync(path.join(__dirname, '..', 'browser', 'javlib-float.user.js'), 'utf8');
const start = src.indexOf('const UNIT_WORDS');
const end = src.indexOf('/* ---------------- 悬浮按钮');
if (start < 0 || end < 0) { console.error('marker not found'); process.exit(1); }
eval(src.slice(start, end));

const cases = [
  ['MARR-014', 'MARR-014'],
  ['ABP999', 'ABP-999'],
  ['SSIS.001', 'SSIS-001'],
  ['[HD/720p]\tMUDR-346 クラスメイトの chinese girls together', 'MUDR-346'],
  ['magnet:?xt=urn:btih:29cd1f170f8f938f61a34111192e9d5257a1c8b1&dn=%5BHD%20720p%5D%20KV-328%20%E3%81%8A%E3%81%97%E3%82%83%E3%81%88', 'KV-328'],
  ['magnet:?xt=urn:btih:2b65&dn=%5BHD%2F720p%5D%09MUDR-346%20%E3%82%AF%E3%83%A9%E3%82%B9', 'MUDR-346'],
  ['FC2-PPV-1234567', 'FC2-PPV-1234567'],
  ['fc2 ppv 9876543', 'FC2-PPV-9876543'],
  ['SVCAO-031', 'SVCAO-031'],
  ['AI成人短剧合集·现代篇', null],
  ['8.8 MB/s 共 1 项 2026-09-29 13:44:22 1.1GB 2GB/2.6GB TMY-016', 'TMY-016'],
  ['已下载 0/1 项 剩余 00:18:58 1.2MB/s', null],
  ['随便一段没有番号的中文文本，用来测试不要乱匹配', null],
  ['[720P][MP4] HEYZO-1234 新作', 'HEYZO-1234'],
  ['abp-1', null], // 只有 1 位数字，按噪声过滤（真实番号都是 2 位以上）
  ['[HD720p][X264] ABC-123', 'ABC-123'], // 不能把 720p 里的 HD720 当番号
  ['XYZABC123', null], // 不能在长串里截出 ABC123
  ['[1080P] MIAE-001 55GB', 'MIAE-001'],
  ['videofile.mp4 ABP-999 1080p', 'ABP-999'],
];

let fail = 0;
for (const [input, want] of cases) {
  const got = extractCode(input);
  const ok = got === want;
  if (!ok) fail++;
  console.log((ok ? 'PASS' : 'FAIL') + '  ' + JSON.stringify(input).slice(0, 70) +
    '  ->  ' + JSON.stringify(got) + (ok ? '' : '   want ' + JSON.stringify(want)));
}
console.log(fail === 0 ? '\nALL PASS (' + cases.length + ')' : '\n' + fail + ' FAILED');
