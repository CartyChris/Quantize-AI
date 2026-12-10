// Quantize AI ambient scenes. Everything is procedural: no meshes, no image files.
// Compiled to Scenes.metallib by scripts/build_app.sh. All colours are linear HDR until `composite_f`.
#include <metal_stdlib>
using namespace metal;

struct U {
    float4x4 vp;
    float4 eye;    // xyz position, w = tan(fov/2)
    float4 right;  // w = aspect
    float4 up;
    float4 fwd;
    float4 a, b, c;   // palette (theme or scene), linear
    float4 t;      // x time, y energy 0..1, z pulse 1→0, w seconds since pulse
    float4 m;      // xy mouse -1..1, z light mode 0/1, w themed 0/1
    float4 res;    // xy pixels, z pixel scale (points at 1000pt tall = 1), w detail 0..1
    float4x4 pvp;  // last frame's view-projection, for temporal reprojection
    float4 j;      // xy sub-pixel jitter (NDC), z frame number, w history weight
    float4 k;      // x reprojection distance (0 = per-pixel, in alpha), y world drift along z since last frame
};

constexpr sampler rep(filter::linear, address::repeat);
constexpr sampler cl(filter::linear, address::clamp_to_edge);

// MARK: helpers

static float h11(float n) { n = fract(n * 0.1031); n *= n + 33.33; n *= n + n; return fract(n); }
static float h21(float2 p) { float3 q = fract(p.xyx * 0.1031); q += dot(q, q.yzx + 33.33); return fract((q.x + q.y) * q.z); }
static float3 h13(float n) { float3 q = fract(float3(n) * float3(0.1031, 0.1030, 0.0973)); q += dot(q, q.yzx + 33.33); return fract((q.xxy + q.yzz) * q.zyx); }
static float ign(float2 p) { return fract(52.9829189 * fract(dot(p, float2(0.06711056, 0.00583715)))); }
/// Per-pixel noise that takes a new, evenly spread value each frame. Only for scenes that accumulate over time.
static float tign(float2 p, constant U& u) { return fract(ign(p) + u.j.z * 0.61803399); }
static float ns(texture3d<float> n, float3 p) { return n.sample(rep, p, level(0)).r; }
static float fbm(texture3d<float> n, float3 p, int o) {
    float s = 0, a = 0.5; for (int i = 0; i < o; i++) { s += a * ns(n, p); p = p * 2.03 + float3(0.17, 0.31, 0.73); a *= 0.5; } return s / (1 - pow(0.5, float(o)));
}
static float3 ray(constant U& u, float2 uv) { // uv -1..1, y up
    return normalize(u.fwd.xyz + u.right.xyz * uv.x * u.right.w * u.eye.w + u.up.xyz * uv.y * u.eye.w);
}
static float3 pal(constant U& u, float x) { x = saturate(x); return x < 0.5 ? mix(u.a.rgb, u.b.rgb, x * 2) : mix(u.b.rgb, u.c.rgb, x * 2 - 1); }
static float2x2 rot(float a) { float c = cos(a), s = sin(a); return float2x2(c, s, -s, c); }

/// Anti-aliased star field on the sphere of directions.
static float3 stars(float3 d, float density, float t) {
    float3 col = 0;
    for (int l = 0; l < 2; l++) {
        float s = l == 0 ? 70.0 : 150.0;
        float3 ad = abs(d); float2 uv; float face;
        if (ad.x > ad.y && ad.x > ad.z) { uv = d.yz / ad.x; face = d.x > 0 ? 1 : 2; }
        else if (ad.y > ad.z) { uv = d.xz / ad.y; face = d.y > 0 ? 3 : 4; }
        else { uv = d.xy / ad.z; face = d.z > 0 ? 5 : 6; }
        float2 g = uv * s, id = floor(g), f = fract(g) - 0.5;
        float h = h21(id + face * 71.0 + l * 13.0);
        if (h < density) {
            float3 r = h13(h * 9177.0 + face);
            float dist = length(f - (r.xy - 0.5) * 0.7);
            float core = exp(-dist * dist * 190.0);
            float tw = 0.75 + 0.25 * sin(t * (0.6 + r.z * 1.6) + r.x * 40);
            col += core * tw * pow(r.z, 3.0) * mix(float3(1.0, 0.82, 0.62), float3(0.66, 0.8, 1.0), r.y) * 2.2;
        }
    }
    return col;
}

struct FS { float4 pos [[position]]; float2 uv; };
vertex FS full_v(uint i [[vertex_id]]) {
    float2 p = float2(i == 1 ? 3 : -1, i == 2 ? 3 : -1);
    FS o; o.pos = float4(p, 1, 1); o.uv = p; return o;
}

// MARK: - 1. Quantum Field — a field of weights snapping to fewer and fewer levels

struct QV { float4 pos [[position]]; float3 w; float3 n; float2 uv; float4 nb [[flat]]; float4 d [[flat]]; float isTop [[flat]]; };

static float qHeight(float2 c, float t) {
    float h = sin(c.x * 0.16 + t * 0.35) * cos(c.y * 0.13 - t * 0.28) + 0.6 * sin((c.x + c.y) * 0.09 - t * 0.22) + 0.35 * sin(c.x * 0.31 - c.y * 0.27 + t * 0.5);
    return saturate(h * 0.25 + 0.5);
}
static float qLevels(float2 c, float t) { // how many levels this region is quantized to: a slow sweep from fine to coarse
    float s = 0.5 + 0.5 * sin(length(c - float2(8, -14)) * 0.085 - t * 0.22);
    return exp2(mix(1.6, 5.0, smoothstep(0.1, 0.9, s)));
}
static float2 qSnap(float2 c, constant U& u) { // x height, y how close to a step change
    float L = qLevels(c, u.t.x), h = qHeight(c, u.t.x) * L;
    float f = fract(h), st = smoothstep(0.30, 0.70, f);
    float ring = length(c) - u.t.w * 26.0;
    float pulse = u.t.z * exp(-ring * ring * 0.012);
    return float2((floor(h) + st) / L * 7.5 + pulse * 2.6, saturate(4 * st * (1 - st)) * smoothstep(40.0, 4.0, L) + pulse);
}

vertex QV quantum_v(uint vid [[vertex_id]], uint iid [[instance_id]], constant U& u [[buffer(0)]]) {
    const int N = 112;
    float2 c = float2(int(iid) % N, int(iid) / N) - float2(N) * 0.5;
    float2 s = qSnap(c, u);
    int face = int(vid) / 6, k = int(vid) % 6;
    float2 q = float2((k == 1 || k == 2 || k == 4) ? 1 : 0, (k == 2 || k == 4 || k == 5) ? 1 : 0);
    float3 p, n; float hw = 0.445, H = s.x + 1.2;
    float2 e = (q * 2 - 1) * hw;
    if (face == 0) { p = float3(e.x, H, e.y); n = float3(0, 1, 0); }
    else {
        float y = q.y * H;
        if (face == 1) { p = float3(e.x, y, hw); n = float3(0, 0, 1); }
        else if (face == 2) { p = float3(e.x, y, -hw); n = float3(0, 0, -1); }
        else if (face == 3) { p = float3(hw, y, e.x); n = float3(1, 0, 0); }
        else { p = float3(-hw, y, e.x); n = float3(-1, 0, 0); }
    }
    QV o; o.w = p + float3(c.x, 0, c.y); o.n = n; o.uv = q; o.isTop = face == 0;
    o.nb = float4(qSnap(c + float2(1, 0), u).x, qSnap(c - float2(1, 0), u).x, qSnap(c + float2(0, 1), u).x, qSnap(c - float2(0, 1), u).x) + 1.2;
    o.d = float4(s.x / 7.5, s.y, h21(c + 3.1), H);
    o.pos = u.vp * float4(o.w, 1);
    return o;
}

static float3 qSky(float3 d, constant U& u) {
    float y = d.y;
    float3 dark = mix(u.b.rgb * 0.030 + 0.003, float3(0.002, 0.003, 0.008), smoothstep(-0.05, 0.40, y)) + mix(u.b.rgb, u.c.rgb, 0.5 + 0.5 * d.x) * 0.11 * exp(-abs(y + 0.04) * 8.0);
    float3 light = mix(float3(0.80, 0.83, 0.92), float3(0.50, 0.60, 0.86), smoothstep(-0.05, 0.6, y)) + u.a.rgb * 0.04;
    return mix(dark, light, u.m.z);
}
fragment float4 quantum_bg(FS in [[stage_in]], constant U& u [[buffer(0)]]) { return float4(qSky(ray(u, in.uv), u), 1); }

