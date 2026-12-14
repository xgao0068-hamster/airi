//! 渲染层（wgpu，平台无关）：`Renderer::render(items, view, target)`，照 render.js 的 WebGLRenderer 画。
//!
//! 一帧的流程：
//! 1. 纹理就位（textures.rs，按需解码上传）。
//! 2. 本帧新算的数组拼进一块顶点缓冲、一块索引缓冲，每项一格 uniform（动态偏移）；借来的不变数组常驻（statics）。
//! 3. 画布通道：MSAA（默认 4 倍，`RenderOptions::samples`），按 GL 帧缓冲朝向倒着画（见 shaders.rs 开头），resolve 到画布贴图。
//!    - 普通件、形变件：不测深度、不碰 stencil。
//!    - 投影件：先清深度和 stencil（GL 每件 gl.clear；wgpu 通道中途不能清，画一个满屏三角形写深度 1、stencil 0），
//!      深度预通道（只写深度，LEQUAL，有 occlusionIndices 时用完整网格），再颜色通道（深度 LEQUAL 不写、
//!      stencil EQUAL 0 + INCR，同一像素只混一次）。
//! 4. 翻转拷贝通道：画布上下翻转、按 `Target::origin` 放进目标，画布外透明；同一通道里再叠 `Target::overlays`（气泡等，overlay.rs）。
//!
//! 命中图（hit.rs）：`request_hit_map` 把画布异步拷进可映射缓冲，`take_hit_map` 下一拍取出 alpha（不等 GPU）。
//!
//! 混合 blendFunc(ONE, ONE_MINUS_SRC_ALPHA)（颜色和 alpha 同式），帧缓冲 Rgba8/Bgra8 非 sRGB。

pub mod lines;
pub mod overlay;
pub mod shaders;
pub mod textures;
pub mod upload;

pub use lines::Lines;
pub use overlay::Overlay;

use std::collections::HashMap;
use std::time::Instant;

use crate::assets::Images;
use crate::frame::{Item, View};
use shaders::{BlitUniforms, Uniforms};
use textures::TextureCache;

pub const DEPTH_FORMAT: wgpu::TextureFormat = wgpu::TextureFormat::Depth24PlusStencil8;

/// 可调的取舍，都能用环境变量改，方便对照（见 readme.md「开关」）。
#[derive(Clone, Debug)]
pub struct RenderOptions {
    /// MSAA 倍数（1 / 2 / 4）。WebGL antialias:true 在本机是 4 倍；默认 2 倍（11-12 对照：只在投影件手指轮廓上差
    /// 约百来个像素，放大 5 倍看也分不出，省约 5 MB 显存和填充），设备不支持 2 倍时用 4 倍。环境变量 NATSUME_MSAA。
    pub samples: u32,
    /// 纹理缓存预算字节。环境变量 NATSUME_TEXTURE_MB。
    pub texture_budget: usize,
    /// 图降采样倍数（1 = 不降）。环境变量 NATSUME_DOWNSAMPLE。
    pub downsample: u32,
}

impl Default for RenderOptions {
    fn default() -> Self {
        RenderOptions { samples: 2, texture_budget: 64 << 20, downsample: 1 }
    }
}

impl RenderOptions {
    /// 设备对这些格式不支持所选 MSAA 倍数时退回 4 倍（WebGPU 保证 1、4 倍）。
    pub fn fit(mut self, adapter: &wgpu::Adapter, formats: &[wgpu::TextureFormat]) -> Self {
        let ok = |f: wgpu::TextureFormat| adapter.get_texture_format_features(f).flags.sample_count_supported(self.samples);
        if !(ok(DEPTH_FORMAT) && formats.iter().all(|&f| ok(f))) {
            self.samples = 4;
        }
        self
    }

    pub fn from_env() -> Self {
        let mut o = RenderOptions::default();
        let num = |k: &str| std::env::var(k).ok().and_then(|v| v.parse::<u32>().ok());
        if let Some(s) = num("NATSUME_MSAA").filter(|s| [1, 2, 4].contains(s)) {
            o.samples = s;
        }
        if let Some(mb) = num("NATSUME_TEXTURE_MB") {
            o.texture_budget = (mb as usize) << 20;
        }
        if let Some(d) = num("NATSUME_DOWNSAMPLE").filter(|d| (1..=4).contains(d)) {
            o.downsample = d;
        }
        o
    }
}

/// 画到哪：一张贴图的视图 + 尺寸 + 格式（离屏贴图或窗口 surface 的当前帧），`origin` = 画布左上角在目标里的像素位置。
/// 画布尺寸由 view 定（round(width*dpr)），1:1 放进目标，不缩放。
pub struct Target<'a> {
    pub view: &'a wgpu::TextureView,
    pub width: u32,
    pub height: u32,
    pub format: wgpu::TextureFormat,
    pub origin: [i32; 2],
    /// 画完人物再叠上去的贴图（气泡），按各自的位置、预乘 alpha 混合
    pub overlays: &'a [&'a Overlay],
    /// 人物上面、气泡下面的细线（下雨）；None = 没有，什么都不做
    pub lines: Option<Lines<'a>>,
}

#[derive(Clone, Debug, Default, serde::Serialize)]
pub struct Stats {
    pub items: usize,
    pub draw_calls: usize,
    pub triangles: usize,
    pub mixed_draw_calls: usize,
    pub projected_draw_calls: usize,
    pub canvas_pixels: [u32; 2],
    pub cpu_ms: f64,
    pub texture_bytes: usize,
    pub peak_texture_bytes: usize,
    pub resident_textures: usize,
    pub uploads: usize,
}

