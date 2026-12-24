#include <flutter/runtime_effect.glsl>

uniform sampler2D uTexture;
uniform vec2 uSize;
uniform float uTime;
uniform float uStrength;

out vec4 fragColor;

void main() {
  vec2 uv = FlutterFragCoord().xy / uSize;
  vec2 centered = uv - vec2(0.5);
  float radial = 1.0 - smoothstep(0.22, 0.78, length(centered) * 1.35);

  float horizontalWave = sin(uv.y * 10.0 + uTime * 0.82) * 0.55;
  float verticalWave = cos(uv.x * 7.0 - uTime * 0.61) * 0.45;
  vec2 displacement = vec2(horizontalWave, verticalWave) * uStrength * radial;
  vec2 warpedUv = clamp(uv + displacement, vec2(0.0), vec2(1.0));

  vec4 base = texture(uTexture, warpedUv);
  float fringe = uStrength * 0.10;
  float red = texture(
    uTexture,
    clamp(warpedUv + vec2(fringe, 0.0), vec2(0.0), vec2(1.0))
  ).r;
  float blue = texture(
    uTexture,
    clamp(warpedUv - vec2(fringe, 0.0), vec2(0.0), vec2(1.0))
  ).b;

  fragColor = vec4(red, base.g, blue, base.a);
}