fragment float4 quantum_f(QV in [[stage_in]], constant U& u [[buffer(0)]]) {
    float light = u.m.z;
    float3 V = normalize(u.eye.xyz - in.w), N = in.n;
    float2 e = in.uv * 2 - 1;
    float aa = fwidth(in.uv.x) * 2;
    float edge;
    if (in.isTop > 0.5) {
        float2 b = smoothstep(0.78, 1.0, abs(e)) * sign(e);
        N = normalize(N + float3(b.x, 0, b.y) * 0.75);
        edge = smoothstep(0.80 - aa, 0.96, max(abs(e.x), abs(e.y)));
    } else {
        float down = in.d.w - in.w.y;
        N = normalize(N + float3(0, smoothstep(0.14, 0.0, down) * 0.8, 0));
        edge = smoothstep(0.07 + aa, 0.015, down);
    }
    edge = mix(edge, 0.22, smoothstep(0.25, 0.9, aa));      // sub-pixel edges settle to their average instead of crawling
    // occlusion from taller neighbours, worked out analytically
    float ao;
    if (in.isTop > 0.5) {
        float4 rise = saturate((in.nb - in.d.w) * 0.55);
        float4 prox = float4(in.uv.x, 1 - in.uv.x, in.uv.y, 1 - in.uv.y);
        ao = 1 - dot(rise, prox * prox) * 0.42;
    } else {
        float nbH = N.x > 0.5 ? in.nb.x : (N.x < -0.5 ? in.nb.y : (N.z > 0.5 ? in.nb.z : in.nb.w));
        ao = mix(0.10, 1.0, smoothstep(nbH - 1.6, nbH + 1.0, in.w.y));
    }
    ao = saturate(ao);
    float3 L = normalize(float3(-0.55, 0.62, -0.42)), Hh = normalize(L + V);
    float3 hue = pal(u, in.d.x * 1.15 + (in.d.z - 0.5) * 0.14);
    float3 alb = mix(hue * 0.075 + 0.006, mix(float3(0.66), hue, 0.40) , light);
    float diff = saturate(dot(N, L)), fr = pow(1 - saturate(dot(N, V)), 4.0);
    float spec = pow(saturate(dot(N, Hh)), 70.0) * 1.6 + pow(saturate(dot(N, Hh)), 12.0) * 0.16;
    float3 R = reflect(-V, N);
    float3 env = qSky(R, u) * (light > 0.5 ? 0.5 : 2.4);
    float3 col = alb * (diff * (light > 0.5 ? 1.25 : 1.9) + mix(0.28, 0.62, light)) * ao;
    col += (spec * mix(hue, float3(1), 0.65) * (light > 0.5 ? 0.35 : 1.2) + env * (0.04 + fr * 0.62)) * ao;
    float glow = in.d.y * (0.75 + 0.6 * u.t.y) + u.t.y * 0.10 * smoothstep(0.55, 1.0, in.d.x);
    col += hue * edge * (glow * (light > 0.5 ? 0.9 : 2.6) + (light > 0.5 ? 0.0 : 0.05 + 0.10 * in.d.x));
    col += hue * glow * in.isTop * (light > 0.5 ? 0.12 : 0.22);
    float dist = length(in.w - u.eye.xyz);
    float fog = 1 - exp(-pow(dist * 0.0165, 2.2));
    return float4(mix(col, qSky(-V, u), saturate(fog)), 1);
}

// MARK: - 2. Spiral Galaxy — procedural star sprites

struct PV { float4 pos [[position]]; float size [[point_size]]; float4 col [[flat]]; };

static float armDensity(float r, float ang) { return max(0.5 + 0.5 * cos(2 * (ang - 2.6 * log(r + 0.28) * 1.15)), 1e-4); } // never 0: pow() of a tiny negative is NaN

vertex PV galaxy_v(uint id [[vertex_id]], constant U& u [[buffer(0)]], constant int& soft [[buffer(1)]], texture3d<float> nz [[texture(0)]]) {
    float3 r = h13(float(id) + 1.7 + soft * 5000.0), q = h13(float(id) * 1.37 + 91.0 + soft * 777.0);
    float rad = soft ? 0.5 + 8.0 * pow(r.x, 0.8) : 0.05 + 10.5 * pow(r.x, 0.72);
    float bulge = exp(-rad * 0.95);
    // pick the arm, then scatter around it with a tight core
    float arm = floor(q.x * 2.0) * M_PI_F;
    float sc = (q.y + q.z + r.y - 1.5) * 0.9;
    float spread = sc * (0.42 + 0.80 * abs(sc)) * mix(1.0, 2.6, bulge) + (fract(q.z * 17.0) > 0.80 ? (q.y - 0.5) * 5.0 : 0);
    float ang = arm + 2.6 * log(rad + 0.28) * 1.15 + spread / (0.55 + rad * 0.16);
    float spin = u.t.x * 0.011;                  // the arms are a density wave: they turn as one and never wind up
    float y = (r.y + r.z + q.x - 1.5) * (0.07 + 0.85 * exp(-rad * 1.35));
    float3 p = float3(cos(ang - spin) * rad, y, sin(ang - spin) * rad);
    float d = distance(p, u.eye.xyz);
    float clump = fbm(nz, float3(cos(ang) * rad, 0.13, sin(ang) * rad) * 0.075, 3);
    PV o; o.pos = u.vp * float4(p, 1);
    float px = u.res.y / (2 * u.eye.w);
    float3 warm = mix(float3(1.0, 0.70, 0.40), u.a.rgb * 1.2 + 0.25, u.m.w * 0.6);
    float3 cool = mix(u.a.rgb, u.b.rgb, r.z) * 1.0 + 0.16, hii = u.c.rgb;
    float3 col = mix(cool, warm, saturate(bulge * 1.8 + (q.z > 0.82 ? 0.5 : 0)));
    float ring = length(p.xz) - u.t.w * 5.0, wave = u.t.z * exp(-ring * ring * 1.6);
    if (soft) {
        bool hot = q.y > 0.80 && bulge < 0.25;
        col = mix(cool * 0.75, warm * 0.9, saturate(bulge * 2.2)); if (hot) col = hii * 1.6;
        float sz = (hot ? 0.20 : 1.15) * (0.5 + q.z);
        o.size = min(sz * px / d, 190.0 * u.res.z);
        o.col = float4(col * (hot ? 0.11 : 0.030) * smoothstep(0.38, 0.62, clump) * (1 + 0.6 * u.t.y + wave * 3), 1);
    } else {
        float rare = fract(r.z * 71.7), mag = 0.30 + 2.4 * pow(rare, 24.0);
        float tw = 0.85 + 0.15 * sin(u.t.x * (0.5 + q.x * 2) + r.x * 90);
        float sz = (0.0105 + 0.016 * pow(rare, 30.0)) * px / d;
        float mn = 1.15 * max(u.res.z, 0.6);
        float e = min(1.0, (sz * sz) / (mn * mn));       // keep energy constant when a star is smaller than a pixel
        o.size = max(sz, mn) * 2.0;
        o.col = float4(col * mag * tw * (0.22 + 0.95 * smoothstep(0.40, 0.60, clump)) * e * (1.15 + 0.6 * u.t.y + wave * 4), 0);
    }
    return o;
}
fragment float4 galaxy_f(PV in [[stage_in]], float2 pc [[point_coord]]) {
    float2 q = (pc - 0.5) * 2; float d2 = dot(q, q);   // squared: length(0) is NaN under fast math
    float f = in.col.a > 0.5 ? pow(saturate(1 - d2), 2.6) : exp(-d2 * 5.0) * step(d2, 1.0);
    return float4(in.col.rgb * f, 0);
}
fragment float4 galaxy_bg(FS in [[stage_in]], constant U& u [[buffer(0)]], texture3d<float> nz [[texture(0)]]) {
    float3 d = ray(u, in.uv);
    float3 col = float3(0.0016, 0.0020, 0.0050);
    float n = fbm(nz, d * 0.16 + 0.3, 5), n2 = fbm(nz, d * 0.30 + 2.1, 4);
    col += mix(u.b.rgb, u.c.rgb, n2) * pow(saturate(n * 1.7 - 0.62), 2.0) * 0.07;
    col += stars(d, 0.22, u.t.x) * 0.55;
    // bulge glow: closest approach of the ray to the core, flattened on the disc's axis
    float3 s = float3(1, 1.75, 1), e = u.eye.xyz * s, dd = normalize(d * s);
    float b = length(cross(e, dd));
    float3 warm = mix(float3(1.0, 0.66, 0.36), u.a.rgb + 0.2, u.m.w * 0.5);
    col += warm * (0.62 * exp(-b * b * 2.1) + 0.16 * exp(-b * 0.85)) * (1 + 0.35 * u.t.y);
    // disc haze
    float tt = -u.eye.y / d.y;
    if (tt > 0) {
        float3 p = u.eye.xyz + d * tt; float r = length(p.xz), an = atan2(p.z, p.x);
        float spin = u.t.x * 0.011;
        float arm = pow(armDensity(r, an + spin), 1.6);
        float2 q = rot(spin) * p.xz;
        float dust = fbm(nz, float3(q.x, 0.4, q.y) * 0.085, 5);
        float haze = exp(-r * 0.36) * (0.10 + 0.90 * arm) * smoothstep(0.34, 0.66, dust);
        col += mix(warm, mix(u.a.rgb, u.b.rgb, saturate(r * 0.12)), saturate(r * 0.42)) * haze * 0.72;
        float lane = smoothstep(0.50, 0.66, fbm(nz, float3(q.x, 1.7, q.y) * 0.16, 4)) * exp(-pow(r - 2.6, 2.0) * 0.18) * pow(armDensity(r, an + spin + 0.55), 2.0);
        col *= 1 - 0.72 * lane;
    }
    return float4(col, 1);
}

// MARK: - 3. Event Horizon — light bent around a black hole