/// wgpu 设备。窗口模式要和 surface 兼容，所以由调用方先建 instance / surface 再建设备。
pub struct Gpu {
    pub instance: wgpu::Instance,
    pub adapter: wgpu::Adapter,
    pub device: wgpu::Device,
    pub queue: wgpu::Queue,
}

impl Gpu {
    pub fn instance() -> wgpu::Instance {
        wgpu::Instance::new(wgpu::InstanceDescriptor { backends: wgpu::Backends::PRIMARY, ..wgpu::InstanceDescriptor::new_without_display_handle() })
    }
    pub fn new(instance: wgpu::Instance, surface: Option<&wgpu::Surface<'_>>) -> Result<Self, String> {
        let adapter = pollster::block_on(instance.request_adapter(&wgpu::RequestAdapterOptions {
            // 桌面常驻：省电优先（有独显的 Mac 上用集成显卡）
            power_preference: wgpu::PowerPreference::LowPower,
            force_fallback_adapter: false,
            compatible_surface: surface,
            apply_limit_buckets: false,
        }))
        .map_err(|e| format!("找不到可用 GPU：{e}"))?;
        let (device, queue) = pollster::block_on(adapter.request_device(&wgpu::DeviceDescriptor {
            label: Some("夏目渲染器"),
            // 有的话开上：MSAA 2 倍要 TEXTURE_ADAPTER_SPECIFIC_FORMAT_FEATURES（WebGPU 只保证 1、4 倍）；
            // 集成显卡（统一内存）上开 MAPPABLE_PRIMARY_BUFFERS，每帧数据直写进 GPU 读的缓冲（见 upload.rs）
            required_features: adapter.features()
                & (wgpu::Features::TEXTURE_ADAPTER_SPECIFIC_FORMAT_FEATURES
                    | if adapter.get_info().device_type == wgpu::DeviceType::IntegratedGpu { wgpu::Features::MAPPABLE_PRIMARY_BUFFERS } else { wgpu::Features::empty() }),
            required_limits: wgpu::Limits::downlevel_defaults().using_resolution(adapter.limits()),
            memory_hints: wgpu::MemoryHints::MemoryUsage,
            ..Default::default()
        }))
        .map_err(|e| format!("建 GPU 设备失败：{e}"))?;
        Ok(Gpu { instance, adapter, device, queue })
    }
}

struct Pipelines {
    plain: wgpu::RenderPipeline,
    mixed: wgpu::RenderPipeline,
    /// 投影件四个变体 [双面*2 + 亮度]
    pre: Vec<wgpu::RenderPipeline>,
    color: Vec<wgpu::RenderPipeline>,
    reset: wgpu::RenderPipeline,
    blit: wgpu::RenderPipeline,
    overlay: wgpu::RenderPipeline,
}

/// 画布通道用的贴图（随画布尺寸、目标格式重建）。
struct Canvas {
    size: (u32, u32),
    format: wgpu::TextureFormat,
    /// MSAA 颜色（samples = 1 时没有，直接画进 `resolved`）
    msaa: Option<wgpu::TextureView>,
    depth: wgpu::TextureView,
    /// GL 行序的画布（命中图从这里拷）
    resolved: wgpu::TextureView,
    resolved_texture: wgpu::Texture,
    blit_group: wgpu::BindGroup,
}

/// 命中图的回读：可映射缓冲（行 256 对齐）、在飞的映射（回调置位）
struct HitReadback {
    size: (u32, u32),
    row: u32,
    buffer: wgpu::Buffer,
    flight: Option<std::sync::Arc<std::sync::atomic::AtomicBool>>,
}

/// 一段顶点流或索引：本帧大缓冲里的 (字节偏移, 字节长)，或常驻的静态缓冲（整块）。
#[derive(Clone)]
enum Src {
    Frame(u64, u64),
    Static(wgpu::Buffer),
}

#[derive(Clone, Copy, PartialEq)]
enum Kind {
    Plain,
    Mixed,
    Projected(usize),
}

struct Draw {
    kind: Kind,
    /// 顶点流，次序和管线的 buffers 相同。
    streams: Vec<Src>,
    /// (来源, 第一个索引, 个数)
    index: (Src, u32, u32),
    /// 投影件预通道（occlusionIndices 或同 index）
    pre: (Src, u32, u32),
    uniform_offset: u32,
    textures: wgpu::BindGroup,
}

pub struct Renderer {
    device: wgpu::Device,
    queue: wgpu::Queue,
    pub options: RenderOptions,
    pub textures: TextureCache,
    texture_layout: wgpu::BindGroupLayout,
    blit_layout: wgpu::BindGroupLayout,
    pipeline_layout: wgpu::PipelineLayout,
    blit_pipeline_layout: wgpu::PipelineLayout,
    sampler: wgpu::Sampler,
    modules: Modules,
    pipelines: HashMap<wgpu::TextureFormat, Pipelines>,
    canvas: Option<Canvas>,
    /// 每帧数据怎么交给 GPU（直写环 / 暂存带）
    uploader: upload::Uploader,
    blit_buf: wgpu::Buffer,
    blit_last: Option<BlitUniforms>,
    uniform_stride: u32,
    scratch_v: Vec<u8>,
    scratch_i: Vec<u8>,
    scratch_u: Vec<u8>,
    /// 借来的不变数组的常驻缓冲，按 (地址, 字节长, 是否索引) 认（JS GeometryBuffers 按数组对象身份认，同理）。
    statics: HashMap<(usize, usize, bool), wgpu::Buffer>,
    hit: Option<HitReadback>,
    /// 细线管线（第一次下雨时才建）
    lines: Option<lines::LinePipe>,
}

