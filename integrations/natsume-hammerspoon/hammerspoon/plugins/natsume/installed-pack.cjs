'use strict';
const fs = require('node:fs');
const path = require('node:path');

// 和桌面共用配置中的单入口包路径。其他离线测试可以单独运行。
function installedPack({ skipPointer = false, optional = false } = {}) {
  const config = fs.readFileSync(path.join(__dirname, 'natsume.lua'), 'utf8');
  const relative = config.match(/^\s*modulePack\s*=\s*"([^"]+)"/m)?.[1];
  if (!relative) throw Error('桌面配置缺少动作包路径');
  const root = process.env.NATSUME_ASSETS_ROOT;
  if (!process.env.NATSUME_PACK && !root) {
    if (optional) return null;
    if (skipPointer) {
      console.log('  跳过素材：公开快照不附带骨骼包');
      process.exit(77);
    }
    throw Error('请用 NATSUME_ASSETS_ROOT 或 NATSUME_PACK 指定实机素材');
  }
  const file = process.env.NATSUME_PACK || path.join(root, relative);
  if (!fs.existsSync(file)) {
    if (optional) return null;
    const version = path.dirname(file);
    const manifest = path.join(version, '组装清单.json');
    if (skipPointer && !process.env.NATSUME_PACK && fs.existsSync(manifest)) {
      // CI 的干净检出只有清单和图片指针。图片已经展开时，缺宿主仍须报错。
      const refs = JSON.parse(fs.readFileSync(manifest, 'utf8')).顺序;
      for (const [kind, sha] of refs) {
        if (kind !== '图片' || !/^[0-9a-f]{64}$/.test(sha)) continue;
        const png = path.join(version, '../分件/图片', sha + '.png');
        if (fs.statSync(png).size < 200 &&
            fs.readFileSync(png, 'utf8').split('\n').includes('oid sha256:' + sha)) {
          console.log('  跳过素材：当前组装清单引用的图片仍是 Git LFS 指针 ' + png);
          process.exit(77);
        }
      }
    }
    throw Error('缺少桌面动作包 ' + file);
  }
  const fd = fs.openSync(file, 'r');
  try {
    const head = Buffer.alloc(48);
    fs.readSync(fd, head);
    if (head.toString('utf8').startsWith('version https://git-lfs.github.com/spec/v1')) {
      if (optional) return null;
      const reason = '桌面动作包仍为 Git LFS 指针 ' + file + '（请下载 Git LFS 素材）';
      if (skipPointer) {
        console.log('  跳过素材：' + reason);
        process.exit(77);
      }
      throw Error(reason);
    }
    return file;
  } finally {
    fs.closeSync(fd);
  }
}

module.exports = installedPack;
// 仅供整份都需要素材的 spec 在执行断言之前调用。真机验收仍要求实包。
module.exports.forAssetSpec = () => installedPack({ skipPointer: process.env.ZHIMO_WHITEBOX === '1' });