fragment float4 horizon_f(FS in [[stage_in]], constant U& u [[buffer(0)]], texture3d<float> nz [[texture(0)]]) {
    float3 d = ray(u, in.uv + u.j.xy), p = u.eye.xyz;
    float3 h = cross(p, d); float h2 = dot(h, h);
    float3 col = 0; float trans = 1; bool hit = false;
    float jit = tign(in.pos.xy, u);
    // Rays that pass far from the hole barely bend and can take long strides.
    float closest = length(h) / length(d);
    int steps = closest > 14 ? 26 : int(mix(64, 96, u.res.w));
    const float rin = 2.7, rout = 11.0;
    for (int i = 0; i < steps; i++) {
        float r2 = dot(p, p), r = sqrt(r2);
        if (r < 1.0) { hit = true; break; }
        if (r > 40 && dot(p, d) > 0) break;
        float dt = clamp(0.16 * (r - 0.6), 0.05, 2.6) * (closest > 14 ? 1.6 : 1.0);
        if (i == 0) dt *= 0.5 + jit * 0.5;
        d += -1.5 * h2 * p / (r2 * r2 * r) * dt;
        float3 q = p + d * dt;
        if (p.y * q.y < 0) {
            float f = p.y / (p.y - q.y); float3 x = mix(p, q, f); float xr = length(x.xz);
            if (xr > rin && xr < rout) {
                float an = atan2(x.z, x.x), om = 1.6 / pow(xr, 1.5), T = u.t.x * 0.55;
                // two out-of-phase copies cross-fade so the streaks never wind up
                float ph = T * 0.08, fa = fract(ph), fb = fract(ph + 0.5);
                float sa = 0, w = abs(fa * 2 - 1);
                for (int k = 0; k < 2; k++) {
                    float fr = k == 0 ? fa : fb, seed = k == 0 ? floor(ph) : floor(ph + 0.5) + 17.3;
                    float a2 = an + om * (fr - 0.5) * 16.8 + T * 0.10;   // shear is bounded by the cross-fade; the rest turns rigidly
                    float3 c3 = float3(cos(a2), sin(a2), 0) * 0.55;
                    float n = fbm(nz, float3(c3.x, c3.y, xr * 0.42 + seed), 4) * 0.62 + ns(nz, float3(c3.xy * 0.6, xr * 1.6 + seed)) * 0.38;
                    sa += n * (k == 0 ? 1 - w : w);
                }
                float band = smoothstep(rin, rin + 0.5, xr) * pow(saturate(1 - (xr - rin) / (rout - rin)), 1.5);
                float dens = saturate(pow(saturate(sa * 1.75 - 0.36), 1.7) * band * 1.5);
                float3 tang = normalize(float3(-x.z, 0, x.x));
                float beta = 0.52 * sqrt(rin / xr);
                float dop = pow(1 / (1 - beta * dot(tang, -normalize(d))), 3.0) * 0.62;
                float temp = saturate((rin + 2.6 - xr) / 5.5 + 0.50) * (0.7 + 0.3 * dop);
                float3 hot = mix(float3(1.0, 0.30, 0.06), float3(1.0, 0.72, 0.36), smoothstep(0.1, 0.62, temp));
                hot = mix(hot, float3(0.82, 0.90, 1.0), smoothstep(0.72, 1.25, temp));
                float3 th = mix(u.c.rgb, mix(u.b.rgb, u.a.rgb, smoothstep(0.1, 0.6, temp)), smoothstep(0.0, 0.5, temp)); th = mix(th, float3(1), smoothstep(0.75, 1.3, temp));
                hot = mix(hot, th * 1.15, u.m.w);
                float ring = xr - u.t.w * 4.0;
                float wave = u.t.z * exp(-ring * ring * 1.2);
                col += trans * hot * dens * dop * (2.6 + 1.3 * u.t.y + 5 * wave);
                trans *= 1 - dens * 0.78;
            }
        }
        p = q;
    }
    if (!hit) {
        d = normalize(d);
        float n = fbm(nz, d * 0.17 + 1.3, 5);
        float3 neb = mix(u.b.rgb, u.c.rgb, fbm(nz, d * 0.3, 3)) * pow(saturate(n * 1.8 - 0.72), 2.0) * 0.16;
        col += trans * (stars(d, 0.17, u.t.x) * 0.6 + neb + float3(0.0010, 0.0012, 0.0026));
    }
    return float4(col, 1);
}

// MARK: - 4. Aurora Fjord

static float3 aurora(float3 d, constant U& u, texture3d<float> nz, float jit, int steps) {
    if (d.y < 0.02) return 0;
    float3 acc = 0; float t = u.t.x;
    for (int i = 0; i < steps; i++) {
        float f = (float(i) + jit) / float(steps);
        float H = mix(7.0, 22.0, f * f);
        float3 p = d * (H / (d.y + 0.10));
        float2 q = p.xz * 0.0075;
        float2 wp = float2(ns(nz, float3(q * 0.5, t * 0.0012)), ns(nz, float3(q * 0.5 + 0.42, t * 0.0015))) - 0.5;
        q += wp * 0.22;
        // three long ribbons that wander along the valley
        float curtain = 0;
        for (int k = 0; k < 3; k++) {
            float path = (ns(nz, float3(q.y * 0.55 + k * 0.31, k * 0.37, t * 0.0010)) - 0.5) * 0.36 + (k - 1) * 0.21 + 0.02;
            float dx = (q.x - path) * 46.0;
            curtain += exp(-dx * dx) * (0.25 + 0.75 * smoothstep(0.36, 0.68, ns(nz, float3(q.y * 0.9 + k, 0.2 + k * 0.17, t * 0.0030)))) * (k == 1 ? 1.0 : 0.65);
        }
        float rays = 0.12 + 0.88 * smoothstep(0.22, 0.78, ns(nz, float3(q * 5.5, t * 0.006)) * 0.65 + ns(nz, float3(q * 17.0, t * 0.012)) * 0.35);
        float3 col = mix(mix(u.a.rgb, u.b.rgb, smoothstep(0.0, 0.42, f)), u.c.rgb, smoothstep(0.34, 0.95, f));
        acc += col * curtain * rays * exp(-f * 2.5) * smoothstep(0.0, 0.05, f);
    }
    return acc / float(steps) * smoothstep(0.02, 0.24, d.y) * (7.0 + 3.5 * u.t.y + 7 * u.t.z);
}
static float3 fjordSky(float3 d, constant U& u, texture3d<float> nz, float jit, int steps, bool withStars) {
    float y = max(d.y, 0.0);
    float3 col = mix(float3(0.020, 0.046, 0.070), float3(0.0022, 0.0045, 0.013), smoothstep(0.0, 0.5, y));
    col += u.a.rgb * 0.05 * exp(-y * 6.0);
    if (withStars) col += stars(d, 0.24, u.t.x) * 0.75 * smoothstep(0.02, 0.3, y);
    return col + aurora(d, u, nz, jit, steps);
}
fragment float4 fjord_bg(FS in [[stage_in]], constant U& u [[buffer(0)]], texture3d<float> nz [[texture(0)]]) {
    float3 d = ray(u, in.uv);
    float jit = tign(in.pos.xy, u);
    int st = int(mix(16, 26, u.res.w));
    if (d.y >= 0) return float4(fjordSky(d, u, nz, jit, st, true), 1);
    float dist = u.eye.y / max(-d.y, 0.002);
    float3 p = u.eye.xyz + d * dist;
    float2 w = float2(ns(nz, float3(p.x * 0.16, p.z * 0.07 - u.t.x * 0.02, u.t.x * 0.035)), ns(nz, float3(p.x * 0.16 + 0.3, p.z * 0.07, u.t.x * 0.035 + 2))) - 0.5;
    w += (float2(ns(nz, float3(p.xz * 1.3, u.t.x * 0.06)), ns(nz, float3(p.xz * 1.3 + 7, u.t.x * 0.06))) - 0.5) * 0.45;
    float fade = exp(-dist * 0.035);
    float3 N = normalize(float3(w.x * 0.045 * fade, 1, w.y * 0.11 * fade));
    float3 R = reflect(d, N); R.y = abs(R.y);
    float fr = 0.10 + 0.90 * pow(1 - saturate(-dot(d, N)), 4.0);
    float3 col = fjordSky(R, u, nz, jit, st / 2, false) * fr + float3(0.0015, 0.006, 0.010);
    return float4(col, 1);
}

struct TV { float4 pos [[position]]; float3 w; float3 n; float mir [[flat]]; };
static float terrain(float2 p, texture3d<float> nz) {
    float ch = abs(p.x - sin(p.y * 0.10) * 1.6);                     // the fjord's water channel
    float rise = smoothstep(2.4, 13.0, ch) + 0.85 * smoothstep(23.0, 37.0, p.y) * (1 - 0.35 * smoothstep(0.0, 5.0, ch) );
    float h = 0, a = 0.5; float2 q = p * 0.0105 + 0.21;
    float prev = 1;
    for (int i = 0; i < 5; i++) {
        float n = ns(nz, float3(q, 0.37 + i * 0.13)); n = n * 2 - 1; n = 1 - sqrt(n * n + 0.014);   // rounded crease: a hard one makes glassy shards
        h += a * n * prev; prev = saturate(n * 1.1); q = q * 2.13 + 0.31; a *= 0.47;
    }
    return rise * (0.3 + h * h * 8.2) - 0.5 * (1 - smoothstep(1.8, 3.4, ch));
}
vertex TV fjord_v(uint vid [[vertex_id]], uint iid [[instance_id]], constant U& u [[buffer(0)]], texture3d<float> nz [[texture(0)]]) {
    const int NX = 320, NZ = 160;
    int c = int(vid) / 6, k = int(vid) % 6, x = c % NX, z = c / NX;
    x += (k == 1 || k == 2 || k == 4); z += (k == 2 || k == 4 || k == 5);
    float fz = float(z) / NZ; float wz = 3.0 + 41.0 * fz * (0.55 + 0.45 * fz);
    float halfW = 10 + wz * 0.85;
    float2 p = float2((float(x) / NX * 2 - 1) * halfW, wz);
    float h = terrain(p, nz), e = 0.12 + wz * 0.005;
    float3 n = normalize(float3(h - terrain(p + float2(e, 0), nz), e, h - terrain(p + float2(0, e), nz)));
    TV o; o.w = float3(p.x, h, p.y); o.n = n; o.mir = iid;
    float3 wp = o.w;
    if (iid == 1) {
        wp.y = -wp.y;
        wp.x += (ns(nz, float3(p.x * 0.2, wp.y * 0.8 + u.t.x * 0.05, u.t.x * 0.04)) - 0.5) * 0.32 * smoothstep(0.0, 2.0, -wp.y);
    }
    o.pos = u.vp * float4(wp, 1);
    return o;
}
fragment float4 fjord_f(TV in [[stage_in]], constant U& u [[buffer(0)]], texture3d<float> nz [[texture(0)]]) {
    if (in.w.y < 0) discard_fragment();
    float3 N = normalize(in.n);
    float dt = fbm(nz, in.w * float3(0.11, 0.16, 0.11), 4) - 0.5, fine = fbm(nz, in.w * 0.35, 3) - 0.5;
    N = normalize(N + float3(dt, 0, fine) * 0.9);
    float snow = smoothstep(0.50, 0.72, N.y + dt * 0.45 + (in.w.y - 3.0) * 0.055) * smoothstep(0.15, 1.1, in.w.y + dt);
    float3 rock = mix(float3(0.030, 0.034, 0.042), float3(0.075, 0.074, 0.080), saturate(dt + 0.5));
    float3 alb = mix(rock, float3(0.62, 0.70, 0.80), snow);
    float3 moon = normalize(float3(-0.62, 0.40, -0.48));
    float shadow = saturate(dot(N, moon));
    float3 au = (mix(u.a.rgb, u.b.rgb, 0.45) * 0.20) * (1 + 0.9 * u.t.y + 2 * u.t.z) * saturate(N.y * 0.6 + 0.4);
    float3 col = alb * (float3(0.40, 0.50, 0.72) * shadow * 0.80 + au + float3(0.015, 0.022, 0.034));
    float dist = length(in.w - u.eye.xyz);
    float fog = 1 - exp(-pow(dist * 0.023, 2.0) - dist * 0.004);
    float3 fc = float3(0.014, 0.034, 0.056) + u.a.rgb * 0.026;
    col = mix(col, fc, saturate(fog * exp(-max(in.w.y - 2.5, 0.0) * 0.10)));
    col = mix(col, fc * 1.3, 0.35 * exp(-in.w.y * 2.2) * smoothstep(4.0, 22.0, dist)); // mist on the waterline
    if (in.mir > 0.5) col = col * 0.50 + float3(0.001, 0.005, 0.009);
    return float4(col, 1);
}

