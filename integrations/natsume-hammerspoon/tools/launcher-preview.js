'use strict';
(async () => {
  const skin = document.createElement('style');
  skin.textContent = ` html,body{height:auto;overflow:auto}
 body{background:#0b0d0c;padding:16px;font:12px "Helvetica Neue",sans-serif;color:#9fb8a4}
 body.light{background:#d8d1c1;color:#2f5245}
 .bar{display:flex;gap:8px;margin-bottom:16px}
 .bar button{font:700 11px/1 "Helvetica Neue",sans-serif;letter-spacing:.08em;padding:6px 10px;border:2px solid currentColor;background:transparent;color:inherit}
 #log{margin-top:12px;font:12px/1.5 "SF Mono",Menlo,monospace;white-space:pre-wrap}
`;
  document.head.append(skin);
  const bar = document.createElement('div');
  bar.className = 'bar';
  bar.innerHTML = '<button id="dark">夜</button><button id="light">日</button><button id="fresh">没有记录</button><button id="again">收起再呼出</button>';
  document.body.prepend(bar);
  const logger = document.createElement('div');
  logger.id = 'log';
  document.body.append(logger);
  const css = document.createElement('link');
  css.rel = 'stylesheet';
  css.href = '../launcher-color/part.css';
  document.head.append(css);
  for (const part of ['launcher-browser', 'launcher-clipboard', 'launcher-color']) {
    await new Promise((resolve, reject) => {
      const script = document.createElement('script');
      script.src = '../' + part + '/part.js';
      script.onload = resolve;
      script.onerror = () => reject(new Error('启动器预览不能加载 ' + script.src));
      document.head.append(script);
    });
  }
  const names = ['Arc','Calculator 计算器','Calendar 日历','ChatGPT','Claude','FaceTime','Google Chrome','Kimi','Magnet','Mail 邮件','Maps 地图','Notes 备忘录','Notion','Safari','Warp','SampleChat 示例信使','WhatsApp','Microsoft Word','Xcode',
    'Activity Monitor 活动监视器','Pages 文稿','Visual Studio Code','System Settings 系统设置','Finder 访达','Preview 预览','Photos 照片','Music 音乐','Terminal 命令行','Keynote 讲演','Numbers 表格','App Store','Font Book 字体册','Disk Utility 磁盘工具','Screenshot 截屏','Reminders 提醒事项','Weather 天气','Shortcuts 快捷指令'];
  const apps = names.map(n => ({ path: '/Applications/' + n.split(' ')[0] + '.app', name: n }));
  apps.push({ path: '/Applications/哔哩哔哩.app', name: '哔哩哔哩', alias: 'bilibili blbl bili' });   // 只有中文名，靠别名搜
  const now = Date.now() / 1000;
  const usage = {};
  ['Warp','Claude','Arc','Notion','Xcode','WeChat'].forEach((n, i) => usage['/Applications/' + n + '.app'] = { n: 10 - i, t: now - i * 600 });
  let theme = 'dark';
  const open = (u) => launcher.open({ theme, ime: 'ABC', running: ['/Applications/Safari.app','/Applications/Warp.app','/Applications/Mail.app'], usage: u });
  const tabs = [
    {b:'Arc', w:1, i:1, title:'Linear · 我的任务', url:'https://linear.app/natsume/my-issues/assigned'},
    {b:'Chrome', w:7, i:2, title:'Linear API 文档 · Authentication', url:'https://developers.linear.app/docs/graphql/working-with-the-graphql-api'},
    {b:'Arc', w:1, i:2, title:'主题 · 示例', url:'https://docs.example.com/appearance/themes'},
    {b:'Safari', w:3, i:1, title:'Hammerspoon docs: hs.webview', url:'https://www.hammerspoon.org/docs/hs.webview.html'},
    {b:'Arc', w:1, i:3, title:'仓库说明 · 示例', url:'https://example.com/project/notes'},
    {b:'Chrome', w:7, i:1, title:'Workplace 设置', url:'https://workplace.example.com/settings'},
    {b:'Safari', w:3, i:2, title:'哔哩哔哩 (゜-゜)つロ 干杯~', url:'https://www.bilibili.com/'},
    {b:'Arc', w:2, i:1, title:'Claude', url:'https://claude.ai/new'},
  ];
  const T = Math.floor(Date.now() / 1000);
  const long = Array.from({ length: 40 }, (_, i) => 'line ' + (i + 1) + ': echo "纸墨启动器第 ' + (i + 1) + ' 行"').join('\n');
  const clips = [
    { id: '1', kind: 'text', text: 'ssh demo@example.test \\\n  -L 8080:localhost:8080 \\\n  -o ServerAliveInterval=60', len: 70, lines: 3, src: '/Applications/Claude.app', app: 'Claude', t: T - 120 },
    { id: '2', kind: 'text', text: '上服务器前先确认 ssh 密钥已经加进去了', len: 20, lines: 1, src: '/Applications/Claude.app', app: 'Claude', t: T - 3600 },
    { id: '3', kind: 'text', text: long, len: long.length, lines: 40, src: '/Applications/Warp.app', app: 'Warp', t: T - 7200 },
    { id: '4', kind: 'image', w: 1280, h: 720, src: '/Applications/Arc.app', app: 'Arc', t: T - 90000 },
    { id: '5', kind: 'text', text: 'https://docs.github.com/en/authentication/connecting-to-github-with-ssh', len: 70, lines: 1, src: '/Applications/Arc.app', app: 'Arc', t: T - 93000 },
    { id: '6', kind: 'file', files: ['/Users/preview/Documents/报告.pdf', '/Users/preview/Documents/附录.pdf'], text: '/Users/preview/Documents/报告.pdf\n/Users/preview/Documents/附录.pdf', len: 60, lines: 2, src: '/System/Library/CoreServices/Finder.app', app: 'Finder', t: T - 200000 },
  ];
  launcher.setApps(apps); launcher.setTabs(tabs); launcher.setClips(clips); open(usage);
  document.getElementById('dark').onclick = () => { theme = 'dark'; document.body.classList.remove('light'); open(usage); };
  document.getElementById('light').onclick = () => { theme = 'light'; document.body.classList.add('light'); open(usage); };
  document.getElementById('fresh').onclick = () => open({});
  document.getElementById('again').onclick = () => { launcher.close(); setTimeout(() => open(usage), 400); };
  const log = document.getElementById('log');
  const orig = console.log;
  console.log = (...a) => { orig(...a); log.textContent = a.map(x => typeof x === 'string' ? x : JSON.stringify(x)).join(' ') + '\n' + log.textContent; };

  // 对照页用：?q=打的字 &color=色值 &down=往下几行 &bare=1 只留启动器
  (() => {
    const P = new URLSearchParams(location.search);
    if (P.has('bare')) { document.querySelector('.bar').style.display = 'none'; document.getElementById('log').style.display = 'none'; document.body.style.padding = '12px'; }
    const T = Math.floor(Date.now() / 1000);
    if (P.has('color')) launcher.open({ theme: 'dark', color: P.get('color'), colors: [{ hex: '#2F5245', t: T - 60 }, { hex: '#F4ECDC', t: T - 3600 }] });
    else if (P.has('q')) { const q = document.getElementById('q'); q.value = P.get('q'); q.dispatchEvent(new Event('input')); }
    const d = +(P.get('down') || 0);
    for (let i = 0; i < d; i++) document.dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowDown', bubbles: true }));
  })();
})().catch(error => { console.error(error); document.getElementById("log").textContent = error.message; });
