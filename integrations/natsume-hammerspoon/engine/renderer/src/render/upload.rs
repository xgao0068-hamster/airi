//! 每帧数据（新算的顶点、索引、每项 uniform）怎么交给 GPU。
//!
//! 一帧的数据拼成一块：`[顶点][索引][uniform]`（索引起点按 4 对齐，uniform 起点按 256 对齐）。两种交法：
//! - **直写环**（默认，统一内存的 GPU 上）：3 块「GPU 直接读、CPU 能映射」的缓冲轮流用（wgpu 的 MAPPABLE_PRIMARY_BUFFERS），
//!   CPU 直接写进去，不经暂存、不发拷贝命令。
//!   为什么：11-12 查图形内存时发现，只要每帧命令里有一次拷贝（暂存带 / queue.write_buffer 都是先写暂存再 GPU 拷），
//!   Metal 驱动就多占约 30 MB（原生 Metal 小程序同样复现：每帧清屏 39 MB，每帧「拷贝 + 清屏」70 MB），和拷多少无关。
//! - **暂存带**（独显或设备不支持时）：wgpu::util::StagingBelt 拷进一块 GPU 缓冲。环境变量 NATSUME_UPLOAD=belt 强制用它，做对照。
//! 偶尔的上传（贴图、静态数组、翻转拷贝的 uniform）照旧走 queue.write_*，只在出现时拷一次。

use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};

/// 这一帧的数据在哪：缓冲、uniform 绑定组（整块绑定，动态偏移 = ub_off + 每项偏移）、索引和 uniform 的起点
pub struct Uploaded {
    pub buffer: wgpu::Buffer,
    pub group: wgpu::BindGroup,
    pub ib_off: u64,
    pub ub_off: u32,
}

struct Slot {
    buffer: wgpu::Buffer,
    group: wgpu::BindGroup,
    /// 映射好了、GPU 不再读它（map_async 回调置位）
    ready: Arc<AtomicBool>,
}

pub struct Uploader {
    device: wgpu::Device,
    layout: wgpu::BindGroupLayout,
    uniform_size: u64,
    /// Some = 直写环；None = 暂存带
    ring: Option<Vec<Slot>>,
    /// 上一帧用的环位（提交后要重新映射）
    used: Option<usize>,
    belt: wgpu::util::StagingBelt,
    belt_target: Option<(wgpu::Buffer, wgpu::BindGroup)>,
}

const RING: usize = 3;
const USAGE: wgpu::BufferUsages = wgpu::BufferUsages::VERTEX.union(wgpu::BufferUsages::INDEX).union(wgpu::BufferUsages::UNIFORM);

impl Uploader {
    pub fn new(device: &wgpu::Device, layout: &wgpu::BindGroupLayout, uniform_size: u64) -> Self {
        let direct = device.features().contains(wgpu::Features::MAPPABLE_PRIMARY_BUFFERS) && std::env::var("NATSUME_UPLOAD").as_deref() != Ok("belt");
        Uploader {
            device: device.clone(),
            layout: layout.clone(),
            uniform_size,
            ring: direct.then(Vec::new),
            used: None,
            belt: wgpu::util::StagingBelt::new(device.clone(), 1 << 20),
            belt_target: None,
        }
    }

