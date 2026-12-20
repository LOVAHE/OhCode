#include <metal_stdlib>
using namespace metal;

struct UsageMarqueeUniforms {
  float4 grid;
  float4 origin;
  float4 state;
  float4 ink;
};

fragment float4 usageMarqueeFragment(float4 position [[position]],
                                     constant UsageMarqueeUniforms &u [[buffer(0)]],
                                     const device float4 *field [[buffer(1)]]) {
  float pitch = u.grid.x, cols = u.grid.y, rows = u.grid.z, sc = u.grid.w;
  float2 o = u.origin.xy;
  float2 S = u.origin.zw;
  bool dark = u.state.x > 0.5;

  float2 g = (position.xy - o) / pitch;
  float2 cell = floor(g);
  if (cell.x < 0.0 || cell.y < 0.0 || cell.x >= cols || cell.y >= rows) return float4(0.0);
  float2 ctr = o + (cell + 0.5) * pitch;
  float d = length(position.xy - ctr);
  float4 f = field[uint(cell.y) * uint(cols) + uint(cell.x)];
  float2 pt = ctr / sc;
  float rr = min(u.state.z, min(S.x, S.y) * 0.5);
  float2 q = abs(pt - S * 0.5) - (S * 0.5 - float2(rr));
  float cap = rr - length(max(q, float2(0.0))) - min(max(q.x, q.y), 0.0);
  float mask = smoothstep(1.5, 7.0, cap);

  float P = clamp(f.w, 0.0, 1.0);
  float a0 = (dark ? 0.07 : 0.085) * u.state.y;
  float top = dark ? 0.96 : 1.0;
  float alpha = a0 + (top - a0) * pow(max(P, 1e-5), dark ? 0.9 : 0.75);
  float rad = (0.25 + 0.17 * pow(max(P, 1e-5), 0.6)) * pitch;
  float cov = clamp(rad - d + 0.5, 0.0, 1.0);
  float halo = 0.22 * P * P * exp(-max(d - rad, 0.0) / (0.12 * pitch)) * (1.0 - cov);
  alpha = (alpha * cov + halo) * mask;

  float3 base = mix(u.ink.rgb, f.rgb, smoothstep(0.0, 0.04, P));
  float3 toward = dark ? float3(1.0) : float3(0.0);
  float core = clamp(P * P, 0.0, 1.0) * u.state.w;
  float3 col = mix(base, toward, core);
  return float4(col * alpha, alpha);
}
