//! 叠加贴图（去网页第 3 步：气泡上屏）。文字层（text/）画好的预乘 RGBA 传成一张贴图，
//! 在翻转拷贝通道里画完人物后叠上去（shaders::OVERLAY，1:1 不缩放：气泡按窗口倍率画好的）。

use crate::render::shaders::BlitUniforms;

pub struct Overlay {
    pub(crate) group: wgpu::BindGroup,
    uniform: wgpu::Buffer,
    /// 像素尺寸
    pub size: [u32; 2],
    pub offset: [i32; 2],
    _texture: wgpu::Texture,
}

impl Overlay {
    pub(crate) fn new(device: &wgpu::Device, queue: &wgpu::Queue, layout: &wgpu::BindGroupLayout, width: u32, height: u32, rgba: &[u8], offset: [i32; 2]) -> Self {
        let (width, height) = (width.max(1), height.max(1));
        let texture = device.create_texture(&wgpu::TextureDescriptor {
            label: Some("叠加"),
            size: wgpu::Extent3d { width, height, depth_or_array_layers: 1 },
            mip_level_count: 1,
            sample_count: 1,
            dimension: wgpu::TextureDimension::D2,
            format: wgpu::TextureFormat::Rgba8Unorm,
            usage: wgpu::TextureUsages::TEXTURE_BINDING | wgpu::TextureUsages::COPY_DST,
            view_formats: &[],
        });
        if rgba.len() >= (width * height * 4) as usize {
            queue.write_texture(
                wgpu::TexelCopyTextureInfo { texture: &texture, mip_level: 0, origin: wgpu::Origin3d::ZERO, aspect: wgpu::TextureAspect::All },
                rgba,
                wgpu::TexelCopyBufferLayout { offset: 0, bytes_per_row: Some(4 * width), rows_per_image: Some(height) },
                wgpu::Extent3d { width, height, depth_or_array_layers: 1 },
            );
        }
        let uniform = device.create_buffer(&wgpu::BufferDescriptor { label: Some("叠加"), size: 16, usage: wgpu::BufferUsages::UNIFORM | wgpu::BufferUsages::COPY_DST, mapped_at_creation: false });
        queue.write_buffer(&uniform, 0, bytemuck::bytes_of(&BlitUniforms { offset, size: [width as i32, height as i32] }));
        let view = texture.create_view(&Default::default());
        let group = device.create_bind_group(&wgpu::BindGroupDescriptor {
            label: Some("叠加"),
            layout,
            entries: &[
                wgpu::BindGroupEntry { binding: 0, resource: wgpu::BindingResource::TextureView(&view) },
                wgpu::BindGroupEntry { binding: 1, resource: uniform.as_entire_binding() },
            ],
        });
        Overlay { group, uniform, size: [width, height], offset, _texture: texture }
    }

    /// 挪位置（像素）
    pub fn place(&mut self, queue: &wgpu::Queue, offset: [i32; 2]) {
        if offset != self.offset {
            self.offset = offset;
            queue.write_buffer(&self.uniform, 0, bytemuck::bytes_of(&BlitUniforms { offset, size: [self.size[0] as i32, self.size[1] as i32] }));
        }
    }
}