// MARK: - 5. Abyss — pulsing jellyfish in deep water

static float3 waterCol(float3 d, constant U& u) {
    float y = d.y * 0.5 + 0.5;
    float3 top = mix(float3(0.016, 0.150, 0.245), u.a.rgb * 0.22, u.m.w * 0.75);
    float3 deep = mix(float3(0.0006, 0.004, 0.015), u.c.rgb * 0.010, u.m.w * 0.6);
    return mix(deep, top, pow(saturate(y), 3.4));
}
fragment float4 abyss_bg(FS in [[stage_in]], constant U& u [[buffer(0)]], texture3d<float> nz [[texture(0)]]) {
    float3 d = ray(u, in.uv);
    float3 col = waterCol(d, u);
    float2 s = in.uv * float2(u.right.w, 1) - float2(-0.35, 1.75);
    float an = atan2(s.x, -s.y), r = length(s);
    float shafts = ns(nz, float3(an * 0.85, u.t.x * 0.011, 0.2)) * 0.6 + ns(nz, float3(an * 2.4, -u.t.x * 0.016, 0.7)) * 0.4;
    shafts = pow(saturate(shafts * 1.7 - 0.55), 1.9);
    col += (mix(float3(0.16, 0.52, 0.62), u.a.rgb * 0.8, u.m.w * 0.7)) * shafts * exp(-r * 0.85) * 0.72 * (1 + 0.4 * u.t.y);
    col += float3(0.10, 0.36, 0.46) * exp(-r * r * 1.4) * 0.6;
    col += u.b.rgb * 0.012 * smoothstep(0.35, 0.75, fbm(nz, float3(in.uv * 0.13, u.t.x * 0.002), 4));
    return float4(col, 1);
}

struct JV { float4 pos [[position]]; float3 w; float3 n; float2 uv; float4 d [[flat]]; };
static float3 jCenter(int j, float t, thread float& scale, thread float& ph, thread float& beat) {
    float3 r = h13(float(j) * 7.3 + 2.1), q = h13(float(j) * 3.9 + 40.0);
    ph = r.x * 6.28; scale = mix(0.30, 0.78, r.y * r.y);
    float sp = 0.75 + q.y * 0.5; beat = t * sp * 1.25 + ph;
    float z = mix(2.2, -7.5, (float(j) + 0.5 * r.z) / 11.0);
    float lane = fract(float(j) * 0.618034) * 2 - 1;
    float yr = 4.6 - z * 0.45;
    float y = fract(q.x + t * 0.0085 * sp) * 2 * yr - yr;
    float x = lane * (3.2 - z * 0.62) + sin(t * 0.10 + ph) * 0.45;
    return float3(x, y + 0.10 * sin(beat - 0.9), z);
}
static float3 bellPoint(float2 uv, float beat, float ph) {
    float u = uv.x, an = uv.y * 2 * M_PI_F;
    float sq = 0.5 + 0.5 * sin(beat);                       // 1 = contracted
    float th = u * mix(1.78, 1.52, sq);
    float R = sin(th) * mix(1.10, 0.86, sq * u) * (1 + 0.045 * cos(an * 8 + ph) * smoothstep(0.6, 1.0, u));
    float y = cos(th) * mix(0.74, 0.92, sq);
    R *= 1 + 0.03 * sin(an * 3 + beat * 0.7);
    return float3(cos(an) * R, y, sin(an) * R);
}
static float3x3 jTilt(float ph, float t) {
    float a = 0.28 * sin(t * 0.16 + ph), b = 0.22 * cos(t * 0.13 + ph * 1.7);
    float3 up = normalize(float3(a, 1, b)), x = normalize(cross(up, float3(0.02, 0, 1))), z = cross(x, up);
    return float3x3(x, up, z);
}
vertex JV bell_v(uint vid [[vertex_id]], uint iid [[instance_id]], constant U& u [[buffer(0)]]) {
    const int NU = 22, NV = 44;
    int c = int(vid) / 6, k = int(vid) % 6, a = c / NV, b = c % NV;
    a += (k == 1 || k == 2 || k == 4); b += (k == 2 || k == 4 || k == 5);
    float scale, ph, beat; float3 ctr = jCenter(int(iid), u.t.x, scale, ph, beat);
    float2 uv = float2(float(a) / NU, float(b) / NV);
    float3 p = bellPoint(uv, beat, ph), du = bellPoint(uv + float2(0.02, 0), beat, ph) - p, dv = bellPoint(uv + float2(0, 0.01), beat, ph) - p;
    float3x3 M = jTilt(ph, u.t.x);
    float3 n = cross(dv, du); n = length(n) > 1e-7 ? normalize(n) : float3(0, 1, 0);
    JV o; o.w = ctr + M * (p * scale); o.n = M * n; o.uv = uv; o.d = float4(h11(float(iid) + 0.7), ph, scale, beat);
    o.pos = u.vp * float4(o.w, 1);
    return o;
}
static float3 jHue(float k, constant U& u) { return pal(u, k * 1.1); }
fragment float4 bell_f(JV in [[stage_in]], constant U& u [[buffer(0)]]) {
    float3 V = normalize(u.eye.xyz - in.w);
    float fr = pow(1 - abs(dot(normalize(in.n), V)), 1.9);
    float an = in.uv.y * 2 * M_PI_F;
    float ribs = pow(0.5 + 0.5 * cos(an * 16), 10.0) * smoothstep(0.12, 0.4, in.uv.x);
    float spots = smoothstep(0.82, 1.0, sin(an * 8 + 0.6) * sin(in.uv.x * 22.0)) * smoothstep(0.3, 0.6, in.uv.x);
    float core = exp(-in.uv.x * in.uv.x * 7.0);
    float rim = smoothstep(0.90, 1.0, in.uv.x);
    float beatGlow = 0.6 + 0.4 * sin(in.d.w - in.uv.x * 2.2);
    float3 hue = jHue(in.d.x, u), hot = mix(hue, float3(1), 0.45);
    float3 col = hue * (0.10 + fr * 0.95) + hot * (ribs * 0.16 + spots * 0.22 + core * 0.42 * beatGlow + rim * 0.55 * beatGlow);
    float dist = length(in.w - u.eye.xyz), vis = exp(-max(dist - 3.0, 0.0) * 0.135);
    float a = saturate(0.10 + fr * 0.42 + core * 0.18 + rim * 0.2) * vis;
    return float4(col * (0.85 + 0.9 * u.t.y + 1.8 * u.t.z) * vis * 0.72, a * 0.35);
}
vertex JV tent_v(uint vid [[vertex_id]], uint iid [[instance_id]], constant U& u [[buffer(0)]]) {
    const int NT = 18, NS = 30;
    int strip = int(vid) / (NS * 6), c = (int(vid) / 6) % NS, k = int(vid) % 6;
    float s = float(c + ((k == 2 || k == 4 || k == 5) ? 1 : 0)) / NS, side = (k == 1 || k == 2 || k == 4) ? 1 : -1;
    float scale, ph, beat; float3 ctr = jCenter(int(iid), u.t.x, scale, ph, beat);
    bool arm = strip < 5;
    float an = arm ? strip * 1.2566 + ph : float(strip) * 2 * M_PI_F / float(NT - 5) + ph;
    float sq = 0.5 + 0.5 * sin(beat - s * 2.6);
    float R0 = arm ? 0.16 : mix(0.98, 0.80, 0.5 + 0.5 * sin(beat));
    float len = arm ? 1.7 + 0.4 * h11(strip + iid * 3.0) : 2.1 + 1.5 * h11(strip * 1.7 + iid * 9.0);
    float R = R0 * mix(1.0, arm ? 1.6 : 0.50, s) * mix(1.06, 0.86, sq);
    float wav = s * (arm ? 0.20 : 0.34);
    float3 p = float3(cos(an) * R + sin(s * 7.0 - beat * 0.85 + an * 2) * wav, (arm ? 0.25 : -0.15) - s * len, sin(an) * R + cos(s * 6.2 - beat * 0.8 + an * 3) * wav);
    float3x3 M = jTilt(ph, u.t.x - s * 1.6);
    float3 w = ctr + M * (p * scale), V = normalize(u.eye.xyz - w), T = M * float3(0, -1, 0);
    float wd = (arm ? 0.115 * (1 - s * 0.75) * (1 + 0.45 * sin(s * 34 + beat)) : 0.020 * (1 - s * 0.8)) * scale;
    w += normalize(cross(T, V)) * side * wd;
    JV o; o.w = w; o.n = V; o.uv = float2(s, side); o.d = float4(h11(float(iid) + 0.7), arm ? 1 : 0, scale, beat);
    o.pos = u.vp * float4(w, 1);
    return o;
}
fragment float4 tent_f(JV in [[stage_in]], constant U& u [[buffer(0)]]) {
    float prof = 1 - in.uv.y * in.uv.y;
    float3 hue = jHue(in.d.x + 0.12, u);
    float run = pow(0.5 + 0.5 * sin(in.uv.x * 9.0 - in.d.w * 1.2), 6.0);
    float fade = pow(1 - in.uv.x, 0.8);
    float vis = exp(-max(length(in.w - u.eye.xyz) - 3.0, 0.0) * 0.135);
    float3 col = mix(hue, float3(1), 0.25 * run) * prof * fade * ((in.d.y > 0.5 ? 0.26 : 0.46) + run * 0.5 * (1 + u.t.y)) * vis;
    return float4(col * 0.75, 0);
}
vertex PV plankton_v(uint id [[vertex_id]], constant U& u [[buffer(0)]]) {
    float3 r = h13(float(id) * 1.13 + 5.0), q = h13(float(id) * 2.71 + 60.0);
    float3 box = float3(16, 10, 13);
    float3 p = fract(r + float3(sin(u.t.x * 0.02 + q.x * 6) * 0.03, u.t.x * (0.0016 + q.y * 0.0030), u.t.x * 0.0015)) * box - float3(8, 5, 9);
    p.x += sin(u.t.x * 0.3 * (0.5 + q.z) + q.x * 30) * 0.14;
    float d = distance(p, u.eye.xyz), px = u.res.y / (2 * u.eye.w);
    float coc = abs(1 / d - 1 / 5.2) * 0.17;                  // out-of-focus motes become soft discs
    float sz = (0.012 + 0.016 * q.x + coc) * px / max(d, 0.8) * 1.6;
    float area = pow(0.028 / (0.028 + coc * 1.5), 1.5);
    float mn = 1.6 * max(u.res.z, 0.6), e = min(1.0, sz / mn);
    PV o; o.pos = u.vp * float4(p, 1); o.size = clamp(sz, mn, 64.0 * u.res.z);
    float glow = pow(0.5 + 0.5 * sin(u.t.x * (0.4 + q.y) + q.z * 60), 3.0);
    float3 col = mix(float3(0.45, 0.80, 0.85), jHue(q.z, u), 0.55);
    o.col = float4(col * e * area * (0.16 + 0.95 * glow * step(0.72, q.x)) * exp(-d * 0.10) * 1.9 * (1 + u.t.y), 1);
    return o;
}
fragment float4 plankton_f(PV in [[stage_in]], float2 pc [[point_coord]]) {
    float2 q = (pc - 0.5) * 2;
    return float4(in.col.rgb * smoothstep(1.0, 0.15, dot(q, q)), 0);
}

