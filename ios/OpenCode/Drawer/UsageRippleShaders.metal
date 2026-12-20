#include <metal_stdlib>
using namespace metal;

struct UsageRippleUniforms {
  float4 grid;
  float4 origin;
  float4 wave;
  float4 look;
  float4 centre;
  float4 tint, tintCore, ink;
};

fragment float4 usageRippleFragment(float4 position [[position]],
                                    constant UsageRippleUniforms &u [[buffer(0)]]) {
  float pitch = u.grid.x, cols = u.grid.y, rows = u.grid.z, sc = u.grid.w;
  float2 g = (position.xy - u.origin.xy) / pitch;
  float2 cell = floor(g);
  if (cell.x < 0.0 || cell.y < 0.0 || cell.x >= cols || cell.y >= rows) return float4(0.0);
  float2 ctr = u.origin.xy + (cell + 0.5) * pitch;
  float d = length(position.xy - ctr);
  bool dark = u.look.x > 0.5;
  float settle = u.look.y;
  float2 S = u.origin.zw;

  float2 pt = ctr / sc;
  float2 rel = pt - u.centre.xy;
  float dist = length(rel);
  float front = u.wave.x, lambda = max(u.wave.y, 1.0), amp = u.wave.z, sharp = u.wave.w;

  float behind = front - dist;
  float inside = smoothstep(-lambda * 0.5, lambda * 0.25, behind);
  float crest = pow(0.5 + 0.5 * cos(6.2831853 * behind / lambda), sharp);
  float reach = max(length(S) * 0.5, 1.0);
  float falloff = mix(1.0, 0.4, smoothstep(0.0, reach, dist));
  float I = 0.05 + amp * 0.6 * crest * falloff * inside;
  float spread = lambda * 0.3;
  I += 0.45 * amp * exp(-behind * behind / (2.0 * spread * spread)) * (1.0 - settle);

  float2 e = rel / max(u.centre.zw, float2(1.0));
  float clear = mix(0.25, 1.0, smoothstep(0.75, 1.3, length(e)));
  float P = clamp(I * clear * u.look.w, 0.0, 1.0);

  float rr = min(u.look.z, min(S.x, S.y) * 0.5);
  float2 q = abs(pt - S * 0.5) - (S * 0.5 - float2(rr));
  float cap = rr - length(max(q, float2(0.0))) - min(max(q.x, q.y), 0.0);
  float mask = smoothstep(1.0, 6.0, cap);

  float a0 = dark ? 0.05 : 0.06;
  float top = dark ? 0.9 : 0.95;
  float alpha = a0 + (top - a0) * pow(max(P, 1e-5), dark ? 0.9 : 0.8);
  float rad = (0.24 + 0.16 * pow(max(P, 1e-5), 0.6)) * pitch;
  float cov = clamp(rad - d + 0.5, 0.0, 1.0);
  float halo = 0.18 * P * P * exp(-max(d - rad, 0.0) / (0.12 * pitch)) * (1.0 - cov);
  alpha = (alpha * cov + halo) * mask;

  float core = clamp(P * P * 1.1, 0.0, 0.9);
  float3 lit = mix(u.tint.rgb, u.tintCore.rgb, core);
  float3 col = mix(u.ink.rgb, lit, smoothstep(0.03, 0.16, P));
  return float4(col * alpha, alpha);
}
