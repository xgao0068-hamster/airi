// 读「谁在放、放的什么」，player.lua 用 osascript -l JavaScript 在后台跑它，结果是一行 JSON。
// 三个来源，都是系统自带的，不装东西：
// mr：系统「正在播放」（MediaRemote 私有框架的 MRNowPlayingRequest）。只报最近一个在放的应用，网易云音乐、网页应用视频都会报，
//     带歌名歌手专辑。macOS 15.4 以后第三方程序读不到，osascript 是苹果自己签的，还读得到（2026-10-30 实测）。
// music：「音乐」自己的 AppleScript。没开就不碰它（碰了会把它打开）。
// netease：网易云音乐开没开。Hammerspoon 自己也能查，但 hs -c 卡住的那几秒里它的应用列表会是空的（10-30 测到过），这里再报一次。
// audio：pmset 里 coreaudiod 替谁开着 audio-out（真在出声的进程），加网易云音乐自己那条「is playing music」；
//        mr 只报一个，网易云音乐和视频同时放时靠这个补。
ObjC.import('Foundation');

function nowPlaying() {
  const fw = $.NSBundle.bundleWithPath('/System/Library/PrivateFrameworks/MediaRemote.framework/');
  if (!fw || !fw.load) return null;
  const R = fw.classNamed('MRNowPlayingRequest');
  if (!R) return null;
  const out = { playing: !!R.localIsPlaying };
  const p = R.localNowPlayingPlayerPath;
  if (p && p.client) out.client = ObjC.unwrap(p.client.bundleIdentifier) || null;
  // 报上来的应用现在开没开、叫什么（player.lua 认「别的应用」用；Hammerspoon 在 hs -c 卡着时自己查应用列表会是空的，11-07）
  if (out.client) {
    ObjC.import('AppKit');
    const apps = $.NSRunningApplication.runningApplicationsWithBundleIdentifier(out.client);
    out.clientRunning = apps.count > 0;
    if (apps.count > 0) out.clientName = ObjC.unwrap(apps.objectAtIndex(0).localizedName) || null;
  }
  const item = R.localNowPlayingItem;
  const info = item ? item.nowPlayingInfo : null;
  if (info) {
    const get = (k) => { const v = info.valueForKey('kMRMediaRemoteNowPlayingInfo' + k); return v ? ObjC.unwrap(v) : null; };
    out.title = get('Title');
    out.artist = get('Artist');
    out.album = get('Album');
  }
  return out;
}

function music() {
  const m = Application('Music');
  if (!m.running()) return { running: false };
  const out = { running: true, state: String(m.playerState()) };
  try {
    const t = m.currentTrack;
    out.title = t.name(); out.artist = t.artist(); out.album = t.album();
  } catch (e) {}
  return out;
}

function audio() {
  const sh = Application.currentApplication();
  sh.includeStandardAdditions = true;
  const txt = sh.doShellScript('/usr/bin/pmset -g assertions');
  const out = { netease: /NetEase CloudMusic is playing music/.test(txt), procs: [] };
  // 一段 coreaudiod 的断言：名字一行，下面 Created for PID 和 Resources 各一行
  const re = /Created for PID: (\d+)\.\s*Resources: ([^\n]*)/g;
  const pids = [];
  let m;
  while ((m = re.exec(txt))) if (/audio-out/.test(m[2])) pids.push(m[1]);
  if (pids.length) {
    try { out.procs = sh.doShellScript('/bin/ps -o comm= -p ' + pids.join(',')).split(/\r?\n/).filter(Boolean); } catch (e) {}
  }
  return out;
}

// errno：NatsumeAIRI 的启动器靠它认「没给权限」（-1743）
function safe(f) { try { return f(); } catch (e) { return { err: String(e), errno: e.errorNumber }; } }

function run() {
  return JSON.stringify({ mr: safe(nowPlaying), music: safe(music), audio: safe(audio),
    netease: safe(() => ({ running: Application('com.netease.163music').running() })) });
}