// MARK: - 6. Neon City

struct CV { float4 pos [[position]]; float3 w; float3 n; float2 uv; float4 d [[flat]]; float mir [[flat]]; };
constant float kBlock = 1.0;
static float3 citySky(float3 d, constant U& u) {
    float y = max(d.y, 0.0);
    float3 col = mix(u.c.rgb * 0.155, u.b.rgb * 0.040, smoothstep(0.0, 0.22, y));
    col = mix(col, float3(0.004, 0.004, 0.014), smoothstep(0.08, 0.62, y));
    col += u.a.rgb * 0.10 * exp(-y * 15.0);
    return col;
}
fragment float4 city_bg(FS in [[stage_in]], constant U& u [[buffer(0)]], texture3d<float> nz [[texture(0)]]) {
    float3 d = ray(u, in.uv);
    float3 col = citySky(d, u);
    float cl2 = fbm(nz, float3(d.xz / (d.y + 0.35) * 0.045 + u.t.x * 0.0004, 0.4), 4);
    col += mix(u.c.rgb, u.a.rgb, 0.3) * 0.055 * smoothstep(0.45, 0.75, cl2) * smoothstep(0.0, 0.25, d.y);
    col += stars(d, 0.14, u.t.x) * 0.30 * smoothstep(0.2, 0.6, d.y) * smoothstep(0.62, 0.4, cl2);
    float3 md = normalize(float3(-0.36, 0.25, 1.0)); float m = dot(d, md);
    float disc = smoothstep(0.99755, 0.99785, m);
    float sh = fbm(nz, d * 1.6, 3);
    col += float3(1.0, 0.86, 0.78) * disc * (0.55 + 0.5 * sh) * 0.9 + mix(u.c.rgb, float3(1, 0.8, 0.7), 0.5) * pow(saturate(m), 220.0) * 0.16;
    return float4(col, 1);
}
/// Buildings stand on a world-space grid, so the city goes on for ever as the camera flies.
static float4 cityBlock(int iid, float camZ, thread float2& ctr) {
    const int NX = 30; int ix = iid % NX, iz = iid / NX;
    float z0 = floor(camZ / kBlock);
    float2 cell = float2(ix - NX / 2, z0 + iz);
    float3 r = h13(cell.x * 37.7 + fmod(cell.y, 997.0) * 91.3 + 11.0);
    float ax = cell.x + 0.5;
    ctr = float2(ax * kBlock + sign(ax) * 0.95, cell.y * kBlock);
    float district = 0.5 + 0.5 * sin(cell.x * 0.45 + 1.3) * sin(cell.y * 0.16);
    float near = smoothstep(0.4, 4.5, abs(ax));
    float h = 0.45 + pow(r.x, 1.8) * (1.1 + 2.2 * near) * (0.55 + district) + (r.y > 0.91 ? (1.4 + 2.6 * near) * (0.4 + r.z) : 0);
    if (fmod(cell.y + 997.0 * 8, 7.0) < 0.5) h = 0.0;                         // cross streets
    float w = mix(0.30, 0.44, r.z);
    return float4(w, h, mix(0.30, 0.44, fract(r.x * 7.7)), h21(cell + 0.3));
}
vertex CV city_v(uint vid [[vertex_id]], uint iid [[instance_id]], constant U& u [[buffer(0)]], constant int& mir [[buffer(1)]]) {
    float2 ctr; float4 b = cityBlock(int(iid), u.eye.z - 1.5, ctr);
    int seg = int(vid) / 30; // 0 main tower, 1 set-back upper tier
    int v = int(vid) % 30, face = v / 6, k = v % 6;
    float2 q = float2((k == 1 || k == 2 || k == 4) ? 1 : 0, (k == 2 || k == 4 || k == 5) ? 1 : 0);
    float hw = b.x, hd = b.z, y0 = 0, y1 = b.y;
    if (seg == 1) { bool tier = b.w > 0.45; hw *= 0.66; hd *= 0.66; y0 = b.y; y1 = tier ? b.y * 1.28 : b.y + 0.06; }
    float2 e = q * 2 - 1; float3 p, n; float wu;
    if (face == 0) { p = float3(e.x * hw, y1, e.y * hd); n = float3(0, 1, 0); wu = e.x; }
    else {
        float y = mix(y0, y1, q.y);
        if (face == 1) { p = float3(e.x * hw, y, hd); n = float3(0, 0, 1); wu = e.x * hw; }
        else if (face == 2) { p = float3(e.x * hw, y, -hd); n = float3(0, 0, -1); wu = e.x * hw; }
        else if (face == 3) { p = float3(hw, y, e.x * hd); n = float3(1, 0, 0); wu = e.x * hd; }
        else { p = float3(-hw, y, e.x * hd); n = float3(-1, 0, 0); wu = e.x * hd; }
    }
    CV o; o.w = p + float3(ctr.x, 0, ctr.y); o.n = n; o.uv = float2(wu, p.y); o.mir = mir;
    o.d = float4(b.w, b.y, hw, hd);
    float3 wp = o.w; if (mir) wp.y = -wp.y;
    o.pos = u.vp * float4(wp, 1);
    if (b.y < 0.01) o.pos = float4(0, 0, -5, 1);
    return o;
}
fragment float4 city_f(CV in [[stage_in]], constant U& u [[buffer(0)]]) {
    float3 V = normalize(u.eye.xyz - in.w);
    float id = in.d.x;
    float3 accent = pal(u, fract(id * 5.3));
    float3 col = float3(0.007, 0.008, 0.016);
    if (in.n.y > 0.5) {
        col = float3(0.008, 0.009, 0.016) + citySky(float3(0, 0.3, 1), u) * 0.22;
        float2 e = abs(in.w.xz - floor(in.w.xz) - 0.5);
        col += accent * 0.0 * e.x;
    } else {
        float2 cs = float2(0.030 + 0.016 * fract(id * 3.1), 0.044 + 0.014 * fract(id * 5.7));
        float2 g = in.uv / cs, c = floor(g), f = fract(g);
        float2 fw = fwidth(g); float blur = saturate(max(fw.x, fw.y) * 1.1 - 0.25);
        float2 edge = smoothstep(0.14 - fw, 0.14 + fw, f) * smoothstep(0.14 - fw, 0.14 + fw, 1 - f);
        float h = h21(c + floor(id * 999.0) + float2(in.n.x * 7, in.n.z * 13));
        float occ = mix(0.16, 0.52, fract(id * 11.7));
        float flick = h21(c + 91.0 + floor(id * 99)) > 0.985 ? step(0.0, sin(u.t.x * 0.7 + h * 60)) : 1.0;
        float lit = smoothstep(1 - occ - 0.02, 1 - occ + 0.02, h) * (0.35 + 0.65 * fract(h * 37.0)) * flick;
        float3 warm = float3(1.0, 0.70, 0.38), cool = float3(0.62, 0.82, 1.0);
        float3 wc = mix(mix(warm, cool, step(0.62, fract(id * 17.3))), accent, 0.22 + 0.5 * step(0.86, fract(h * 13.0)));
        float win = mix(edge.x * edge.y * lit, occ * 0.36, blur);
        float3 glass = citySky(reflect(-V, in.n), u) * (0.25 + 0.75 * pow(1 - saturate(dot(in.n, V)), 4.0)) * 0.7;
        col += glass + wc * win * (1.15 + 0.5 * u.t.y);
        // neon: vertical corner tubes and rooftop bands on some towers
        float corner = min(abs(abs(in.uv.x) - (abs(in.n.x) > 0.5 ? in.d.w : in.d.z) + 0.012), 1.0);
        float nfw = fwidth(in.uv.x) * 1.2;
        float tube = smoothstep(0.012 + nfw, 0.004, corner) * step(0.70, fract(id * 23.0));
        float band = smoothstep(0.016 + fwidth(in.uv.y), 0.004, abs(in.d.y - in.uv.y - 0.06)) * step(0.55, fract(id * 31.0));
        float sweep = 0.65 + 0.35 * sin(in.uv.y * 3.0 - u.t.x * 1.1 + id * 40) + u.t.z * 1.5;
        col += accent * (tube * sweep + band) * (1.9 + 1.3 * u.t.y);
        // glowing sign panels
        float2 sp = float2(in.uv.x, in.uv.y - in.d.y * 0.52);
        float sign = step(abs(sp.x), 0.11) * step(abs(sp.y), 0.36) * step(0.80, fract(id * 41.0)) * step(1.6, in.d.y);
        if (sign > 0 && fwidth(in.uv.y) < 0.2) {
            float row = floor((sp.y + 0.36) * 15.0);
            float bar = step(0.28, fract((sp.y + 0.36) * 15.0)) * step(abs(sp.x), 0.03 + 0.07 * h11(row + floor(id * 77)));
            col = mix(col, accent * 0.10 + pal(u, fract(id * 9.1) ) * bar * (1.9 + u.t.y), 0.94);
        }
        col += accent * 0.04 * exp(-in.uv.y * 5.0) + mix(u.c.rgb, u.a.rgb, 0.4) * 0.050 * exp(-in.uv.y * 2.6); // street light spill
    }
    float dist = length(in.w - u.eye.xyz);
    float fog = 1 - exp(-pow(dist * 0.036, 1.9) * (0.60 + 0.70 * exp(-in.w.y * 0.5)));
    fog = max(fog, smoothstep(33.0, 41.0, in.w.z - u.eye.z));   // new rows arrive fully fogged, so they never pop
    float3 fc = citySky(-V, u);                                  // the sky right behind this pixel
    col = mix(col, fc, saturate(fog));
    return float4(col, 1);
}
struct GV { float4 pos [[position]]; float3 w; };
vertex GV ground_v(uint i [[vertex_id]], constant U& u [[buffer(0)]]) {
    float2 q = float2((i == 1 || i == 2 || i == 4) ? 1 : -1, (i == 2 || i == 4 || i == 5) ? 1 : -1);
    GV o; o.w = float3(q.x * 40, 0, u.eye.z + 24 + q.y * 30); o.pos = u.vp * float4(o.w, 1); return o;
}
fragment float4 ground_f(GV in [[stage_in]], constant U& u [[buffer(0)]], texture3d<float> nz [[texture(0)]]) {
    float3 V = normalize(u.eye.xyz - in.w);
    float wet = smoothstep(0.36, 0.60, fbm(nz, float3(in.w.xz * float2(0.10, 0.05), 0.2), 3));
    float fr = pow(1 - saturate(V.y), 3.0);
    float3 col = float3(0.006, 0.006, 0.011) + mix(u.c.rgb, u.a.rgb, 0.5) * 0.016;
    float fx = fwidth(in.w.x);
    float lane = smoothstep(0.012 + fx, 0.004, abs(abs(in.w.x) - 0.60)) * 0.25 + smoothstep(0.010 + fx, 0.003, abs(in.w.x)) * step(0.5, fract(in.w.z * 1.6)) * 0.5;
    col += float3(0.8, 0.75, 0.6) * lane * 0.07 * exp(-fx * 60);
    float dist = length(in.w - u.eye.xyz), fog = max(saturate(1 - exp(-pow(dist * 0.050, 1.7))), smoothstep(36.0, 50.0, in.w.z - u.eye.z));
    col = mix(col, citySky(-V, u), fog);
    float a = mix(0.86, 0.30, wet * saturate(0.45 + fr));
    return float4(col * max(a, fog), max(a, fog));
}
vertex PV traffic_v(uint id [[vertex_id]], constant U& u [[buffer(0)]], constant int& mir [[buffer(1)]]) {
    float3 r = h13(float(id) * 1.9 + 3.0); bool away = (id & 1u) == 0;
    float span = 34, v = mix(1.1, 2.3, r.x), lane = (r.y > 0.5 ? 0.30 : 0.72);
    float z = fract(r.z + (away ? 1 : -1) * u.t.x * v / span - (u.eye.z / span)) * span;
    float x = (away ? 1 : -1) * lane;
    float3 p = float3(x + (fract(float(id) * 0.5 + 0.25) > 0.5 ? 0.0 : 0.0), 0.045, u.eye.z - 0.5 + z);
    if (mir) p.y = -0.10;
    PV o; o.pos = u.vp * float4(p, 1);
    float d = distance(p, u.eye.xyz), px = u.res.y / (2 * u.eye.w);
    o.size = clamp((mir ? 0.22 : 0.15) * px / d, 2.0, 60.0);
    float3 c = away ? float3(1.0, 0.07, 0.05) : float3(1.0, 0.88, 0.66);
    o.col = float4(c * (mir ? 0.30 : 1.7) * exp(-d * 0.055) * smoothstep(0.0, 2.0, z) * smoothstep(span, span - 8, z), mir);
    return o;
}
fragment float4 traffic_f(PV in [[stage_in]], float2 pc [[point_coord]]) {
    float2 q = (pc - 0.5) * 2; float d2;
    if (in.col.a > 0.5) { float2 l = q * float2(1.8, 0.8); d2 = dot(l, l); } else { float2 l = float2(abs(q.x) - 0.36, q.y) * 2.0; d2 = dot(l, l); }
    return float4(in.col.rgb * exp(-d2 * 4.5) * step(d2, 1.2), 0);
}

