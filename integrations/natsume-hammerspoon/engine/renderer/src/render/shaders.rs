//! WGSL 着色器，逐条对应 render.js 里的 GLSL（init / blendProgram / projectedProgram）。对照表见 readme.md。
//! 和 WebGL 的差别只有坐标约定：
//! - wgpu 的裁剪空间 z 在 [0,1]（GL 是 [-1,1]），投影件的 z 按 `(z_gl+1)*0.5` 换算（和 ANGLE 改写 gl_Position.z 的式子相同），深度缓冲里的值和 GL 默认 depthRange(0,1) 下完全相同；
//! - 帧缓冲朝向：GL 帧缓冲第一行在下，wgpu 在上。两边 NDC 的 y 都朝上，直接画图一样，但 MSAA 4 倍的采样点位置是按
//!   帧缓冲坐标定的，上下颠倒后边缘像素盖到的采样点数会不同（几何轮廓上 1/4 级的抗锯齿差，11-11 对照查出）。
//!   所以这里照 GL 的朝向「倒着画」（NDC y 取反，存进去的行序和 GL 一样），resolve 以后再用 BLIT 翻回来交给目标。
//!   这样和 ANGLE-Metal 的 WebGL 逐像素最大差 1。
//! - 采样一律 textureSampleLevel(…, 0)：没有 mipmap（JS 是 LINEAR、不建 mip），结果和 texture2D 相同，又不受 WGSL 统一控制流限制。

/// 每项的 uniform（256 字节一格，动态偏移）。布局要和 WGSL 的 `U` 一致。
#[repr(C)]
#[derive(Clone, Copy, Debug, Default, bytemuck::Pod, bytemuck::Zeroable)]
pub struct Uniforms {
    pub viewport: [f32; 2],
    pub root: [f32; 2],
    pub clip: [f32; 4],
    pub scale: f32,
    pub alpha: f32,
    pub blend: f32,
    pub _pad0: f32,
    pub depth_range: [f32; 2],
    pub _pad1: [f32; 2],
}

const COMMON: &str = r#"
struct U { viewport: vec2f, root: vec2f, clip: vec4f, scale: f32, alpha: f32, blend: f32, pad0: f32, depth_range: vec2f, pad1: vec2f };
@group(0) @binding(0) var<uniform> u: U;
@group(1) @binding(0) var t_image: texture_2d<f32>;
@group(1) @binding(1) var t_image2: texture_2d<f32>;
@group(1) @binding(2) var s_linear: sampler;
// GL：gl_Position.y = 1 - p.y/h*2；这里存成 GL 帧缓冲的行序（第一行在下），所以取反
fn place(a: vec2f) -> vec2f { let p = a * u.scale + u.root; return vec2f(p.x / u.viewport.x * 2.0 - 1.0, -(1.0 - p.y / u.viewport.y * 2.0)); }
fn clipped(w: vec2f) -> bool { return w.x < u.clip.x || w.y < u.clip.y || w.x > u.clip.z || w.y > u.clip.w; }
"#;

/// 普通件（刚体、网格）：`texture2D(uImage,vUV)*uAlpha`。
pub fn plain() -> String {
    format!(
        "{COMMON}
struct V {{ @builtin(position) pos: vec4f, @location(0) uv: vec2f, @location(1) world: vec2f }};
@vertex fn vs(@location(0) a_pos: vec2f, @location(1) a_uv: vec2f) -> V {{ var o: V; o.pos = vec4f(place(a_pos), 0.0, 1.0); o.uv = a_uv; o.world = a_pos; return o; }}
@fragment fn fs(i: V) -> @location(0) vec4f {{ if clipped(i.world) {{ discard; }} return textureSampleLevel(t_image, s_linear, i.uv, 0.0) * u.alpha; }}
"
    )
}

/// 形变件：`mix(texture2D(uImage,vUV),texture2D(uImage2,vUV2),uBlend)*uAlpha`。
pub fn mixed() -> String {
    format!(
        "{COMMON}
struct V {{ @builtin(position) pos: vec4f, @location(0) uv: vec2f, @location(1) uv2: vec2f, @location(2) world: vec2f }};
@vertex fn vs(@location(0) a_pos: vec2f, @location(1) a_uv: vec2f, @location(2) a_uv2: vec2f) -> V {{ var o: V; o.pos = vec4f(place(a_pos), 0.0, 1.0); o.uv = a_uv; o.uv2 = a_uv2; o.world = a_pos; return o; }}
@fragment fn fs(i: V) -> @location(0) vec4f {{ if clipped(i.world) {{ discard; }} return mix(textureSampleLevel(t_image, s_linear, i.uv, 0.0), textureSampleLevel(t_image2, s_linear, i.uv2, 0.0), u.blend) * u.alpha; }}
"
    )
}