struct Modules {
    plain: wgpu::ShaderModule,
    mixed: wgpu::ShaderModule,
    projected: Vec<wgpu::ShaderModule>,
    reset: wgpu::ShaderModule,
    blit: wgpu::ShaderModule,
    overlay: wgpu::ShaderModule,
}

fn stream(location: u32, format: wgpu::VertexFormat) -> Option<wgpu::VertexBufferLayout<'static>> {
    // 只在建管线时调用（每种目标格式一次），漏的几十字节无所谓
    let attrs: &'static [wgpu::VertexAttribute] = Box::leak(Box::new([wgpu::VertexAttribute { format, offset: 0, shader_location: location }]));
    Some(wgpu::VertexBufferLayout { array_stride: format.size(), step_mode: wgpu::VertexStepMode::Vertex, attributes: attrs })
}

/// 投影件各变体的顶点流（位置、uv、深度、[背 uv、面材质]、[亮度]），次序和 render() 里压流的次序一致。
fn projected_streams(dual: bool, shaded: bool) -> Vec<Option<wgpu::VertexBufferLayout<'static>>> {
    use wgpu::VertexFormat::{Float32, Float32x2};
    let mut v = vec![stream(0, Float32x2), stream(1, Float32x2), stream(2, Float32)];
    if dual {
        v.push(stream(3, Float32x2));
        v.push(stream(4, Float32));
    }
    if shaded {
        v.push(stream(5, Float32));
    }
    v
}

impl Renderer {
    pub fn new(device: wgpu::Device, queue: wgpu::Queue, mut images: Images, options: RenderOptions) -> Self {
        images.downsample = options.downsample;
        let uniform_layout = device.create_bind_group_layout(&wgpu::BindGroupLayoutDescriptor {
            label: Some("uniforms"),
            entries: &[wgpu::BindGroupLayoutEntry {
                binding: 0,
                visibility: wgpu::ShaderStages::VERTEX_FRAGMENT,
                ty: wgpu::BindingType::Buffer { ty: wgpu::BufferBindingType::Uniform, has_dynamic_offset: true, min_binding_size: wgpu::BufferSize::new(std::mem::size_of::<Uniforms>() as u64) },
                count: None,
            }],
        });
        let tex = |binding, filterable| wgpu::BindGroupLayoutEntry {
            binding,
            visibility: wgpu::ShaderStages::FRAGMENT,
            ty: wgpu::BindingType::Texture { sample_type: wgpu::TextureSampleType::Float { filterable }, view_dimension: wgpu::TextureViewDimension::D2, multisampled: false },
            count: None,
        };
        let texture_layout = device.create_bind_group_layout(&wgpu::BindGroupLayoutDescriptor {
            label: Some("textures"),
            entries: &[tex(0, true), tex(1, true), wgpu::BindGroupLayoutEntry { binding: 2, visibility: wgpu::ShaderStages::FRAGMENT, ty: wgpu::BindingType::Sampler(wgpu::SamplerBindingType::Filtering), count: None }],
        });
        let blit_layout = device.create_bind_group_layout(&wgpu::BindGroupLayoutDescriptor {
            label: Some("blit"),
            entries: &[
                tex(0, false),
                wgpu::BindGroupLayoutEntry { binding: 1, visibility: wgpu::ShaderStages::FRAGMENT, ty: wgpu::BindingType::Buffer { ty: wgpu::BufferBindingType::Uniform, has_dynamic_offset: false, min_binding_size: None }, count: None },
            ],
        });
        let pipeline_layout = device.create_pipeline_layout(&wgpu::PipelineLayoutDescriptor { label: Some("夏目"), bind_group_layouts: &[Some(&uniform_layout), Some(&texture_layout)], immediate_size: 0 });
        let blit_pipeline_layout = device.create_pipeline_layout(&wgpu::PipelineLayoutDescriptor { label: Some("blit"), bind_group_layouts: &[Some(&blit_layout)], immediate_size: 0 });
        let sampler = device.create_sampler(&wgpu::SamplerDescriptor {
            label: Some("LINEAR CLAMP"),
            address_mode_u: wgpu::AddressMode::ClampToEdge,
            address_mode_v: wgpu::AddressMode::ClampToEdge,
            address_mode_w: wgpu::AddressMode::ClampToEdge,
            mag_filter: wgpu::FilterMode::Linear,
            min_filter: wgpu::FilterMode::Linear,
            mipmap_filter: wgpu::MipmapFilterMode::Nearest,
            ..Default::default()
        });
        let module = |label: &str, src: String| device.create_shader_module(wgpu::ShaderModuleDescriptor { label: Some(label), source: wgpu::ShaderSource::Wgsl(src.into()) });
        let modules = Modules {
            plain: module("普通件", shaders::plain()),
            mixed: module("形变件", shaders::mixed()),
            projected: (0..4).map(|v| module("投影件", shaders::projected(v & 2 != 0, v & 1 != 0))).collect(),
            reset: module("清深度", shaders::RESET.to_string()),
            blit: module("翻转拷贝", shaders::BLIT.to_string()),
            overlay: module("叠加", shaders::OVERLAY.to_string()),
        };
        let blit_buf = device.create_buffer(&wgpu::BufferDescriptor { label: Some("blit"), size: 16, usage: wgpu::BufferUsages::UNIFORM | wgpu::BufferUsages::COPY_DST, mapped_at_creation: false });
        let uniform_stride = device.limits().min_uniform_buffer_offset_alignment.max(std::mem::size_of::<Uniforms>() as u32);
        let uploader = upload::Uploader::new(&device, &uniform_layout, std::mem::size_of::<Uniforms>() as u64);
        let mut textures = TextureCache::new(images);
        textures.budget = options.texture_budget;
        Renderer {
            device,
            queue,
            options,
            textures,
            texture_layout,
            blit_layout,
            pipeline_layout,
            blit_pipeline_layout,
            sampler,
            modules,
            pipelines: HashMap::new(),
            canvas: None,
            uploader,
            blit_buf,
            blit_last: None,
            uniform_stride,
            scratch_v: Vec::new(),
            scratch_i: Vec::new(),
            scratch_u: Vec::new(),
            statics: HashMap::new(),
            hit: None,
            lines: None,
        }
    }