// MARK: - 7. Liquid Glass — iridescent drops in a studio

static float3 studio(float3 d, constant U& u) {
    float light = u.m.z; float y = d.y * 0.5 + 0.5;
    float3 dk = mix(u.c.rgb * 0.010, u.b.rgb * 0.026, smoothstep(0.1, 0.9, y)) + u.a.rgb * 0.16 * exp(-pow(distance(d, normalize(float3(-0.7, 0.35, -0.6))), 2.0) * 1.6) + u.c.rgb * 0.12 * exp(-pow(distance(d, normalize(float3(0.8, -0.35, -0.5))), 2.0) * 1.9);
    float3 lt = mix(float3(0.58, 0.64, 0.80), float3(0.78, 0.82, 0.92), smoothstep(0.0, 0.8, y)) + u.a.rgb * 0.10 * exp(-pow(distance(d, normalize(float3(-0.7, 0.35, -0.6))), 2.0) * 1.6) - (1 - u.c.rgb) * 0.14 * exp(-pow(distance(d, normalize(float3(0.8, -0.35, -0.5))), 2.0) * 1.6);
    return mix(dk, lt, light);
}
static float3 softboxes(float3 d) {
    float3 c = 0;
    float2 q = d.xy / max(abs(d.z), 0.2);
    c += float3(1.0, 0.98, 0.95) * smoothstep(0.50, 0.40, abs(q.x + 0.9)) * smoothstep(0.95, 0.75, abs(q.y - 0.5)) * 2.4;
    c += float3(0.82, 0.90, 1.0) * smoothstep(0.16, 0.10, abs(q.x - 1.15)) * smoothstep(1.2, 0.9, abs(q.y)) * 1.8;
    c += float3(1.0) * smoothstep(0.82, 0.96, d.y) * 1.4;
    return c;
}
fragment float4 glass_bg(FS in [[stage_in]], constant U& u [[buffer(0)]], texture3d<float> nz [[texture(0)]]) {
    float3 d = ray(u, in.uv);
    float3 col = studio(d, u);
    float n = fbm(nz, float3(d.xy * 0.10 + u.t.x * 0.0008, u.t.x * 0.0014), 4);
    col += (pal(u, n * 1.4 - 0.2) - u.m.z * 0.55) * (u.m.z > 0.5 ? 0.10 : 0.035) * smoothstep(0.4, 0.8, n);
    return float4(col, 1);
}
struct LV { float4 pos [[position]]; float3 w; float3 n; float4 d [[flat]]; };
static float lump(float3 n, float t, float s) {
    return 0.16 * sin(n.x * 2.1 + t * 0.42 + s) * cos(n.y * 1.8 - t * 0.35 + s * 2) + 0.11 * sin(n.z * 2.7 - t * 0.31 + n.x * 1.6 + s) + 0.07 * sin(n.y * 3.9 + t * 0.5 + n.z * 2.2);
}
vertex LV glass_v(uint vid [[vertex_id]], uint iid [[instance_id]], constant U& u [[buffer(0)]]) {
    const int NU = 64, NV = 112;
    int c = int(vid) / 6, k = int(vid) % 6, a = c / NV, b = c % NV;
    a += (k == 1 || k == 2 || k == 4); b += (k == 2 || k == 4 || k == 5);
    float th = float(a) / NU * M_PI_F, ph = float(b) / NV * 2 * M_PI_F;
    float3 n = float3(sin(th) * cos(ph), cos(th), sin(th) * sin(ph));
    float t = u.t.x, s = float(iid) * 2.4;
    float3 r = h13(float(iid) + 4.2);
    // one hero drop, satellites orbiting it
    float R = iid == 0 ? 1.28 : mix(0.16, 0.56, r.x * r.x);
    float oa = float(iid) * 2.399 + t * (0.045 + 0.03 * r.y), od = iid == 0 ? 0 : 1.95 + r.z * 1.5;
    float3 ctr = iid == 0 ? float3(0.95, 0.02, 0) : float3(0.95 + cos(oa) * od * 1.25, (r.y - 0.5) * 2.7 + 0.16 * sin(t * 0.3 + s), sin(oa) * od * 0.75 - 0.2);
    float amp = (iid == 0 ? 1.0 : 0.6) * (1 + 0.5 * u.t.y) + u.t.z * 0.8 * sin(u.t.w * 7.0) * 0.5;
    float T = t + s * 3;
    float3 tg = normalize(abs(n.y) < 0.95 ? cross(n, float3(0, 1, 0)) : cross(n, float3(1, 0, 0))), bt = cross(n, tg);
    float e = 0.03;
    float3 p0 = n * (1 + amp * lump(n, T, s)), n1 = normalize(n + tg * e), n2 = normalize(n + bt * e);
    float3 p1 = n1 * (1 + amp * lump(n1, T, s)), p2 = n2 * (1 + amp * lump(n2, T, s));
    float3 N = normalize(cross(p1 - p0, p2 - p0)); if (dot(N, n) < 0) N = -N;
    LV o; o.w = ctr + p0 * R; o.n = N; o.d = float4(r.y, R, float(iid), 0);
    o.pos = u.vp * float4(o.w, 1);
    return o;
}
fragment float4 glass_f(LV in [[stage_in]], constant U& u [[buffer(0)]]) {
    float3 N = normalize(in.n), V = normalize(u.eye.xyz - in.w);
    float nv = saturate(dot(N, V)), fr = 0.04 + 0.96 * pow(1 - nv, 4.2);
    float3 R = reflect(-V, N);
    // thin film: interference varies with angle and with a slow flow over the surface
    float film = nv * 2.1 + 0.55 * in.w.y + 0.35 * sin(in.w.x * 1.7 + u.t.x * 0.14) + in.d.x * 1.5;
    float3 iri = 0.5 + 0.5 * cos(6.2832 * (film * float3(0.95, 1.08, 1.22) * 0.55 + float3(0.0, 0.33, 0.67)));
    float3 tint = pal(u, 0.5 + 0.5 * sin(film * 2.0 + 0.6));
    iri = mix(iri, tint * 1.25, 0.62);
    // transmission with a little dispersion
    float3 tr;
    tr.r = studio(refract(-V, N, 1 / 1.24), u).r; tr.g = studio(refract(-V, N, 1 / 1.28), u).g; tr.b = studio(refract(-V, N, 1 / 1.32), u).b;
    float light = u.m.z;
    float edge = pow(1 - nv, 2.0);
    float3 col = tr * mix(float3(1), tint * 1.5, light > 0.5 ? 0.28 : 0.62) * (light > 0.5 ? 0.96 : 1.5);
    col += iri * (light > 0.5 ? 0.16 : 0.13) * (0.22 + edge * 2.2);
    col -= light * (1 - tint) * edge * 0.40;                             // coloured rim in light mode, where adding light would vanish
    col += softboxes(R) * (fr * 1.0 + 0.10) * (light > 0.5 ? 0.75 : 0.85) + studio(R, u) * fr * 1.3;
    float3 inner = softboxes(normalize(reflect(normalize(refract(-V, N, 1 / 1.3)), -N)));   // second bounce off the back wall
    col += inner * tint * (light > 0.5 ? 0.10 : 0.20) * (1 - fr);
    col += tint * (u.t.y * 0.25 + u.t.z * 0.7) * edge;
    return float4(max(col, 0.0), 1);
}

