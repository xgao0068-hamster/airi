'use strict';
// 网页参考图：无头 Chrome 里用真的 render.js（WebGLRenderer）画转储里的同一组绘制项，存 <序号>.rgba（预乘、行从上到下）。
// 绘制项从转储直接还原成类型数组交给 render(items, view)，不经引擎重算，保证两边输入逐字节相同。
// 用法：node web-compare.cjs <转储目录> <输出目录>
//   环境变量 FRESH=1：每帧新建 WebGLRenderer（默认整组共用一个，和宿主一样）
//   环境变量 GL=swiftshader（默认，软件光栅、确定性，和 像素指纹.cjs 相同）| metal（ANGLE-Metal，用本机 GPU）
const fs = require('fs'), path = require('path');
const 依赖 = process.env.PLAYWRIGHT_CORE_PATH || 'playwright-core';
const { chromium } = require(依赖);
const 引擎目录 = process.env.ENGINE || path.resolve(__dirname, '../../../hammerspoon/plugins/动作引擎');
const [, , 转储, 输出] = process.argv;
if (!转储 || !输出) { console.error('用法：node web-compare.cjs <转储目录> <输出目录>'); process.exit(2) }
const GL = process.env.GL || 'swiftshader';
const 清单 = JSON.parse(fs.readFileSync(path.join(转储, '帧.json'), 'utf8'));
fs.mkdirSync(输出, { recursive: true });
(async () => {
  const args = ['--allow-file-access-from-files'];
  if (GL === 'swiftshader') args.push('--use-angle=swiftshader', '--enable-unsafe-swiftshader');
  else args.push('--use-angle=metal', '--enable-gpu', '--ignore-gpu-blocklist');
  const b = await chromium.launch({ executablePath: '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome', headless: true, args });
  const page = await b.newPage({ viewport: { width: 600, height: 600 }, deviceScaleFactor: 1 });
  const 错 = []; page.on('pageerror', e => 错.push(e.message)); page.on('console', m => { if (m.type() === 'error') 错.push(m.text()) });
  const 页 = path.join(path.resolve(输出), '__空页.html');
  fs.writeFileSync(页, '<!doctype html><meta charset=utf-8><body style="margin:0;background:transparent"></body>');
  await page.goto('file://' + 页);
  const 顺序 = JSON.parse(fs.readFileSync(path.join(引擎目录, '顺序.json'), 'utf8'));
  for (const f of 顺序) await page.evaluate(fs.readFileSync(path.join(引擎目录, f), 'utf8'));
  // 图：file:// 直接给 Image（和宿主一样由网页应用解码）
  const 图 = Object.fromEntries(Object.entries(清单.image).map(([k, v]) => ['file://' + path.resolve(转储, v), k]));
  const 信息 = await page.evaluate(async 图 => {
    const canvas = document.createElement('canvas'); document.body.append(canvas);
    const r = new NatsumeMotion.WebGLRenderer(canvas, {});
    await Promise.all(Object.entries(图).map(([url, p]) => new Promise((ok, no) => { const im = new Image(); im.onload = async () => { await im.decode(); r.images.set(p, im); ok() }; im.onerror = () => no(Error('图加载失败 ' + p)); im.src = url })));
    window.__r = r; window.__c = canvas;
    const gl = r.gl, dbg = gl.getExtension('WEBGL_debug_renderer_info');
    return { renderer: dbg ? gl.getParameter(dbg.UNMASKED_RENDERER_WEBGL) : gl.getParameter(gl.RENDERER), samples: gl.getParameter(gl.SAMPLES), stencil: gl.getParameter(gl.STENCIL_BITS), depth: gl.getParameter(gl.DEPTH_BITS) };
  }, 图);
  console.error('WebGL：', JSON.stringify(信息));
  const 结果 = [];
  for (let i = 0; i < 清单.frame.length; i++) {
    const f = 清单.frame[i], bin = fs.readFileSync(path.join(转储, f.bin)).toString('base64');
    const r = await page.evaluate(({ f, bin, fresh }) => {
      if (fresh) { // 每帧新建渲染器（GL 状态不跨帧）；图沿用
        const old = window.__r, imgs = new Map(old.images); old.dispose(); window.__c.remove();
        const c2 = document.createElement('canvas'); document.body.append(c2); window.__c = c2; window.__r = new NatsumeMotion.WebGLRenderer(c2, {}); for (const [k, v] of imgs) window.__r.images.set(k, v);
      }
      const raw = Uint8Array.from(atob(bin), c => c.charCodeAt(0)).buffer;
      const items = f.items.map(it => {
        const o = { slot: it.slot, key: it.key, type: it.type, image: it.image, opacity: it.opacity };
        for (const [k, [ty, off, n]] of Object.entries(it.array)) o[k] = ty === 'f32' ? new Float32Array(raw.slice(off, off + n * 4)) : new Uint16Array(raw.slice(off, off + n * 2));
        if (it.image2) { o.image2 = it.image2; o.blend = it.blend }
        if (it.backImage) o.backImage = it.backImage;
        if (it.projected) { o.projected = true; o.depthRange = it.depthRange }
        if (it.dynamic) o.dynamic = true;
        return o;
      });
      const stats = window.__r.render(items, f.view), gl = window.__r.gl, c = window.__c, w = c.width, h = c.height, glError = gl.getError();
      if (glError) stats.glError = glError;
      const px = new Uint8Array(w * h * 4); gl.readPixels(0, 0, w, h, gl.RGBA, gl.UNSIGNED_BYTE, px);
      // GL 行从下到上 → 翻成从上到下
      const out = new Uint8Array(w * h * 4); for (let y = 0; y < h; y++) out.set(px.subarray((h - 1 - y) * w * 4, (h - y) * w * 4), y * w * 4);
      let s = ''; for (let k = 0; k < out.length; k += 0x8000) s += String.fromCharCode.apply(null, out.subarray(k, k + 0x8000));
      return { w, h, data: btoa(s), stats };
    }, { f, bin, fresh: !!process.env.FRESH });
    const stem = String(i).padStart(3, '0');
    fs.writeFileSync(path.join(输出, stem + '.rgba'), Buffer.from(r.data, 'base64'));
    结果.push({ 序号: stem, 名: f.name, 宽: r.w, 高: r.h, 统计: r.stats });
    console.error(stem, f.name, r.w + '×' + r.h, '绘制', r.stats.drawCalls, '三角', r.stats.triangles, r.stats.glError ? 'GL 错误 ' + r.stats.glError : '');
  }
  fs.writeFileSync(path.join(输出, '清单.json'), JSON.stringify({ GL, 信息, 页面错误: 错, 帧: 结果 }, null, 1));
  fs.unlinkSync(页);
  if (错.length) console.error('页面错误：', 错);
  await b.close();
})().catch(e => { console.error(e); process.exit(1) });
