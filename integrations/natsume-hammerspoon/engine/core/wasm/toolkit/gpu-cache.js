/* GPU几何缓冲的唯一所有者：动态裁面可改变长度、两套UV与拓扑。 */
(function (root) {
  'use strict';
  const E = root.NatsumeMotion = root.NatsumeMotion || {};
  class GeometryBuffers {
    constructor(gl, twgl) { this.gl = gl; this.twgl = twgl; this.items = new Map(); this.disposed = false; }
    release(info) {
      const buffers = new Set(Object.values(info.attribs).map(attribute => attribute.buffer));
      if (info.indices) buffers.add(info.indices);
      for (const buffer of buffers) this.gl.deleteBuffer(buffer);
    }
    get(item) {
      if (this.disposed) throw Error('几何缓冲已销毁');
      const gl = this.gl, key = item.slot + '\0' + item.key;
      let info = this.items.get(key);
      const shape = [item.positions.length, item.uv.length, item.indices.length, item.uv2?.length??0,item.depth?.length??0,item.backUV?.length??0,item.surface?.length??0,item.shade?.length??0];
      if (info && shape.some((n, i) => n !== info.shape[i])) { this.release(info); this.items.delete(key); info = null; }
      if (!info) {
        info = this.twgl.createBufferInfoFromArrays(gl, {
          aPosition:{numComponents:2, data:item.positions, drawType:gl.DYNAMIC_DRAW},
          aUV:{numComponents:2, data:item.uv, drawType:item.dynamic ? gl.DYNAMIC_DRAW : gl.STATIC_DRAW},
          ...(item.uv2 ? {aUV2:{numComponents:2,data:item.uv2,drawType:item.dynamic?gl.DYNAMIC_DRAW:gl.STATIC_DRAW}} : {}),
          ...(item.depth ? {aDepth:{numComponents:1,data:item.depth,drawType:gl.DYNAMIC_DRAW}} : {}),
          ...(item.backUV ? {aBackUV:{numComponents:2,data:item.backUV,drawType:gl.DYNAMIC_DRAW}} : {}),
          ...(item.surface ? {aSurface:{numComponents:1,data:item.surface,drawType:gl.DYNAMIC_DRAW}} : {}),
          ...(item.shade ? {aShade:{numComponents:1,data:item.shade,drawType:gl.DYNAMIC_DRAW}} : {}),
          indices:item.indices
        });
        info.shape = shape;
        this.items.set(key, info);
      } else {
        gl.bindBuffer(gl.ARRAY_BUFFER, info.attribs.aPosition.buffer);
        gl.bufferSubData(gl.ARRAY_BUFFER, 0, item.positions);
        if(item.depth){gl.bindBuffer(gl.ARRAY_BUFFER,info.attribs.aDepth.buffer);gl.bufferSubData(gl.ARRAY_BUFFER,0,item.depth);}
        if(item.shade){gl.bindBuffer(gl.ARRAY_BUFFER,info.attribs.aShade.buffer);gl.bufferSubData(gl.ARRAY_BUFFER,0,item.shade);}
        for(const[field,attribute]of [['backUV','aBackUV'],['surface','aSurface']])if(item[field]&&(item.dynamic||info.dynamic||item[field]!==info['source_'+field])){gl.bindBuffer(gl.ARRAY_BUFFER,info.attribs[attribute].buffer);gl.bufferSubData(gl.ARRAY_BUFFER,0,item[field]);}
        if (item.dynamic || info.dynamic || item.uv !== info.sourceUV) {
          gl.bindBuffer(gl.ARRAY_BUFFER, info.attribs.aUV.buffer);
          gl.bufferSubData(gl.ARRAY_BUFFER, 0, item.uv);
        }
        if(item.uv2&&(item.dynamic||info.dynamic||item.uv2!==info.sourceUV2)){
          gl.bindBuffer(gl.ARRAY_BUFFER,info.attribs.aUV2.buffer);gl.bufferSubData(gl.ARRAY_BUFFER,0,item.uv2);
        }
        if (item.dynamic || info.dynamic || item.indices !== info.sourceIndices) {
          gl.bindBuffer(gl.ELEMENT_ARRAY_BUFFER, info.indices);
          gl.bufferSubData(gl.ELEMENT_ARRAY_BUFFER, 0, item.indices);
        }
      }
      info.dynamic = !!item.dynamic;
      info.source_backUV=item.backUV;info.source_surface=item.surface;
      info.sourceUV = item.uv; info.sourceUV2=item.uv2; info.sourceIndices = item.indices;
      return info;
    }
    dispose() {
      if (this.disposed) return;
      for (const info of this.items.values()) this.release(info);
      this.items.clear(); this.disposed = true;
    }
  }
  E.GeometryBuffers = GeometryBuffers;
  if (typeof module === 'object' && module.exports) module.exports = E;
})(globalThis);