    /// 一张叠加贴图（预乘 RGBA8，行从上到下），放在目标的 `offset` 像素处
    pub fn make_overlay(&self, width: u32, height: u32, rgba: &[u8], offset: [i32; 2]) -> Overlay {
        Overlay::new(&self.device, &self.queue, &self.blit_layout, width, height, rgba, offset)
    }

    /// 命中图：把当前画布异步拷进可映射缓冲（上一张还在飞、还没画过时不拷）。返回拷没拷
    pub fn request_hit_map(&mut self) -> bool {
        let Some(c) = &self.canvas else { return false };
        let (w, h) = c.size;
        if self.hit.as_ref().is_some_and(|r| r.flight.is_some()) {
            return false;
        }
        if self.hit.as_ref().is_none_or(|r| r.size != (w, h)) {
            let row = (w * 4).div_ceil(256) * 256;
            let buffer = self.device.create_buffer(&wgpu::BufferDescriptor { label: Some("命中图"), size: (row * h) as u64, usage: wgpu::BufferUsages::COPY_DST | wgpu::BufferUsages::MAP_READ, mapped_at_creation: false });
            self.hit = Some(HitReadback { size: (w, h), row, buffer, flight: None });
        }
        let r = self.hit.as_mut().expect("刚建");
        let mut enc = self.device.create_command_encoder(&wgpu::CommandEncoderDescriptor { label: Some("命中图") });
        enc.copy_texture_to_buffer(
            wgpu::TexelCopyTextureInfo { texture: &c.resolved_texture, mip_level: 0, origin: wgpu::Origin3d::ZERO, aspect: wgpu::TextureAspect::All },
            wgpu::TexelCopyBufferInfo { buffer: &r.buffer, layout: wgpu::TexelCopyBufferLayout { offset: 0, bytes_per_row: Some(r.row), rows_per_image: Some(h) } },
            wgpu::Extent3d { width: w, height: h, depth_or_array_layers: 1 },
        );
        self.queue.submit([enc.finish()]);
        let flag = std::sync::Arc::new(std::sync::atomic::AtomicBool::new(false));
        let f2 = flag.clone();
        r.buffer.slice(..).map_async(wgpu::MapMode::Read, move |res| f2.store(res.is_ok(), std::sync::atomic::Ordering::SeqCst));
        r.flight = Some(flag);
        true
    }

    /// 拷好了就取出命中图（alpha，翻成屏幕行序）；没好返回 None，不等
    pub fn take_hit_map(&mut self) -> Option<crate::hit::HitMap> {
        let r = self.hit.as_mut()?;
        r.flight.as_ref()?;
        let _ = self.device.poll(wgpu::PollType::Poll);
        if !r.flight.as_ref().is_some_and(|f| f.load(std::sync::atomic::Ordering::SeqCst)) {
            return None;
        }
        let (w, h) = r.size;
        let mut alpha = vec![0u8; (w * h) as usize];
        {
            let m = r.buffer.slice(..).get_mapped_range().ok()?;
            for y in 0..h as usize {
                // GL 行序：第 0 行在下
                let src = &m[(h as usize - 1 - y) * r.row as usize..];
                let dst = &mut alpha[y * w as usize..(y + 1) * w as usize];
                for (x, a) in dst.iter_mut().enumerate() {
                    *a = src[x * 4 + 3];
                }
            }
        }
        r.buffer.unmap();
        r.flight = None;
        Some(crate::hit::HitMap { width: w, height: h, alpha })
    }

    /// 命中图在飞（还没取）
    pub fn hit_map_pending(&self) -> bool {
        self.hit.as_ref().is_some_and(|r| r.flight.is_some())
    }

    pub fn device(&self) -> &wgpu::Device {
        &self.device
    }
    pub fn queue(&self) -> &wgpu::Queue {
        &self.queue
    }

    /// 换一组图（重新 load）。
    pub fn replace_images(&mut self, mut images: Images) {
        images.downsample = self.options.downsample;
        self.textures.replace(images);
    }

    /// 数据源换模型、释放模板时调用：借来的数组按地址常驻，同一地址被新数据复用会画错。
    pub fn forget_static(&mut self) {
        self.statics.clear();
    }

    fn static_buffer(&mut self, ptr: usize, bytes: &[u8], index: bool) -> wgpu::Buffer {
        let key = (ptr, bytes.len(), index);
        if let Some(b) = self.statics.get(&key) {
            return b.clone();
        }
        let size = (bytes.len() as u64).div_ceil(4).max(1) * 4;
        let usage = if index { wgpu::BufferUsages::INDEX } else { wgpu::BufferUsages::VERTEX };
        let buf = self.device.create_buffer(&wgpu::BufferDescriptor { label: Some("静态"), size, usage: usage | wgpu::BufferUsages::COPY_DST, mapped_at_creation: false });
        let mut padded = bytes.to_vec();
        padded.resize(size as usize, 0);
        self.queue.write_buffer(&buf, 0, &padded);
        self.statics.insert(key, buf.clone());
        buf
    }

