//! 细线（下雨的雨丝）：每条线段一个实例，顶点着色器展成一条带抗锯齿边的细长四边形，预乘 alpha 混合，裁在 `clip` 里。
//! 在翻转拷贝通道里画完人物以后、叠气泡以前画（宿主页 #rain 在人物上面、气泡下面）。没有线时什么都不建、不画。

/// 一批线：`segments` 是目标像素坐标 [x0, y0, x1, y1]（左上原点）；`color` 预乘 RGBA；`width` 像素；`clip` = [x, y, w, h] 像素
pub struct Lines<'a> {
    pub segments: &'a [[f32; 4]],
    pub color: [f32; 4],
    /// 横截面半宽（像素）：覆盖率从中线的 1 线性降到这么远的 0
    pub width: f32,
    pub clip: [u32; 4],
}

const SHADER: &str = r#"
struct L { color: vec4f, viewport: vec2f, width: f32, pad: f32 };
@group(0) @binding(0) var<uniform> u: L;
struct V { @builtin(position) pos: vec4f, @location(0) d: f32 };
@vertex fn vs(@builtin(vertex_index) vi: u32, @location(0) seg: vec4f) -> V {
  let a = seg.xy; let b = seg.zw;
  var dir = b - a;
  if length(dir) < 1e-4 { dir = vec2f(0.0, 1.0); }
  dir = normalize(dir);
  let n = vec2f(-dir.y, dir.x);
  let hw = u.width + 1.0;
  var c = array(vec2f(0.0, -1.0), vec2f(1.0, -1.0), vec2f(0.0, 1.0), vec2f(0.0, 1.0), vec2f(1.0, -1.0), vec2f(1.0, 1.0));
  let k = c[vi];
  let p = mix(a, b, k.x) + n * k.y * hw;
  var o: V;
  o.pos = vec4f(p.x / u.viewport.x * 2.0 - 1.0, 1.0 - p.y / u.viewport.y * 2.0, 0.0, 1.0);
  o.d = k.y * hw;
  return o;
}
@fragment fn fs(i: V) -> @location(0) vec4f {
  // 离中线的距离：三角形的横截面，半宽 = width（宿主页是 1 倍 canvas 上画 1 像素抗锯齿线、再放大到屏幕，横截面就是这样软的）
  let cov = clamp(1.0 - abs(i.d) / u.width, 0.0, 1.0);
  return u.color * cov;
}
"#;

#[repr(C)]
#[derive(Clone, Copy, bytemuck::Pod, bytemuck::Zeroable)]
struct Uniform {
    color: [f32; 4],
    viewport: [f32; 2],
    width: f32,
    pad: f32,
}

pub(crate) struct LinePipe {
    format: wgpu::TextureFormat,
    pipeline: wgpu::RenderPipeline,
    uniform: wgpu::Buffer,
    group: wgpu::BindGroup,
    instances: wgpu::Buffer,
    capacity: usize,
    count: u32,
}

