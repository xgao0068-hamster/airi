//! natsume-render
//!   natsume-render --socket <路径> [--shell]   正式：在 Unix 域套接字上收发协议行，外壳（页面状态机、气泡、输入……）在渲染器里，
//!                                       见 render-protocol.md「去网页」（--shell 只为和 Lua 的启动参数对上，不带也一样）
//!   natsume-render [--shell]            手测：协议行从标准输入读、回报写标准输出
//!   natsume-render 对照 <转储> <输出>    离屏画转储里每一帧，存 <序号>.rgba（预乘，原样回读）和 <序号>.png（去预乘，给人看）
//!   natsume-render 核心对照 <转储> <包> <输出>   同 对照，但每帧按转储里的帧描述经 natsume_core 重算再画（验核心接入）
//!   natsume-render 气泡 <台词.json> <输出目录> [出图句数=20]   气泡断行（每句的行、w、h → 原生.json）和样张（深 / 浅色 PNG）
//!   natsume-render 测速 <转储> [轮=5]   离屏连画，报 render() 每帧 CPU 毫秒
//!   natsume-render 播放 <转储> [帧率=30] [秒=0 不停] [x=40 y=140]
//!                                       窗口里按帧率循环播转储帧（看窗口效果、量 CPU）；同时读标准输入的协议行
//! 开关（环境变量）见 readme.md。

mod app;
mod panel_top;
mod platform;
mod rain_clock;
mod shellrun;
mod sit_ext;
mod transport;

use std::path::{Path, PathBuf};

use natsume_render::assets::Images;
use natsume_render::input::dump;
use natsume_render::input::protocol::Out;
use natsume_render::{Gpu, RenderOptions, Renderer, Target};

fn main() {
    let args: Vec<String> = std::env::args().collect();
    let num = |i: usize, d: f64| args.get(i).and_then(|s| s.parse::<f64>().ok()).unwrap_or(d);
    let result = match args.get(1).map(String::as_str) {
        None | Some("--shell") | Some("--socket") => match args.iter().position(|a| a == "--socket") {
            None => app::run(app::Mode::Protocol { socket: None }),
            Some(i) => match args.get(i + 1).filter(|s| *s != "--shell") {
                Some(p) => app::run(app::Mode::Protocol { socket: Some(PathBuf::from(p)) }),
                None => Err("--socket 后面要给路径".into()),
            },
        },
        Some("对照") if args.len() >= 4 => compare(Path::new(&args[2]), Path::new(&args[3])),
        Some("核心对照") if args.len() >= 5 => core_compare(Path::new(&args[2]), Path::new(&args[3]), Path::new(&args[4])),
        #[cfg(target_os = "macos")]
        Some("气泡") if args.len() >= 4 => bubbles(Path::new(&args[2]), Path::new(&args[3]), num(4, 20.0) as usize),
        Some("测速") if args.len() >= 3 => bench(Path::new(&args[2]), num(3, 5.0) as usize),
        Some("播放") if args.len() >= 3 => app::run(app::Mode::Play { dir: args[2].clone(), fps: num(3, 30.0), seconds: num(4, 0.0), x: num(5, 40.0), y: num(6, 140.0) }),
        _ => Err("用法：natsume-render [--socket <路径>] [--shell] | 对照 <转储> <输出> | 测速 <转储> [轮] | 播放 <转储> [帧率] [秒] [x y]".into()),
    };
    if let Err(e) = result {
        eprintln!("natsume-render：{e}");
        transport::send(&Out::Error { why: e });
        transport::cleanup();
        std::process::exit(1);
    }
}

fn renderer_for(d: &dump::Dump) -> Result<Renderer, String> {
    let gpu = Gpu::new(Gpu::instance(), None)?;
    let options = RenderOptions::from_env().fit(&gpu.adapter, &[wgpu::TextureFormat::Rgba8Unorm, wgpu::TextureFormat::Bgra8Unorm]);
    eprintln!("GPU：{}；{options:?}", gpu.adapter.get_info().name);
    Ok(Renderer::new(gpu.device, gpu.queue, Images::from_dir(&d.dir, &d.images), options))
}

