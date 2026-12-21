import { Filter } from '@pixi/core'

const fragmentShader = `
varying vec2 vTextureCoord;

uniform sampler2D uSampler;
uniform float uOpacity;

void main() {
  gl_FragColor = texture2D(uSampler, vTextureCoord) * uOpacity;
}
`

/**
 * Multiplies the pixels of a display object by an opacity.
 *
 * The Cubism renderer of pixi-live2d-display draws a Live2D model straight into the framebuffer.
 * It skips a model with an alpha of 0 and ignores every other alpha, so a model cannot fade with `alpha`.
 * Put this filter last in the filter list of a model that fades. Pixi filters work on premultiplied
 * color, so one multiplication of all four channels fades the color and the coverage together.
 */
export class OpacityFilter extends Filter {
  constructor() {
    super(undefined, fragmentShader, { uOpacity: 1 })
  }

  /** Opacity from 0 to 1. */
  get opacity(): number {
    return this.uniforms.uOpacity as number
  }

  set opacity(value: number) {
    this.uniforms.uOpacity = value
  }
}
