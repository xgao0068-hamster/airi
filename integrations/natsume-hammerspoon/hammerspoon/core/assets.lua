-- 渲染器和外壳配置随代码安装，骨骼包从本机设置指定的位置读取。
local A = {}

local function absOr(path, base)
  if path:sub(1, 1) == "/" then return path end
  return base .. "/" .. path
end

function A.resolveRenderer(cfg)
  cfg = cfg or {}
  local P = require("core.paths")
  local pack = cfg.modulePack or ""
  local root = cfg.assetsRoot or P.assets
  if pack:sub(1, 1) ~= "/" then
    if type(root) ~= "string" or root:sub(1, 1) ~= "/" then
      return nil, "请在本机设置 zhimo.assetsRoot 中填写绝对素材路径，然后重载 Hammerspoon。"
    end
    pack = absOr(pack, root:gsub("/+$", ""))
  end
  return {
    bin = absOr(cfg.nativeBin or "", P.app),
    shellConfig = absOr(cfg.shellConfig or "", P.app),
    pack = pack,
  }
end

return A