fn compare(dir: &Path, out: &Path) -> Result<(), String> {
    let d = dump::load(dir)?;
    let mut r = renderer_for(&d)?;
    std::fs::create_dir_all(out).map_err(|e| e.to_string())?;
    let mut list = Vec::new();
    for (i, f) in d.frames.iter().enumerate() {
        let (w, h, px, stats) = r.render_offscreen(&f.items, &f.view)?;
        let stem = format!("{i:03}");
        std::fs::write(out.join(format!("{stem}.rgba")), &px).map_err(|e| e.to_string())?;
        write_png(&out.join(format!("{stem}.png")), w, h, &px)?;
        eprintln!("{stem} {} {w}×{h} 项 {} 绘制 {} 三角 {}", f.name, stats.items, stats.draw_calls, stats.triangles);
        list.push(serde_json::json!({"序号": stem, "名": f.name, "宽": w, "高": h, "统计": stats}));
    }
    std::fs::write(out.join("清单.json"), serde_json::to_vec_pretty(&list).unwrap()).map_err(|e| e.to_string())?;
    Ok(())
}

fn core_compare(dir: &Path, pack: &Path, out: &Path) -> Result<(), String> {
    use natsume_render::input::core;
    let d = dump::load(dir)?;
    let t = std::time::Instant::now();
    let (mut src, images) = core::open_pack(pack)?;
    eprintln!("核心装包 {:.0} 毫秒", t.elapsed().as_secs_f64() * 1000.0);
    for (id, c) in &d.clips {
        src.define_clip(id, c)?;
    }
    let gpu = Gpu::new(Gpu::instance(), None)?;
    let options = RenderOptions::from_env().fit(&gpu.adapter, &[wgpu::TextureFormat::Rgba8Unorm, wgpu::TextureFormat::Bgra8Unorm]);
    let mut r = Renderer::new(gpu.device, gpu.queue, images, options);
    std::fs::create_dir_all(out).map_err(|e| e.to_string())?;
    let mut list = Vec::new();
    for (i, f) in d.frames.iter().enumerate() {
        let desc = f.desc.as_ref().ok_or("转储没有帧描述（用新版 dump.cjs 重转）")?;
        let name = desc["name"].as_str().unwrap_or("");
        let tt = desc["t"].as_f64().unwrap_or(0.0);
        src.invalidate();
        let mut frame = src.frame(name, tt, desc["clip"].as_str(), &desc["face"], 0.0)?;
        if let Some(view) = desc["view"].as_object() {
            frame.seated_motion(view);
        }
        let (w, h, px, stats) = r.render_offscreen(&frame.items, &f.view)?;
        let stem = format!("{i:03}");
        std::fs::write(out.join(format!("{stem}.rgba")), &px).map_err(|e| e.to_string())?;
        write_png(&out.join(format!("{stem}.png")), w, h, &px)?;
        eprintln!("{stem} {} 核心项 {}（JS 项 {}）绘制 {} 三角 {}", f.name, stats.items, f.items.len(), stats.draw_calls, stats.triangles);
        list.push(serde_json::json!({"序号": stem, "名": f.name, "宽": w, "高": h, "统计": stats}));
    }
    std::fs::write(out.join("清单.json"), serde_json::to_vec_pretty(&list).unwrap()).map_err(|e| e.to_string())?;
    Ok(())
}

/// 气泡：每句排版（断行、尺寸）写 原生.json；前 n 句和多行的句子出样张 PNG（深色、浅色各一张，2 倍像素）
#[cfg(target_os = "macos")]
fn bubbles(lines: &Path, out: &Path, n: usize) -> Result<(), String> {
    use natsume_render::text::{self, TextBackend};
    #[derive(serde::Deserialize)]
    struct Line {
        #[serde(rename = "sentence")]
        s: String,
    }
    let list: Vec<Line> = serde_json::from_slice(&std::fs::read(lines).map_err(|e| e.to_string())?).map_err(|e| e.to_string())?;
    std::fs::create_dir_all(out).map_err(|e| e.to_string())?;
    let be = text::mac::CoreText::default();
    let head = text::head_text(2, 11);
    let mut res = Vec::new();
    let t0 = std::time::Instant::now();
    for (i, l) in list.iter().enumerate() {
        let b = text::layout_bubble(&be, &l.s);
        if i < n || b.lines.len() > 1 {
            for (name, theme) in [("深", text::Theme::dark()), ("浅", text::Theme::light())] {
                let (w, h, px) = be.render_bubble(&b, &head, (i == 0).then_some("3"), &theme, 2.0);
                write_png(&out.join(format!("{i:03}-{name}.png")), w, h, &px)?;
            }
        }
        res.push(serde_json::json!({"sentence": l.s, "w": b.width, "h": b.height, "lineCount": b.lines.len(), "lines": b.lines}));
    }
    eprintln!("{} 句，排版 + 出图 {:.0} 毫秒", list.len(), t0.elapsed().as_secs_f64() * 1000.0);
    std::fs::write(out.join("原生.json"), serde_json::to_vec_pretty(&serde_json::json!({"结果": res})).unwrap()).map_err(|e| e.to_string())?;
    Ok(())
}