// MARK: - 8. Cloud Sea — volumetric clouds at golden hour (moonlit in dark mode)

/// Cloud density. `ds` is the spacing between samples: detail finer than that fades to its average, since it could only alias.
static float cloud(float3 p, texture3d<float> nz, float t, int o, float ds) {
    float hg = saturate((p.y + 1.6) / 2.6);
    float3 w = float3(p.x, p.y, p.z + t * 0.16);
    float cover = ns(nz, float3(w.xz * 0.0115, 0.6));                                    // where towers rise
    float tall = smoothstep(0.35, 0.72, cover);
    float base = ns(nz, w * float3(0.040, 0.050, 0.040)) * 0.62 + ns(nz, w * 0.092 + 0.37) * 0.38;
    float d = (base - 0.5) * 2.1 + 0.80 - hg * mix(2.9, 1.25, tall) + 0.12 * tall;
    d *= smoothstep(0.0, 0.10, hg);
    if (d < 0.0) return 0;
    float er = 0, a = 0.50, fq = 0.24; float3 q = w * 0.24 + float3(0.1, -t * 0.0015, 0.2);
    for (int i = 0; i < 5; i++) {
        float keep = i < o ? 1 - smoothstep(0.05, 0.22, ds * fq) : 0;
        float n = i < o ? 0.75 : 0.30; if (keep > 0) n = mix(0.75, 1 - abs(ns(nz, q) * 2 - 1), keep);
        er += a * n; q = q * 2.17 + 0.43; fq *= 2.17; a *= 0.58;
    }
    return saturate((d - er * 0.64 * (1 - 0.50 * saturate(d))) * 3.4 + 0.12 * smoothstep(0.35, 0.65, d));
}
/// Below the horizon (the haze seen through the clouds) it is the horizon's colour, and the sun's glow carries on round.
static float3 cloudSky(float3 dir, float3 sun, constant U& u, texture3d<float> nz) {
    float3 d = normalize(float3(dir.x, max(dir.y, 0.0), dir.z));
    float light = u.m.z, y = d.y, s = saturate(dot(dir, sun));
    float3 day = mix(float3(0.98, 0.80, 0.64), float3(0.30, 0.52, 0.86), smoothstep(-0.06, 0.46, y));
    day += float3(1.0, 0.62, 0.30) * pow(s, 7.0) * 0.36 + float3(1.0, 0.88, 0.70) * (pow(s, 260.0) * 1.4 + smoothstep(0.99965, 0.9998, s) * 6);
    float3 dusk = mix(float3(0.26, 0.085, 0.085), float3(0.006, 0.014, 0.050), smoothstep(-0.08, 0.30, y));
    dusk = mix(dusk, mix(u.c.rgb * 0.20, u.b.rgb * 0.020, smoothstep(-0.05, 0.30, y)), 0.25 + 0.55 * u.m.w);
    dusk += float3(1.0, 0.42, 0.16) * pow(s, 14.0) * 0.34 + float3(1.0, 0.72, 0.45) * (pow(s, 300.0) * 0.7 + smoothstep(0.99965, 0.9998, s) * 4);
    float ci = fbm(nz, float3(d.xz / (max(y, 0.0) + 0.22) * float2(0.022, 0.075), 0.3), 4);
    float3 col = mix(dusk, day, light);
    col += mix(float3(0.55, 0.22, 0.18), float3(0.9, 0.85, 0.8), light) * smoothstep(0.48, 0.82, ci) * smoothstep(0.02, 0.2, y) * (light > 0.5 ? 0.22 : 0.10) * (0.5 + s);
    if (light < 0.5) col += stars(d, 0.18, u.t.x) * 0.5 * smoothstep(0.18, 0.55, y);
    return col;
}
fragment float4 clouds_f(FS in [[stage_in]], constant U& u [[buffer(0)]], texture3d<float> nz [[texture(0)]]) {
    float3 d = ray(u, in.uv + u.j.xy), o = u.eye.xyz, sun = normalize(float3(0.34, 0.105, 1.0));
    float3 hz = cloudSky(d, sun, u, nz);
    float light = u.m.z, t = u.t.x;
    const float top = 1.0, bot = -1.6, far = 64.0;
    if (d.y >= -0.002) return float4(hz, 1000);
    float t0 = (top - o.y) / d.y, t1 = (bot - o.y) / d.y;
    float ta = max(min(t0, t1), 0.0), tb = min(max(t0, t1), far);
    if (ta > far) return float4(hz, 1000);
    // The step grows with distance, like a pixel's footprint does, so near and far clouds are sampled equally well.
    // A new offset every frame plus temporal accumulation turns what is left between samples into a smooth average.
    float grow = mix(0.055, 0.030, u.res.w), jit = tign(in.pos.xy, u);
    float ph = pow(saturate(dot(d, sun)), 6.0);
    float3 sunC = mix(float3(1.00, 0.36, 0.15), float3(1.20, 0.92, 0.68), light) * (1 + 0.3 * u.t.y + 0.8 * u.t.z);
    sunC = mix(sunC, (u.c.rgb * 1.3 + 0.35), u.m.w * 0.5 * (1 - light));
    float3 ambT = mix(float3(0.060, 0.056, 0.135), float3(0.52, 0.60, 0.78), light), ambB = mix(float3(0.014, 0.012, 0.040), float3(0.26, 0.32, 0.48), light);
    float T = 1, depthSum = 0, wsum = 0; float3 acc = 0;
    float s0 = ta;
    for (int i = 0; i < 128 && s0 < tb; i++) {
        float ds = min(max(0.07, s0 * grow), tb - s0 + 1e-4), s = s0 + ds * jit;
        float3 p = o + d * s;
        s0 += ds;
        float den = cloud(p, nz, t, 5, ds);
        if (den < 0.01) continue;
        float sh = 0; for (int k = 1; k <= 3; k++) sh += cloud(p + sun * (0.20 * k * k) + float3(0, 0.11 * k, 0), nz, t, 1, ds);
        float lit = exp(-sh * 1.25) * (0.30 + 0.70 * (1 - exp(-den * 2.2))) + 0.16 * exp(-sh * 0.4);
        float hg = saturate((p.y - bot) / (top - bot));
        float3 c = sunC * lit * (0.75 + 1.5 * ph) + mix(ambB, ambT, hg * hg);
        float al = 1 - exp(-den * ds * 2.4);
        acc += T * al * c; depthSum += T * al * s; wsum += T * al;
        T *= 1 - al; if (T < 0.015) break;
    }
    float md = wsum > 0.001 ? depthSum / wsum : tb;
    float fog = 1 - exp(-pow(md * 0.036, 1.9));
    float3 col = mix(acc, hz * (1 - T), saturate(fog)) + T * hz;
    return float4(col, md);
}

