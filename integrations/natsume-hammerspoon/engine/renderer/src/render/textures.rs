//! 纹理缓存（JS render.js 的 residentTexture / trimTextures）：按需解码上传，超预算按最久没用淘汰本帧没用到的。
//! 纹理格式 Rgba8Unorm（不是 sRGB 格式，不做线性化）、不建 mipmap，采样器 LINEAR + CLAMP_TO_EDGE，同 WebGL。
//! 绑定组按 (图 1, 图 2) 缓存，key 用上传时发的整数 id，每帧不分配字符串。

use std::collections::HashMap;

use crate::assets::Images;

struct Tex {
    id: u32,
    view: wgpu::TextureView,
    bytes: usize,
    used: u64,
}

pub struct TextureCache {
    pub images: Images,
    map: HashMap<String, Tex>,
    groups: HashMap<(u32, u32), wgpu::BindGroup>,
    next_id: u32,
    clock: u64,
    pub bytes: usize,
    pub peak_bytes: usize,
    /// 预算（JS textureBudgetBytes，默认 64 MB）；本帧要用的图不受预算限制。
    pub budget: usize,
    /// 本帧新上传了几张（统计用）。
    pub uploads: usize,
}

impl TextureCache {
    pub fn new(images: Images) -> Self {
        TextureCache { images, map: HashMap::new(), groups: HashMap::new(), next_id: 1, clock: 0, bytes: 0, peak_bytes: 0, budget: 64 << 20, uploads: 0 }
    }

    pub fn resident_count(&self) -> usize {
        self.map.len()
    }

    /// 换一组图（重新 load）：全部作废。
    pub fn replace(&mut self, images: Images) {
        self.images = images;
        self.map.clear();
        self.groups.clear();
        self.bytes = 0;
    }

    /// 保证这张图已上传，返回 id。
    pub fn ensure(&mut self, device: &wgpu::Device, queue: &wgpu::Queue, path: &str) -> Result<u32, String> {
        self.clock += 1;
        if let Some(t) = self.map.get_mut(path) {
            t.used = self.clock;
            return Ok(t.id);
        }
        let img = self.images.decode(path)?;
        let max = device.limits().max_texture_dimension_2d;
        if img.width > max || img.height > max {
            return Err(format!("图太大（{}×{}）：{path}", img.width, img.height));
        }
        let size = wgpu::Extent3d { width: img.width, height: img.height, depth_or_array_layers: 1 };
        let texture = device.create_texture(&wgpu::TextureDescriptor {
            label: Some(path),
            size,
            mip_level_count: 1,
            sample_count: 1,
            dimension: wgpu::TextureDimension::D2,
            format: wgpu::TextureFormat::Rgba8Unorm,
            usage: wgpu::TextureUsages::TEXTURE_BINDING | wgpu::TextureUsages::COPY_DST,
            view_formats: &[],
        });
        queue.write_texture(
            wgpu::TexelCopyTextureInfo { texture: &texture, mip_level: 0, origin: wgpu::Origin3d::ZERO, aspect: wgpu::TextureAspect::All },
            &img.rgba,
            wgpu::TexelCopyBufferLayout { offset: 0, bytes_per_row: Some(4 * img.width), rows_per_image: Some(img.height) },
            size,
        );
        // img.rgba 在这里释放：CPU 端不留像素
        let bytes = (img.width * img.height * 4) as usize;
        let id = self.next_id;
        self.next_id += 1;
        self.map.insert(path.to_string(), Tex { id, view: texture.create_view(&Default::default()), bytes, used: self.clock });
        self.bytes += bytes;
        self.peak_bytes = self.peak_bytes.max(self.bytes);
        self.uploads += 1;
        Ok(id)
    }

    /// (图 1, 图 2) 的绑定组；`layout` 是 渲染器的纹理绑定布局。
    pub fn group(&mut self, device: &wgpu::Device, layout: &wgpu::BindGroupLayout, sampler: &wgpu::Sampler, a: &str, b: &str) -> wgpu::BindGroup {
        let (ta, tb) = (&self.map[a], &self.map[b]);
        let key = (ta.id, tb.id);
        if let Some(g) = self.groups.get(&key) {
            return g.clone();
        }
        let g = device.create_bind_group(&wgpu::BindGroupDescriptor {
            label: None,
            layout,
            entries: &[
                wgpu::BindGroupEntry { binding: 0, resource: wgpu::BindingResource::TextureView(&ta.view) },
                wgpu::BindGroupEntry { binding: 1, resource: wgpu::BindingResource::TextureView(&tb.view) },
                wgpu::BindGroupEntry { binding: 2, resource: wgpu::BindingResource::Sampler(sampler) },
            ],
        });
        self.groups.insert(key, g.clone());
        g
    }

    /// 超预算时按最久没用淘汰本帧没用到的（`active` = 本帧用到的 id）。
    pub fn trim(&mut self, active: &[u32]) {
        if self.bytes <= self.budget {
            return;
        }
        let mut unused: Vec<(String, u64, u32)> = self.map.iter().filter(|(_, t)| !active.contains(&t.id)).map(|(p, t)| (p.clone(), t.used, t.id)).collect();
        unused.sort_by_key(|x| x.1);
        for (p, _, id) in unused {
            if self.bytes <= self.budget {
                break;
            }
            if let Some(t) = self.map.remove(&p) {
                self.bytes -= t.bytes;
            }
            self.groups.retain(|(a, b), _| *a != id && *b != id);
        }
    }
}