fn bench(dir: &Path, rounds: usize) -> Result<(), String> {
    let d = dump::load(dir)?;
    let mut r = renderer_for(&d)?;
    let v = d.frames.first().ok_or("转储里没有帧")?.view.resolve()?;
    let format = wgpu::TextureFormat::Bgra8Unorm;
    let tex = r.device().create_texture(&wgpu::TextureDescriptor {
        label: None,
        size: wgpu::Extent3d { width: v.pixels[0], height: v.pixels[1], depth_or_array_layers: 1 },
        mip_level_count: 1,
        sample_count: 1,
        dimension: wgpu::TextureDimension::D2,
        format,
        usage: wgpu::TextureUsages::RENDER_ATTACHMENT,
        view_formats: &[],
    });
    let tv = tex.create_view(&Default::default());
    let target = Target { view: &tv, width: v.pixels[0], height: v.pixels[1], format, origin: [0, 0], overlays: &[], lines: None };
    for f in &d.frames {
        r.render(&f.items, &f.view, &target)?; // 预热：上传纹理、建管线
    }
    let device = r.device().clone();
    let _ = device.poll(wgpu::PollType::wait_indefinitely());
    let (mut n, mut ms) = (0usize, 0.0f64);
    let t = std::time::Instant::now();
    for _ in 0..rounds {
        for f in &d.frames {
            ms += r.render(&f.items, &f.view, &target)?.cpu_ms;
            n += 1;
            // 每帧等 GPU 做完：不等的话提交比 GPU 快，暂存带和命令缓冲会越积越多（量到过 1.2 GB）
            let _ = device.poll(wgpu::PollType::wait_indefinitely());
        }
    }
    let _ = device.poll(wgpu::PollType::wait_indefinitely());
    println!("{n} 帧：render() 平均 {:.3} 毫秒（组缓冲+编码+提交），墙钟 {:.3} 毫秒/帧（含 GPU）", ms / n as f64, t.elapsed().as_secs_f64() * 1000.0 / n as f64);
    // 变化判断：同一组帧里有几帧要画
    let mut gate = natsume_render::change::ChangeGate::from_env();
    // 跳过的帧屏幕上留着上次画的那帧：逐帧比「真该显示的」和「实际显示的」，看是不是肉眼无差
    let (mut drawn, mut shown, mut worst, mut over8) = (0, None::<Vec<u8>>, 0u8, 0usize);
    for f in &d.frames {
        let truth = r.render_offscreen(&f.items, &f.view)?.2;
        if gate.should_draw(&f.items, &f.view) {
            drawn += 1;
            shown = Some(truth.clone());
        }
        let s = shown.as_ref().unwrap();
        if s.len() == truth.len() {
            let m = s.iter().zip(&truth).map(|(a, b)| a.abs_diff(*b)).collect::<Vec<_>>();
            worst = worst.max(*m.iter().max().unwrap_or(&0));
            over8 = over8.max(m.chunks_exact(4).filter(|p| p.iter().any(|&x| x > 8)).count());
        }
    }
    println!("变化判断（阈值 {} 像素）：{} 帧里要画 {} 帧；跳过时屏幕和真值最大通道差 {}，单帧差>8 的像素最多 {} 个", gate.threshold_px, d.frames.len(), drawn, worst, over8);
    Ok(())
}

/// 存给人看的 PNG：预乘值去预乘（PNG 是直通 alpha）。
fn write_png(path: &Path, w: u32, h: u32, premul: &[u8]) -> Result<(), String> {
    let mut straight = premul.to_vec();
    for p in straight.chunks_exact_mut(4) {
        let a = p[3] as u32;
        if a != 0 && a != 255 {
            for c in &mut p[..3] {
                *c = ((*c as u32 * 255 + a / 2) / a).min(255) as u8;
            }
        }
    }
    let file = std::fs::File::create(path).map_err(|e| e.to_string())?;
    let mut enc = png::Encoder::new(std::io::BufWriter::new(file), w, h);
    enc.set_color(png::ColorType::Rgba);
    enc.set_depth(png::BitDepth::Eight);
    let mut wr = enc.write_header().map_err(|e| e.to_string())?;
    wr.write_image_data(&straight).map_err(|e| e.to_string())?;
    Ok(())
}