/// 投影件。顶点属性次序：位置 0、uv 1、深度 2、[背 uv 3、面材质 4]、[亮度 5]。
/// 深度预通道和颜色通道用同一个着色器（JS 也是同一个 program，只关颜色写），所以预通道也按图的 alpha 丢片元。
pub fn projected(dual: bool, shaded: bool) -> String {
    let mut vin = String::from("@location(0) a_pos: vec2f, @location(1) a_uv: vec2f, @location(2) a_depth: f32");
    let mut vout = String::from("@builtin(position) @invariant pos: vec4f, @location(0) uv: vec2f, @location(1) world: vec2f");
    let mut vset = String::new();
    if dual {
        vin += ", @location(3) a_back_uv: vec2f, @location(4) a_surface: f32";
        vout += ", @location(2) back_uv: vec2f, @location(3) surface: f32";
        vset += "o.back_uv = a_back_uv; o.surface = a_surface;";
    }
    if shaded {
        vin += ", @location(5) a_shade: f32";
        vout += ", @location(4) shade: f32";
        vset += "o.shade = a_shade;";
    }
    // PNG按sRGB、预乘上传。仅着色路径在线性光空间乘亮度，alpha不参与照明。
    let lighting = if shaded {
        "fn linear_channel(c: f32) -> f32 { if c <= 0.04045 { return c / 12.92; } return pow((c + 0.055) / 1.055, 2.4); }
fn srgb_channel(c: f32) -> f32 { if c <= 0.0031308 { return 12.92 * c; } return 1.055 * pow(c, 1.0 / 2.4) - 0.055; }
fn light(c: vec3f, a: f32, shade: f32) -> vec3f { let s = clamp(c / a, vec3f(0.0), vec3f(1.0)); let l = vec3f(linear_channel(s.r), linear_channel(s.g), linear_channel(s.b)) * clamp(shade, 0.0, 1.0); return vec3f(srgb_channel(l.r), srgb_channel(l.g), srgb_channel(l.b)) * a; }"
    } else {
        ""
    };
    let back = if dual { "if i.surface > 0.5 { color = textureSampleLevel(t_image2, s_linear, i.back_uv, 0.0); }" } else { "" };
    let shade = if shaded { "color = vec4f(light(color.rgb, color.a, i.shade), color.a);" } else { "" };
    format!(
        "{COMMON}
struct V {{ {vout} }};
{lighting}
@vertex fn vs({vin}) -> V {{ var o: V;
  // GL：z=-(d-lo)/max(hi-lo,1e-8)*1.8+0.9，再按 depthRange(0,1) 映射到 (z+1)/2
  let z = -(a_depth - u.depth_range.x) / max(u.depth_range.y - u.depth_range.x, 0.00000001) * 1.8 + 0.9;
  o.pos = vec4f(place(a_pos), (z + 1.0) * 0.5, 1.0); o.uv = a_uv; o.world = a_pos; {vset} return o; }}
@fragment fn fs(i: V) -> @location(0) vec4f {{ if clipped(i.world) {{ discard; }}
  var color = textureSampleLevel(t_image, s_linear, i.uv, 0.0); {back}
  if color.a < 0.0039215687 {{ discard; }} {shade}
  return color * u.alpha; }}
"
    )
}

/// 投影件之间「清深度和 stencil」：GL 每个投影件前 gl.clear(DEPTH|STENCIL)；wgpu 渲染通道中途不能清，
/// 画一个盖满视口的三角形，深度写 1、stencil 替换成 0、不写颜色，效果相同。
pub const RESET: &str = r#"
@vertex fn vs(@builtin(vertex_index) i: u32) -> @builtin(position) vec4f {
  let x = f32(i32(i & 1u) * 4 - 1); let y = f32(i32(i >> 1u) * 4 - 1);
  return vec4f(x, y, 1.0, 1.0);
}
@fragment fn fs() -> @location(0) vec4f { return vec4f(0.0); }
"#;

/// 把 GL 行序（第一行在下）的画布上下翻转、按偏移放进目标（textureLoad 逐像素取，不过滤，8 位值不变）。
/// `b.offset` = 画布左上角在目标里的像素位置（可以为负，超出部分裁掉）；画布外的目标像素写透明。
pub const BLIT: &str = r#"
struct B { offset: vec2i, size: vec2i };
@group(0) @binding(0) var src: texture_2d<f32>;
@group(0) @binding(1) var<uniform> b: B;
@vertex fn vs(@builtin(vertex_index) i: u32) -> @builtin(position) vec4f {
  let x = f32(i32(i & 1u) * 4 - 1); let y = f32(i32(i >> 1u) * 4 - 1);
  return vec4f(x, y, 0.0, 1.0);
}
@fragment fn fs(@builtin(position) p: vec4f) -> @location(0) vec4f {
  let c = vec2i(p.xy) - b.offset;
  if c.x < 0 || c.y < 0 || c.x >= b.size.x || c.y >= b.size.y { return vec4f(0.0); }
  return textureLoad(src, vec2i(c.x, b.size.y - 1 - c.y), 0);
}
"#;

/// 叠加（气泡）：贴图 1:1 放在 offset 像素处，不翻转；贴图外输出 0（预乘混合下不改目标）。和 BLIT 共用绑定组布局。
pub const OVERLAY: &str = r#"
struct B { offset: vec2i, size: vec2i };
@group(0) @binding(0) var src: texture_2d<f32>;
@group(0) @binding(1) var<uniform> b: B;
@vertex fn vs(@builtin(vertex_index) i: u32) -> @builtin(position) vec4f {
  let x = f32(i32(i & 1u) * 4 - 1); let y = f32(i32(i >> 1u) * 4 - 1);
  return vec4f(x, y, 0.0, 1.0);
}
@fragment fn fs(@builtin(position) p: vec4f) -> @location(0) vec4f {
  let c = vec2i(p.xy) - b.offset;
  if c.x < 0 || c.y < 0 || c.x >= b.size.x || c.y >= b.size.y { return vec4f(0.0); }
  return textureLoad(src, c, 0);
}
"#;

/// blit 的 uniform（和 WGSL `B` 一致）。
#[repr(C)]
#[derive(Clone, Copy, Debug, Default, PartialEq, bytemuck::Pod, bytemuck::Zeroable)]
pub struct BlitUniforms {
    pub offset: [i32; 2],
    pub size: [i32; 2],
}