impl LinePipe {
    pub(crate) fn new(device: &wgpu::Device, format: wgpu::TextureFormat) -> Self {
        let module = device.create_shader_module(wgpu::ShaderModuleDescriptor { label: Some("细线"), source: wgpu::ShaderSource::Wgsl(SHADER.into()) });
        let layout = device.create_bind_group_layout(&wgpu::BindGroupLayoutDescriptor {
            label: Some("细线"),
            entries: &[wgpu::BindGroupLayoutEntry { binding: 0, visibility: wgpu::ShaderStages::VERTEX_FRAGMENT, ty: wgpu::BindingType::Buffer { ty: wgpu::BufferBindingType::Uniform, has_dynamic_offset: false, min_binding_size: None }, count: None }],
        });
        let pl = device.create_pipeline_layout(&wgpu::PipelineLayoutDescriptor { label: Some("细线"), bind_group_layouts: &[Some(&layout)], immediate_size: 0 });
        let over = wgpu::BlendComponent { src_factor: wgpu::BlendFactor::One, dst_factor: wgpu::BlendFactor::OneMinusSrcAlpha, operation: wgpu::BlendOperation::Add };
        let attrs = [wgpu::VertexAttribute { format: wgpu::VertexFormat::Float32x4, offset: 0, shader_location: 0 }];
        let pipeline = device.create_render_pipeline(&wgpu::RenderPipelineDescriptor {
            label: Some("细线"),
            layout: Some(&pl),
            vertex: wgpu::VertexState {
                module: &module,
                entry_point: Some("vs"),
                compilation_options: Default::default(),
                buffers: &[Some(wgpu::VertexBufferLayout { array_stride: 16, step_mode: wgpu::VertexStepMode::Instance, attributes: &attrs })],
            },
            primitive: wgpu::PrimitiveState::default(),
            depth_stencil: None,
            multisample: wgpu::MultisampleState::default(),
            fragment: Some(wgpu::FragmentState {
                module: &module,
                entry_point: Some("fs"),
                compilation_options: Default::default(),
                targets: &[Some(wgpu::ColorTargetState { format, blend: Some(wgpu::BlendState { color: over, alpha: over }), write_mask: wgpu::ColorWrites::ALL })],
            }),
            multiview_mask: None,
            cache: None,
        });
        let uniform = device.create_buffer(&wgpu::BufferDescriptor { label: Some("细线"), size: std::mem::size_of::<Uniform>() as u64, usage: wgpu::BufferUsages::UNIFORM | wgpu::BufferUsages::COPY_DST, mapped_at_creation: false });
        let group = device.create_bind_group(&wgpu::BindGroupDescriptor { label: Some("细线"), layout: &layout, entries: &[wgpu::BindGroupEntry { binding: 0, resource: uniform.as_entire_binding() }] });
        let capacity = 64;
        let instances = device.create_buffer(&wgpu::BufferDescriptor { label: Some("细线"), size: (capacity * 16) as u64, usage: wgpu::BufferUsages::VERTEX | wgpu::BufferUsages::COPY_DST, mapped_at_creation: false });
        LinePipe { format, pipeline, uniform, group, instances, capacity, count: 0 }
    }

    pub(crate) fn format(&self) -> wgpu::TextureFormat {
        self.format
    }

    /// 本帧的线交给 GPU（排在本帧命令之前执行）
    pub(crate) fn prepare(&mut self, device: &wgpu::Device, queue: &wgpu::Queue, lines: &Lines, viewport: [u32; 2]) {
        if lines.segments.len() > self.capacity {
            self.capacity = lines.segments.len().next_power_of_two();
            self.instances = device.create_buffer(&wgpu::BufferDescriptor { label: Some("细线"), size: (self.capacity * 16) as u64, usage: wgpu::BufferUsages::VERTEX | wgpu::BufferUsages::COPY_DST, mapped_at_creation: false });
        }
        if !lines.segments.is_empty() {
            queue.write_buffer(&self.instances, 0, bytemuck::cast_slice(lines.segments));
        }
        let u = Uniform { color: lines.color, viewport: [viewport[0] as f32, viewport[1] as f32], width: lines.width, pad: 0.0 };
        queue.write_buffer(&self.uniform, 0, bytemuck::bytes_of(&u));
        self.count = lines.segments.len() as u32;
    }

    pub(crate) fn draw(&self, pass: &mut wgpu::RenderPass<'_>, lines: &Lines, viewport: [u32; 2]) {
        if self.count == 0 {
            return;
        }
        let [x, y, w, h] = lines.clip;
        let (x, y) = (x.min(viewport[0]), y.min(viewport[1]));
        let (w, h) = (w.min(viewport[0] - x), h.min(viewport[1] - y));
        if w == 0 || h == 0 {
            return;
        }
        pass.set_scissor_rect(x, y, w, h);
        pass.set_pipeline(&self.pipeline);
        pass.set_bind_group(0, &self.group, &[]);
        pass.set_vertex_buffer(0, self.instances.slice(..(self.count as u64 * 16)));
        pass.draw(0..6, 0..self.count);
        pass.set_scissor_rect(0, 0, viewport[0], viewport[1]);
    }
}