    fn build_pipelines(&self, format: wgpu::TextureFormat) -> Pipelines {
        use wgpu::{CompareFunction as C, StencilOperation as S};
        let samples = self.options.samples;
        let over = wgpu::BlendComponent { src_factor: wgpu::BlendFactor::One, dst_factor: wgpu::BlendFactor::OneMinusSrcAlpha, operation: wgpu::BlendOperation::Add };
        let blend = wgpu::BlendState { color: over, alpha: over };
        let face = |compare, pass_op| wgpu::StencilFaceState { compare, fail_op: S::Keep, depth_fail_op: S::Keep, pass_op };
        let depth = |compare: C, write: bool, f: wgpu::StencilFaceState, write_mask: u32| wgpu::DepthStencilState {
            format: DEPTH_FORMAT,
            depth_write_enabled: Some(write),
            depth_compare: Some(compare),
            stencil: wgpu::StencilState { front: f, back: f, read_mask: 0xff, write_mask },
            bias: wgpu::DepthBiasState::default(),
        };
        // 普通件：GL 关深度测试、关 stencil 测试
        let off = depth(C::Always, false, face(C::Always, S::Keep), 0);
        let build = |label: &str, module: &wgpu::ShaderModule, buffers: &[Option<wgpu::VertexBufferLayout>], ds: wgpu::DepthStencilState, write: wgpu::ColorWrites| {
            self.device.create_render_pipeline(&wgpu::RenderPipelineDescriptor {
                label: Some(label),
                layout: Some(&self.pipeline_layout),
                vertex: wgpu::VertexState { module, entry_point: Some("vs"), compilation_options: Default::default(), buffers },
                primitive: wgpu::PrimitiveState { topology: wgpu::PrimitiveTopology::TriangleList, cull_mode: None, ..Default::default() },
                depth_stencil: Some(ds),
                multisample: wgpu::MultisampleState { count: samples, mask: !0, alpha_to_coverage_enabled: false },
                fragment: Some(wgpu::FragmentState { module, entry_point: Some("fs"), compilation_options: Default::default(), targets: &[Some(wgpu::ColorTargetState { format, blend: Some(blend), write_mask: write })] }),
                multiview_mask: None,
                cache: None,
            })
        };
        use wgpu::VertexFormat::Float32x2;
        let plain = build("普通件", &self.modules.plain, &[stream(0, Float32x2), stream(1, Float32x2)], off.clone(), wgpu::ColorWrites::ALL);
        let mixed = build("形变件", &self.modules.mixed, &[stream(0, Float32x2), stream(1, Float32x2), stream(2, Float32x2)], off, wgpu::ColorWrites::ALL);
        let (mut pre, mut color) = (Vec::new(), Vec::new());
        for v in 0..4 {
            let streams = projected_streams(v & 2 != 0, v & 1 != 0);
            // 预通道：深度 LEQUAL 写；stencil 关（GL disable(STENCIL_TEST) + stencilMask(0)）；不写颜色
            pre.push(build("投影预通道", &self.modules.projected[v], &streams, depth(C::LessEqual, true, face(C::Always, S::Keep), 0), wgpu::ColorWrites::empty()));
            // 颜色通道：深度 LEQUAL 不写；stencil EQUAL 0，通过时 INCR（GL INCR 封顶不回绕）
            color.push(build("投影颜色通道", &self.modules.projected[v], &streams, depth(C::LessEqual, false, face(C::Equal, S::IncrementClamp), 0xff), wgpu::ColorWrites::ALL));
        }
        let reset = build("清深度", &self.modules.reset, &[], depth(C::Always, true, face(C::Always, S::Replace), 0xff), wgpu::ColorWrites::empty());
        let blit = self.device.create_render_pipeline(&wgpu::RenderPipelineDescriptor {
            label: Some("翻转拷贝"),
            layout: Some(&self.blit_pipeline_layout),
            vertex: wgpu::VertexState { module: &self.modules.blit, entry_point: Some("vs"), compilation_options: Default::default(), buffers: &[] },
            primitive: wgpu::PrimitiveState::default(),
            depth_stencil: None,
            multisample: wgpu::MultisampleState::default(),
            fragment: Some(wgpu::FragmentState { module: &self.modules.blit, entry_point: Some("fs"), compilation_options: Default::default(), targets: &[Some(wgpu::ColorTargetState { format, blend: None, write_mask: wgpu::ColorWrites::ALL })] }),
            multiview_mask: None,
            cache: None,
        });
        // 叠加（气泡）：和翻转拷贝同一个绑定组布局，不翻转，预乘 alpha 混合
        let overlay = self.device.create_render_pipeline(&wgpu::RenderPipelineDescriptor {
            label: Some("叠加"),
            layout: Some(&self.blit_pipeline_layout),
            vertex: wgpu::VertexState { module: &self.modules.overlay, entry_point: Some("vs"), compilation_options: Default::default(), buffers: &[] },
            primitive: wgpu::PrimitiveState::default(),
            depth_stencil: None,
            multisample: wgpu::MultisampleState::default(),
            fragment: Some(wgpu::FragmentState { module: &self.modules.overlay, entry_point: Some("fs"), compilation_options: Default::default(), targets: &[Some(wgpu::ColorTargetState { format, blend: Some(blend), write_mask: wgpu::ColorWrites::ALL })] }),
            multiview_mask: None,
            cache: None,
        });
        Pipelines { plain, mixed, pre, color, reset, blit, overlay }
    }

