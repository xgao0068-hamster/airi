//! 资源层检查：单入口包里每张图的位置都记对了、都能解码。
//! 资源解码单独运行，缺包时给出明确错误。

use std::io::Read;
use std::path::{Path, PathBuf};

use natsume_render::assets::{Images, decode_png, downsample, premul};

const PACK: &str = "../../语音助手/美术工作区/outputs/桌面骨骼包/0.3.10/宿主入口.local.json";

fn pack_path() -> PathBuf {
    std::env::var_os("NATSUME_PACK").map(PathBuf::from)
        .unwrap_or_else(|| Path::new(env!("CARGO_MANIFEST_DIR")).join(PACK))
}

#[test]
#[ignore = "需要下载正式 Git LFS 素材，使用 cargo test --test assets -- --ignored"]
fn every_image_in_pack_can_be_read() {
    let path = pack_path();
    let mut header = [0; 42];
    let mut file = std::fs::File::open(&path)
        .unwrap_or_else(|err| panic!("无法读取正式素材 {}：{err}。请先运行 git lfs pull 或设置 NATSUME_PACK", path.display()));
    let size = file.read(&mut header).expect("读取素材文件头");
    assert!(!header[..size].starts_with(b"version https://git-lfs.github.com/spec/v1"),
            "{} 是 Git LFS 指针，请先运行 git lfs pull", path.display());
    let images = Images::open_pack(&path).expect("解析素材图片索引");
    assert!(images.len() > 0);
    let text = std::fs::read_to_string(&path).unwrap();
    let all: serde_json::Value = serde_json::from_str(&text).unwrap();
    let table = all["图片"].as_object().unwrap();
    assert_eq!(table.len(), images.len());
    for k in table.keys() {
        let img = images.decode(k).unwrap_or_else(|e| panic!("{k}：{e}"));
        assert!(img.width > 0 && img.height > 0);
    }
}

#[test]
#[ignore = "需要正式 0.3.10 素材"]
fn look_up_always_keeps_standby_positions_of_both_shoes() {
    let path = pack_path();
    let model = natsume_core::Model::open(&path)
        .unwrap_or_else(|err| panic!("缺少可用素材 {}：{err}。请先运行 git lfs pull", path.display()));
    assert_eq!(model.pack.version, "0.3.10");
    let face = Default::default();
    let idle = model.sample("姿势.候命.停住", 0.0, &face, None).unwrap();
    for slot in ["正面.左鞋", "正面.右鞋"] {
        let standing = model.drawables(&idle, Some(slot)).unwrap();
        assert_eq!(standing.len(), 1);
        for time in [0., 19., 69., 70., 490., 980., 1470., 1940., 1959., 1960.] {
            let pose = model.sample("动作.抬头", time, &face, None).unwrap();
            let action = model.drawables(&pose, Some(slot)).unwrap();
            assert_eq!(action.len(), 1, "{slot} {time}ms");
            assert_eq!(action[0].positions, standing[0].positions, "{slot} {time}ms");
        }
    }
}

#[test]
fn premultiply_rounding_same_as_browser() {
    // Skia SkMulDiv255Round = round(c*a/255)
    for c in 0..=255u32 {
        for a in 0..=255u32 {
            assert_eq!(premul(c as u8, a as u8) as u32, (c * a * 2 + 255) / 510, "c={c} a={a}");
        }
    }
}

#[test]
fn downsample_by_block_average() {
    let png = {
        let mut out = Vec::new();
        let mut enc = png::Encoder::new(&mut out, 2, 2);
        enc.set_color(png::ColorType::Rgba);
        enc.set_depth(png::BitDepth::Eight);
        enc.write_header().unwrap().write_image_data(&[255, 0, 0, 255, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]).unwrap();
        out
    };
    let d = downsample(decode_png(&png).unwrap(), 2);
    assert_eq!((d.width, d.height), (1, 1));
    assert_eq!(d.rgba, vec![64, 0, 0, 64]);
}