// MARK: - Post

struct P { float4 a; float4 b; float4 c; }; // a: texel xy, bloom strength, light-invert; b: dim, blur, saturation, vignette; c: light mode, exposure, frame, 0

/// Catmull-Rom filtering in nine bilinear taps: sharp resampling without blocky edges.
static float4 cubic(texture2d<float> tx, float2 uv) {
    float2 sz = float2(tx.get_width(), tx.get_height()), p = uv * sz, c = floor(p - 0.5) + 0.5, f = p - c;
    float2 w0 = f * (-0.5 + f * (1.0 - 0.5 * f)), w1 = 1.0 + f * f * (-2.5 + 1.5 * f), w2 = f * (0.5 + f * (2.0 - 1.5 * f)), w3 = f * f * (-0.5 + 0.5 * f);
    float2 w12 = w1 + w2, a = (c - 1) / sz, b = (c + w2 / w12) / sz, d = (c + 2) / sz;
    float4 r = tx.sample(cl, float2(a.x, a.y)) * w0.x * w0.y + tx.sample(cl, float2(b.x, a.y)) * w12.x * w0.y + tx.sample(cl, float2(d.x, a.y)) * w3.x * w0.y;
    r += tx.sample(cl, float2(a.x, b.y)) * w0.x * w12.y + tx.sample(cl, b) * w12.x * w12.y + tx.sample(cl, float2(d.x, b.y)) * w3.x * w12.y;
    r += tx.sample(cl, float2(a.x, d.y)) * w0.x * w3.y + tx.sample(cl, float2(b.x, d.y)) * w12.x * w3.y + tx.sample(cl, d) * w3.x * w3.y;
    float4 soft = tx.sample(cl, uv);
    return clamp(r, soft * 0.6, soft * 1.5 + 0.02);        // no dark rings around stars and the sun
}
static float lum(float3 c) { return dot(c, float3(0.2126, 0.7152, 0.0722)); }

/// Blends this frame into the running average, following the camera and the clouds' drift. History that no longer looks like
/// anything around this pixel is pulled back to what is there now, so nothing smears.
fragment float4 temporal_f(FS in [[stage_in]], constant U& u [[buffer(0)]], texture2d<float> cur [[texture(0)]], texture2d<float> hist [[texture(1)]]) {
    int2 ip = int2(in.pos.xy), hi = int2(cur.get_width(), cur.get_height()) - 1;
    float4 c = cur.read(uint2(ip));
    if (any((as_type<uint3>(c.rgb) & 0x7F800000u) == 0x7F800000u)) c.rgb = 0;   // NaN or infinity; fast math may drop isnan()
    if (u.j.w <= 0) return c;
    float3 m1 = 0, m2 = 0;
    for (int y = -1; y <= 1; y++) for (int x = -1; x <= 1; x++) {
        float3 k = cur.read(uint2(clamp(ip + int2(x, y), int2(0), hi))).rgb; k /= 1 + lum(k);
        m1 += k; m2 += k * k;
    }
    m1 /= 9; float3 sd = sqrt(max(m2 / 9 - m1 * m1, 0.0)) * 2.0 + 0.004;
    float3 p = u.eye.xyz + ray(u, in.uv) * (u.k.x > 0 ? u.k.x : c.a) + float3(0, 0, u.k.y);
    float4 q = u.pvp * float4(p, 1);
    float2 uv = float2(q.x, -q.y) / q.w * 0.5 + 0.5;
    if (any(uv < 0) || any(uv > 1)) return c;
    float3 h = max(cubic(hist, uv).rgb, 0.0); h /= 1 + lum(h);
    h = clamp(h, m1 - sd, m1 + sd);
    float3 n = c.rgb / (1 + lum(c.rgb));
    if (u.k.x == 0 && c.a < 900) n = m1;                  // clouds: the sampling noise is even over any 3x3 pixels, so their mean has none
    float3 o = mix(n, h, u.j.w);
    return float4(o / max(1 - lum(o), 0.02), c.a);
}

fragment float4 down_f(FS in [[stage_in]], texture2d<float> s [[texture(0)]], constant P& p [[buffer(0)]]) {
    float2 uv = float2(in.uv.x, -in.uv.y) * 0.5 + 0.5, h = p.a.xy;
    float3 c = s.sample(cl, uv).rgb * 4;
    c += s.sample(cl, uv + h).rgb + s.sample(cl, uv - h).rgb + s.sample(cl, uv + float2(h.x, -h.y)).rgb + s.sample(cl, uv - float2(h.x, -h.y)).rgb;
    return float4(clamp(c / 8, 0.0, 12.0), 1);
}
fragment float4 up_f(FS in [[stage_in]], texture2d<float> s [[texture(0)]], constant P& p [[buffer(0)]]) {
    float2 uv = float2(in.uv.x, -in.uv.y) * 0.5 + 0.5, h = p.a.xy;
    float3 c = s.sample(cl, uv + float2(-2 * h.x, 0)).rgb + s.sample(cl, uv + float2(2 * h.x, 0)).rgb + s.sample(cl, uv + float2(0, 2 * h.y)).rgb + s.sample(cl, uv - float2(0, 2 * h.y)).rgb;
    c += 2 * (s.sample(cl, uv + h).rgb + s.sample(cl, uv - h).rgb + s.sample(cl, uv + float2(h.x, -h.y)).rgb + s.sample(cl, uv - float2(h.x, -h.y)).rgb);
    return float4(c / 12, 1);
}
static float3 tone(float3 x) { // filmic curve with soft shoulder, no hue skew on bright saturated light
    float3 k = saturate((x * (2.51 * x + 0.03)) / (x * (2.43 * x + 0.59) + 0.14));
    return k;
}
fragment float4 composite_f(FS in [[stage_in]], texture2d<float> s [[texture(0)]], texture2d<float> bl [[texture(1)]], texture2d<float> wide [[texture(2)]], constant P& p [[buffer(0)]]) {
    float2 uv = float2(in.uv.x, -in.uv.y) * 0.5 + 0.5;
    float3 sc = max(cubic(s, uv).rgb, 0.0), b = bl.sample(cl, uv).rgb, w = wide.sample(cl, uv).rgb;
    sc = mix(sc, b, smoothstep(0.0, 0.5, p.b.y)); sc = mix(sc, w, smoothstep(0.5, 1.0, p.b.y));
    float3 c = mix(sc, (b + w) * 0.5, p.a.z) * p.c.y;
    bool light = p.c.x > 0.5;
    c = light && p.a.w < 0.5 ? saturate(c) : tone(c);
    float l = dot(c, float3(0.2126, 0.7152, 0.0722));
    c = max(mix(float3(l), c, p.b.z), 0.0);
    if (p.a.w > 0.5) {                       // dark-only scenes become ink on paper: flip brightness, keep hue
        float y = dot(c, float3(0.2126, 0.7152, 0.0722));
        float3 chroma = c - y;
        c = saturate(float3(0.94, 0.95, 0.975) * (1 - 0.86 * pow(y, 0.72)) + chroma * 0.85);
    }
    float v = dot(in.uv * float2(0.75, 0.8), in.uv * float2(0.75, 0.8));
    if (!light) c *= 1 - p.b.w * smoothstep(0.25, 1.35, v);
    float3 base = light ? float3(0.93, 0.935, 0.95) : float3(0.013, 0.014, 0.018);
    c = mix(c, base, p.b.x);
    // dither hides banding in the long dark gradients
    float n = ign(in.pos.xy + p.c.z * 5.588) + ign(in.pos.yx + 47.0 + p.c.z * 3.1) - 1.0;
    float3 enc = pow(max(c, 0.0), 1.0 / 2.2) + n / 255.0;
    return float4(pow(max(enc, 0.0), 2.2), 1);
}