    fn ensure_canvas(&mut self, width: u32, height: u32, format: wgpu::TextureFormat) {
        if self.canvas.as_ref().is_some_and(|c| c.size == (width, height) && c.format == format) {
            return;
        }
        let make = |label, format, samples, usage| {
            self.device
                .create_texture(&wgpu::TextureDescriptor {
                    label: Some(label),
                    size: wgpu::Extent3d { width, height, depth_or_array_layers: 1 },
                    mip_level_count: 1,
                    sample_count: samples,
                    dimension: wgpu::TextureDimension::D2,
                    format,
                    usage,
                    view_formats: &[],
                })
                .create_view(&Default::default())
        };
        let rt = wgpu::TextureUsages::RENDER_ATTACHMENT;
        let s = self.options.samples;
        let resolved_texture = self.device.create_texture(&wgpu::TextureDescriptor {
            label: Some("画布（GL 行序）"),
            size: wgpu::Extent3d { width, height, depth_or_array_layers: 1 },
            mip_level_count: 1,
            sample_count: 1,
            dimension: wgpu::TextureDimension::D2,
            format,
            // COPY_SRC：命中图从这里拷
            usage: rt | wgpu::TextureUsages::TEXTURE_BINDING | wgpu::TextureUsages::COPY_SRC,
            view_formats: &[],
        });
        let resolved = resolved_texture.create_view(&Default::default());
        let blit_group = self.device.create_bind_group(&wgpu::BindGroupDescriptor {
            label: Some("blit"),
            layout: &self.blit_layout,
            entries: &[
                wgpu::BindGroupEntry { binding: 0, resource: wgpu::BindingResource::TextureView(&resolved) },
                wgpu::BindGroupEntry { binding: 1, resource: self.blit_buf.as_entire_binding() },
            ],
        });
        // MSAA 颜色和深度/stencil 画完就丢（Clear + Discard）：标成 TRANSIENT_ATTACHMENT，Apple GPU 上放片上内存、不占显存
        let tr = rt | wgpu::TextureUsages::TRANSIENT_ATTACHMENT;
        self.canvas = Some(Canvas { size: (width, height), format, msaa: (s > 1).then(|| make("MSAA 颜色", format, s, tr)), depth: make("深度/stencil", DEPTH_FORMAT, s, tr), resolved, resolved_texture, blit_group });
    }