    pub fn mode(&self) -> &'static str {
        if self.ring.is_some() { "直写环" } else { "暂存带" }
    }

    fn group(&self, buffer: &wgpu::Buffer) -> wgpu::BindGroup {
        self.device.create_bind_group(&wgpu::BindGroupDescriptor {
            label: Some("uniform"),
            layout: &self.layout,
            entries: &[wgpu::BindGroupEntry { binding: 0, resource: wgpu::BindingResource::Buffer(wgpu::BufferBinding { buffer, offset: 0, size: wgpu::BufferSize::new(self.uniform_size) }) }],
        })
    }

    /// 拼好一帧的数据交出去。`encoder` 是这一帧的命令（暂存带要往里记拷贝）；提交后调 `after_submit`。
    pub fn upload(&mut self, encoder: &mut wgpu::CommandEncoder, vb: &[u8], ib: &[u8], ub: &[u8]) -> Uploaded {
        let ib_off = (vb.len() as u64).div_ceil(4) * 4;
        let ub_off = (ib_off + ib.len() as u64).div_ceil(256) * 256;
        let len = (ub_off + ub.len() as u64).max(256).div_ceil(4) * 4;
        let mut blob = vec![0u8; len as usize];
        blob[..vb.len()].copy_from_slice(vb);
        blob[ib_off as usize..ib_off as usize + ib.len()].copy_from_slice(ib);
        blob[ub_off as usize..ub_off as usize + ub.len()].copy_from_slice(ub);
        let (buffer, group) = if self.ring.is_some() { self.ring_slot(&blob) } else { self.belt_write(encoder, &blob) };
        Uploaded { buffer, group, ib_off, ub_off: ub_off as u32 }
    }

    fn ring_slot(&mut self, blob: &[u8]) -> (wgpu::Buffer, wgpu::BindGroup) {
        let need = blob.len() as u64;
        let pick = |ring: &Vec<Slot>| ring.iter().position(|s| s.ready.load(Ordering::Acquire) && s.buffer.size() >= need);
        let mut k = pick(self.ring.as_ref().unwrap());
        if k.is_none() {
            // 没有现成的：先收一下回调（GPU 可能已经读完了），还没有就新建一块（映射着建，马上能写）
            let _ = self.device.poll(wgpu::PollType::Poll);
            k = pick(self.ring.as_ref().unwrap());
        }
        let k = match k {
            Some(k) => k,
            None => {
                let size = need.next_power_of_two().max(64 * 1024);
                let buffer = self.device.create_buffer(&wgpu::BufferDescriptor { label: Some("每帧数据（直写）"), size, usage: USAGE | wgpu::BufferUsages::MAP_WRITE, mapped_at_creation: true });
                let group = self.group(&buffer);
                let slot = Slot { buffer, group, ready: Arc::new(AtomicBool::new(true)) };
                let ring = self.ring.as_mut().unwrap();
                // 环满了：换掉一块已经映射好但太小的（没有就扩环，最多 6 块，再多说明 GPU 落后太多，等它）
                match ring.iter().position(|s| s.ready.load(Ordering::Acquire)) {
                    Some(i) => {
                        ring[i] = slot;
                        i
                    }
                    None if ring.len() < RING * 2 => {
                        ring.push(slot);
                        ring.len() - 1
                    }
                    None => {
                        let _ = self.device.poll(wgpu::PollType::wait_indefinitely());
                        let i = ring.iter().position(|s| s.ready.load(Ordering::Acquire)).unwrap_or(0);
                        ring[i] = slot;
                        i
                    }
                }
            }
        };
        let s = &self.ring.as_ref().unwrap()[k];
        s.ready.store(false, Ordering::Release);
        {
            let mut view = s.buffer.slice(..need).get_mapped_range_mut().expect("环位已映射");
            view.copy_from_slice(blob);
        }
        s.buffer.unmap();
        self.used = Some(k);
        (s.buffer.clone(), s.group.clone())
    }

    fn belt_write(&mut self, encoder: &mut wgpu::CommandEncoder, blob: &[u8]) -> (wgpu::Buffer, wgpu::BindGroup) {
        let need = blob.len() as u64;
        if self.belt_target.as_ref().is_none_or(|(b, _)| b.size() < need) {
            let size = need.next_power_of_two().max(64 * 1024);
            let buffer = self.device.create_buffer(&wgpu::BufferDescriptor { label: Some("每帧数据"), size, usage: USAGE | wgpu::BufferUsages::COPY_DST, mapped_at_creation: false });
            let group = self.group(&buffer);
            self.belt_target = Some((buffer, group));
        }
        let (buffer, group) = self.belt_target.clone().unwrap();
        self.belt.write_buffer(encoder, &buffer, 0, wgpu::BufferSize::new(need).unwrap()).copy_from_slice(blob);
        self.belt.finish_and_recall_on_submit(encoder);
        (buffer, group)
    }

    /// 提交之后：直写环把刚用过的那块重新映射（GPU 读完时回调置 ready）
    pub fn after_submit(&mut self) {
        let (Some(ring), Some(k)) = (&self.ring, self.used.take()) else { return };
        let s = &ring[k];
        let ready = s.ready.clone();
        s.buffer.slice(..).map_async(wgpu::MapMode::Write, move |r| {
            if r.is_ok() {
                ready.store(true, Ordering::Release);
            }
        });
    }
}