    /// 画一帧（JS WebGLRenderer.render）。数组长度每帧查（便宜）；逐元素检查由输入层做（Item::validate）。
    pub fn render(&mut self, items: &[Item], view: &View, target: &Target) -> Result<Stats, String> {
        let started = Instant::now();
        let v = view.resolve()?;
        for it in items {
            it.check_shape()?;
        }
        // 画布 = round(width*dpr) × round(height*dpr)（JS canvas.width/height）
        let [cw, ch] = v.pixels;
        let mut stats = Stats { items: items.len(), canvas_pixels: [cw, ch], ..Default::default() };
        let (device, queue) = (self.device.clone(), self.queue.clone());
        // 纹理先全部就位（write_texture 排在本帧命令之前执行）
        self.textures.uploads = 0;
        let mut active = Vec::with_capacity(items.len() * 2);
        for it in items {
            for p in it.images() {
                active.push(self.textures.ensure(&device, &queue, p)?);
            }
        }
        let common = Uniforms { viewport: [cw as f32, ch as f32], root: [v.root[0] as f32, v.root[1] as f32], clip: v.clip.map(|x| x as f32), scale: v.scale as f32, ..Default::default() };
        let (mut vb, mut ib, mut ub) = (std::mem::take(&mut self.scratch_v), std::mem::take(&mut self.scratch_i), std::mem::take(&mut self.scratch_u));
        vb.clear();
        ib.clear();
        ub.clear();
        // 借来的数组常驻，自有的进本帧大缓冲
        let push_f = |me: &mut Self, vb: &mut Vec<u8>, a: &std::borrow::Cow<[f32]>| -> Src {
            match a {
                std::borrow::Cow::Borrowed(x) => Src::Static(me.static_buffer(x.as_ptr() as usize, bytemuck::cast_slice(x), false)),
                std::borrow::Cow::Owned(x) => {
                    let off = vb.len() as u64;
                    vb.extend_from_slice(bytemuck::cast_slice(x));
                    Src::Frame(off, (x.len() * 4) as u64)
                }
            }
        };
        let push_i = |me: &mut Self, ib: &mut Vec<u8>, a: &std::borrow::Cow<[u16]>| -> (Src, u32, u32) {
            match a {
                std::borrow::Cow::Borrowed(x) => (Src::Static(me.static_buffer(x.as_ptr() as usize, bytemuck::cast_slice(x), true)), 0, x.len() as u32),
                std::borrow::Cow::Owned(x) => {
                    let first = (ib.len() / 2) as u32;
                    ib.extend_from_slice(bytemuck::cast_slice(x));
                    (Src::Frame(0, 0), first, x.len() as u32)
                }
            }
        };
        let stride = self.uniform_stride as usize;
        let mut draws = Vec::with_capacity(items.len());
        for it in items {
            let mut u = Uniforms { alpha: (it.opacity * v.opacity) as f32, ..common };
            let mut streams = vec![push_f(self, &mut vb, &it.positions), push_f(self, &mut vb, &it.uv)];
            let index = push_i(self, &mut ib, &it.indices);
            let mut pre = index.clone();
            let (kind, second) = if let Some(p) = &it.projected {
                u.depth_range = [p.depth_range[0] as f32, p.depth_range[1] as f32];
                streams.push(push_f(self, &mut vb, &p.depth));
                if let Some(b) = &p.back {
                    streams.push(push_f(self, &mut vb, &b.uv));
                    streams.push(push_f(self, &mut vb, &b.surface));
                }
                if let Some(s) = &p.shade {
                    streams.push(push_f(self, &mut vb, s));
                }
                if let Some(o) = &p.occlusion_indices {
                    pre = push_i(self, &mut ib, o);
                }
                (Kind::Projected(p.back.is_some() as usize * 2 + p.shade.is_some() as usize), p.back.as_ref().map(|b| b.image.as_ref()))
            } else if let Some(m) = &it.mix {
                u.blend = m.blend as f32;
                streams.push(push_f(self, &mut vb, &m.uv2));
                (Kind::Mixed, Some(m.image2.as_ref()))
            } else {
                (Kind::Plain, None)
            };
            let uniform_offset = ub.len() as u32;
            ub.extend_from_slice(bytemuck::bytes_of(&u));
            ub.resize(ub.len() + stride - std::mem::size_of::<Uniforms>(), 0);
            let textures = self.textures.group(&device, &self.texture_layout, &self.sampler, &it.image, second.unwrap_or(&it.image));
            draws.push(Draw { kind, streams, index, pre, uniform_offset, textures });
        }
        while ib.len() % 4 != 0 {
            ib.push(0);
        }
        let mut encoder = device.create_command_encoder(&wgpu::CommandEncoderDescriptor { label: Some("夏目一帧") });
        let up = self.uploader.upload(&mut encoder, &vb, &ib, &ub);
        (self.scratch_v, self.scratch_i, self.scratch_u) = (vb, ib, ub);
        let blit = BlitUniforms { offset: target.origin, size: [cw as i32, ch as i32] };
        if self.blit_last != Some(blit) {
            queue.write_buffer(&self.blit_buf, 0, bytemuck::bytes_of(&blit));
            self.blit_last = Some(blit);
        }

        self.ensure_canvas(cw, ch, target.format);
        if !self.pipelines.contains_key(&target.format) {
            let p = self.build_pipelines(target.format);
            self.pipelines.insert(target.format, p);
        }
        self.prepare_lines(target);
        let pipes = &self.pipelines[&target.format];
        let canvas = self.canvas.as_ref().unwrap();
        {
            let bg = v.background;
            let (view, resolve) = match &canvas.msaa {
                Some(m) => (m, Some(&canvas.resolved)),
                None => (&canvas.resolved, None),
            };
            let mut pass = encoder.begin_render_pass(&wgpu::RenderPassDescriptor {
                label: Some("夏目"),
                color_attachments: &[Some(wgpu::RenderPassColorAttachment {
                    view,
                    depth_slice: None,
                    resolve_target: resolve,
                    ops: wgpu::Operations { load: wgpu::LoadOp::Clear(wgpu::Color { r: bg[0], g: bg[1], b: bg[2], a: bg[3] }), store: if resolve.is_some() { wgpu::StoreOp::Discard } else { wgpu::StoreOp::Store } },
                })],
                depth_stencil_attachment: Some(wgpu::RenderPassDepthStencilAttachment {
                    view: &canvas.depth,
                    depth_ops: Some(wgpu::Operations { load: wgpu::LoadOp::Clear(1.0), store: wgpu::StoreOp::Discard }),
                    stencil_ops: Some(wgpu::Operations { load: wgpu::LoadOp::Clear(0), store: wgpu::StoreOp::Discard }),
                }),
                timestamp_writes: None,
                occlusion_query_set: None,
                multiview_mask: None,
            });
            pass.set_stencil_reference(0);
            let mut dirty_depth = false;
            let draw_indexed = |pass: &mut wgpu::RenderPass, (src, first, count): &(Src, u32, u32)| {
                match src {
                    Src::Frame(..) => pass.set_index_buffer(up.buffer.slice(up.ib_off..), wgpu::IndexFormat::Uint16),
                    Src::Static(b) => pass.set_index_buffer(b.slice(..), wgpu::IndexFormat::Uint16),
                }
                pass.draw_indexed(*first..*first + *count, 0, 0..1);
            };
            for d in &draws {
                let bind = |pass: &mut wgpu::RenderPass| {
                    pass.set_bind_group(0, &up.group, &[up.ub_off + d.uniform_offset]);
                    pass.set_bind_group(1, &d.textures, &[]);
                    for (slot, src) in d.streams.iter().enumerate() {
                        match src {
                            Src::Frame(off, len) => pass.set_vertex_buffer(slot as u32, up.buffer.slice(*off..*off + *len)),
                            Src::Static(b) => pass.set_vertex_buffer(slot as u32, b.slice(..)),
                        }
                    }
                };
                let tris = d.index.2 as usize / 3;
                match d.kind {
                    Kind::Plain | Kind::Mixed => {
                        pass.set_pipeline(if d.kind == Kind::Plain { &pipes.plain } else { &pipes.mixed });
                        bind(&mut pass);
                        draw_indexed(&mut pass, &d.index);
                        stats.draw_calls += 1;
                        stats.triangles += tris;
                        stats.mixed_draw_calls += (d.kind == Kind::Mixed) as usize;
                    }
                    Kind::Projected(variant) => {
                        if dirty_depth {
                            pass.set_pipeline(&pipes.reset);
                            pass.draw(0..3, 0..1);
                        }
                        dirty_depth = true;
                        pass.set_pipeline(&pipes.pre[variant]);
                        bind(&mut pass);
                        draw_indexed(&mut pass, &d.pre);
                        pass.set_pipeline(&pipes.color[variant]);
                        draw_indexed(&mut pass, &d.index);
                        stats.draw_calls += 2;
                        stats.projected_draw_calls += 2;
                        stats.triangles += tris + d.pre.2 as usize / 3;
                    }
                }
            }
        }
        Self::composite_pass(&mut encoder, pipes, canvas, self.lines.as_ref(), target);
        queue.submit([encoder.finish()]);
        self.uploader.after_submit();
        self.textures.trim(&active);
        stats.uploads = self.textures.uploads;
        stats.texture_bytes = self.textures.bytes;
        stats.peak_texture_bytes = self.textures.peak_bytes;
        stats.resident_textures = self.textures.resident_count();
        stats.cpu_ms = started.elapsed().as_secs_f64() * 1000.0;
        Ok(stats)
    }

    fn prepare_lines(&mut self, target: &Target) {
        if let Some(l) = &target.lines {
            if self.lines.as_ref().is_none_or(|p| p.format() != target.format) {
                self.lines = Some(lines::LinePipe::new(&self.device, target.format));
            }
            self.lines.as_mut().expect("刚建").prepare(&self.device, &self.queue, l, [target.width, target.height]);
        }
    }

    /// 翻转拷贝通道：画布（GL 行序）翻过来放到 origin，再画细线（下雨）、叠贴图（气泡）
    fn composite_pass(encoder: &mut wgpu::CommandEncoder, pipes: &Pipelines, canvas: &Canvas, lines: Option<&lines::LinePipe>, target: &Target) {
        let mut pass = encoder.begin_render_pass(&wgpu::RenderPassDescriptor {
            label: Some("翻转拷贝"),
            color_attachments: &[Some(wgpu::RenderPassColorAttachment {
                view: target.view,
                depth_slice: None,
                resolve_target: None,
                ops: wgpu::Operations { load: wgpu::LoadOp::Clear(wgpu::Color::TRANSPARENT), store: wgpu::StoreOp::Store },
            })],
            ..Default::default()
        });
        pass.set_pipeline(&pipes.blit);
        pass.set_bind_group(0, &canvas.blit_group, &[]);
        pass.draw(0..3, 0..1);
        if let (Some(l), Some(lp)) = (&target.lines, lines) {
            lp.draw(&mut pass, l, [target.width, target.height]);
        }
        if !target.overlays.is_empty() {
            pass.set_pipeline(&pipes.overlay);
            for o in target.overlays {
                pass.set_bind_group(0, &o.group, &[]);
                pass.draw(0..3, 0..1);
            }
        }
    }

    /// 人物没变、只是上面的东西（雨丝）变了：不重画人物，拿上一帧留着的画布重新合成一次。
    /// 画布还没有、目标格式或 origin 和上次画人物时不同时返回 false（要整帧重画）
    pub fn recomposite(&mut self, target: &Target) -> bool {
        let Some(canvas) = &self.canvas else { return false };
        if canvas.format != target.format || self.blit_last.is_none_or(|b| b.offset != target.origin) || !self.pipelines.contains_key(&target.format) {
            return false;
        }
        self.prepare_lines(target);
        let mut encoder = self.device.create_command_encoder(&wgpu::CommandEncoderDescriptor { label: Some("重新合成") });
        let (pipes, canvas) = (&self.pipelines[&target.format], self.canvas.as_ref().expect("有"));
        Self::composite_pass(&mut encoder, pipes, canvas, self.lines.as_ref(), target);
        self.queue.submit([encoder.finish()]);
        true
    }

    /// 离屏画一帧，回读预乘 RGBA8（行从上到下），尺寸 = 画布尺寸。
    pub fn render_offscreen(&mut self, items: &[Item], view: &View) -> Result<(u32, u32, Vec<u8>, Stats), String> {
        let [w, h] = view.resolve()?.pixels;
        let format = wgpu::TextureFormat::Rgba8Unorm;
        let texture = self.device.create_texture(&wgpu::TextureDescriptor {
            label: Some("离屏"),
            size: wgpu::Extent3d { width: w, height: h, depth_or_array_layers: 1 },
            mip_level_count: 1,
            sample_count: 1,
            dimension: wgpu::TextureDimension::D2,
            format,
            usage: wgpu::TextureUsages::RENDER_ATTACHMENT | wgpu::TextureUsages::COPY_SRC,
            view_formats: &[],
        });
        let tv = texture.create_view(&Default::default());
        let stats = self.render(items, view, &Target { view: &tv, width: w, height: h, format, origin: [0, 0], overlays: &[], lines: None })?;
        let row = (w * 4).div_ceil(256) * 256;
        let buf = self.device.create_buffer(&wgpu::BufferDescriptor { label: Some("回读"), size: (row * h) as u64, usage: wgpu::BufferUsages::COPY_DST | wgpu::BufferUsages::MAP_READ, mapped_at_creation: false });
        let mut enc = self.device.create_command_encoder(&Default::default());
        enc.copy_texture_to_buffer(
            wgpu::TexelCopyTextureInfo { texture: &texture, mip_level: 0, origin: wgpu::Origin3d::ZERO, aspect: wgpu::TextureAspect::All },
            wgpu::TexelCopyBufferInfo { buffer: &buf, layout: wgpu::TexelCopyBufferLayout { offset: 0, bytes_per_row: Some(row), rows_per_image: Some(h) } },
            wgpu::Extent3d { width: w, height: h, depth_or_array_layers: 1 },
        );
        self.queue.submit([enc.finish()]);
        let slice = buf.slice(..);
        let (tx, rx) = std::sync::mpsc::channel();
        slice.map_async(wgpu::MapMode::Read, move |r| {
            let _ = tx.send(r);
        });
        self.device.poll(wgpu::PollType::wait_indefinitely()).map_err(|e| format!("等 GPU 失败：{e}"))?;
        rx.recv().map_err(|e| e.to_string())?.map_err(|e| format!("回读失败：{e}"))?;
        let data = slice.get_mapped_range().map_err(|e| format!("回读映射失败：{e:?}"))?;
        let mut out = Vec::with_capacity((w * h * 4) as usize);
        for y in 0..h as usize {
            out.extend_from_slice(&data[y * row as usize..y * row as usize + (w * 4) as usize]);
        }
        drop(data);
        buf.unmap();
        Ok((w, h, out, stats))
    }
}
