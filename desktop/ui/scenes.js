// WebGL2 port of Sources/QuantizeCore/Scenes.swift (renderer) and SceneView.swift (how the app drives it).
import { COMMON, ENTRY } from './scenes-shaders.js';

export const SCENE_KINDS = [
  ['none', 'None'], ['quantum', 'Quantum Field'], ['galaxy', 'Spiral Galaxy'], ['horizon', 'Event Horizon'], ['fjord', 'Aurora Fjord'],
  ['abyss', 'Abyss'], ['city', 'Neon City'], ['glass', 'Liquid Glass'], ['clouds', 'Cloud Sea'],
].map(([id, title]) => ({ id, title }));

const DEFAULT_PALETTE = [[0.20, 0.52, 1.0], [0.34, 0.28, 0.98], [0.72, 0.22, 0.95]];
// res: render scale; temporal: history distance (0 = per-pixel); lightNative: has its own light-mode look.
const SCENES = {
  quantum: { samples: 4, bloom: 0.16, lightNative: true, palette: [[0.04, 0.50, 1.0], [0.34, 0.22, 1.0], [1.0, 0.24, 0.52]] },
  galaxy: { bloom: 0.26, exposure: 1.25, palette: [[0.22, 0.46, 1.0], [0.36, 0.30, 0.95], [1.0, 0.16, 0.40]] },
  horizon: { res: 0.72, temporal: 17, bloom: 0.26 },
  fjord: { res: 0.80, temporal: 1000, samples: 4, exposure: 1.35, palette: [[0.05, 1.0, 0.45], [0.06, 0.62, 0.85], [0.62, 0.16, 0.90]] },
  abyss: { res: 0.85, bloom: 0.24, exposure: 1.15, palette: [[0.08, 0.72, 1.0], [0.34, 0.30, 1.0], [1.0, 0.24, 0.62]] },
  city: { samples: 4, bloom: 0.30, exposure: 1.15, palette: [[0.05, 0.62, 1.0], [0.36, 0.16, 0.95], [1.0, 0.10, 0.48]] },
  glass: { samples: 4, bloom: 0.10, lightNative: true, palette: [[0.12, 0.60, 1.0], [0.52, 0.28, 1.0], [1.0, 0.34, 0.50]] },
  clouds: { res: 0.60, temporal: 0, bloom: 0.08, exposure: 0.95, lightNative: true },
};

const HEADER = `#version 300 es
precision highp float; precision highp int; precision highp sampler2D; precision highp sampler3D;
#define float2 vec2
#define float3 vec3
#define float4 vec4
#define float2x2 mat2
#define float3x3 mat3
#define float4x4 mat4
#define int2 ivec2
#define uint2 uvec2
#define saturate(x) clamp(x, 0.0, 1.0)
#define atan2 atan
#define fmod(x, y) ((x) - (y) * trunc((x) / (y)))
#define M_PI_F 3.14159265
struct U { float4x4 vp; float4 eye, right, up, fwd, a, b, c, t, m, res; float4x4 pvp; float4 j, k; };
struct P { float4 a, b, c; };
uniform U u; uniform P p; uniform int variant;
uniform sampler3D nz; uniform sampler2D tex0, tex1, tex2;
#define S(t, uv) textureLod(t, uv, 0.0)
float3 toSRGB(float3 c) { c = saturate(c); return mix(c * 12.92, 1.055 * pow(c, float3(1.0 / 2.4)) - 0.055, step(float3(0.0031308), c)); }
`;

// What travels from vertex to fragment shader, per struct. A leading ! means flat.
const VARYINGS = {
  FS: ['vec2 uv'],
  QV: ['vec3 w', 'vec3 n', 'vec2 uv', '!vec4 nb', '!vec4 d', '!float isTop'],
  PV: ['!vec4 col'],
  TV: ['vec3 w', 'vec3 n', '!float mir'],
  JV: ['vec3 w', 'vec3 n', 'vec2 uv', '!vec4 d'],
  CV: ['vec3 w', 'vec3 n', 'vec2 uv', '!vec4 d', '!float mir'],
  GV: ['vec3 w'],
  LV: ['vec3 w', 'vec3 n', '!vec4 d'],
};
// How each entry point is called: [struct, arguments].
const VERTEX = {
  full_v: ['FS', 'uint(gl_VertexID)'],
  quantum_v: ['QV', 'uint(gl_VertexID), uint(gl_InstanceID), u'],
  galaxy_v: ['PV', 'uint(gl_VertexID), u, variant, nz'],
  fjord_v: ['TV', 'uint(gl_VertexID), uint(gl_InstanceID), u, nz'],
  bell_v: ['JV', 'uint(gl_VertexID), uint(gl_InstanceID), u'],
  tent_v: ['JV', 'uint(gl_VertexID), uint(gl_InstanceID), u'],
  plankton_v: ['PV', 'uint(gl_VertexID), u'],
  city_v: ['CV', 'uint(gl_VertexID), uint(gl_InstanceID), u, variant'],
  ground_v: ['GV', 'uint(gl_VertexID), u'],
  traffic_v: ['PV', 'uint(gl_VertexID), u, variant'],
  glass_v: ['LV', 'uint(gl_VertexID), uint(gl_InstanceID), u'],
};
const FRAGMENT = {
  quantum_bg: ['FS', 'I, u'], quantum_f: ['QV', 'I, u'], galaxy_f: ['PV', 'I, gl_PointCoord'], galaxy_bg: ['FS', 'I, u, nz'],
  horizon_f: ['FS', 'I, u, nz'], fjord_bg: ['FS', 'I, u, nz'], fjord_f: ['TV', 'I, u, nz'], abyss_bg: ['FS', 'I, u, nz'],
  bell_f: ['JV', 'I, u'], tent_f: ['JV', 'I, u'], plankton_f: ['PV', 'I, gl_PointCoord'], city_bg: ['FS', 'I, u, nz'], city_f: ['CV', 'I, u'],
  ground_f: ['GV', 'I, u, nz'], traffic_f: ['PV', 'I, gl_PointCoord'], glass_bg: ['FS', 'I, u, nz'], glass_f: ['LV', 'I, u'],
  clouds_f: ['FS', 'I, u, nz'], temporal_f: ['FS', 'I, u, tex0, tex1'], down_f: ['FS', 'I, tex0, p'], up_f: ['FS', 'I, tex0, p'],
  composite_f: ['FS', 'I, tex0, tex1, tex2, p'],
};

const decls = (s, io) => VARYINGS[s].map(v => {
  const flat = v[0] === '!', [type, name] = v.slice(flat ? 1 : 0).split(' ');
  return `${flat ? 'flat ' : ''}${io} ${type} v_${name};`;
}).join('\n');
const names = s => VARYINGS[s].map(v => v.split(' ')[1]);

function vertexSource(v) {
  const [s, args] = VERTEX[v];
  return `${HEADER}${COMMON}\n${ENTRY[v]}\n${decls(s, 'out')}
void main() {
  ${s} o = ${v}(${args});
  ${names(s).map(n => `v_${n} = o.${n};`).join(' ')}
  ${s === 'PV' ? 'gl_PointSize = o.size;' : ''}
  gl_Position = vec4(o.pos.xy, 2.0 * o.pos.z - o.pos.w, o.pos.w); // Metal clips z in 0..w, GL in -w..w
}`;
}
function fragmentSource(f) {
  const [s, args] = FRAGMENT[f];
  return `${HEADER}${COMMON}\n${ENTRY[f]}\n${decls(s, 'in')}
out vec4 fragColor;
void main() {
  ${s} I; I.pos = gl_FragCoord; ${names(s).map(n => `I.${n} = v_${n};`).join(' ')}
  fragColor = ${f}(${args});
}`;
}

/** The 64^3 tiling value noise every scene reads; same generator and seed as the Mac app. */
function makeNoise() {
  const n = 64, f = Math.fround;
  let seed = 0x9E3779B9;
  const rnd = () => { seed ^= seed << 13; seed ^= seed >>> 17; seed ^= seed << 5; seed >>>= 0; return f((seed % 65536) / 65535); };
  const lattice = c => Float32Array.from({ length: c * c * c }, rnd);
  const l16 = lattice(16), l32 = lattice(32);
  const value = (l, c, x, y, z) => {
    const s = c / n, px = x * s, py = y * s, pz = z * s, ix = px | 0, iy = py | 0, iz = pz | 0;
    const fade = t => t * t * t * (t * (t * 6 - 15) + 10);
    const fx = fade(px - ix), fy = fade(py - iy), fz = fade(pz - iz);
    const at = (a, b, d) => l[((iz + d) % c) * c * c + ((iy + b) % c) * c + (ix + a) % c];
    const mix = (a, b, t) => a + (b - a) * t;
    const z0 = mix(mix(at(0, 0, 0), at(1, 0, 0), fx), mix(at(0, 1, 0), at(1, 1, 0), fx), fy);
    const z1 = mix(mix(at(0, 0, 1), at(1, 0, 1), fx), mix(at(0, 1, 1), at(1, 1, 1), fx), fy);
    return mix(z0, z1, fz);
  };
  const out = new Float32Array(n * n * n);
  for (let z = 0; z < n; z++) for (let y = 0; y < n; y++) for (let x = 0; x < n; x++) {
    const v = value(l16, 16, x, y, z) * 0.78 + value(l32, 32, x, y, z) * 0.22;
    out[(z * n + y) * n + x] = Math.max(0, Math.min(1, (v - 0.5) * 1.15 + 0.5));
  }
  return out;
}

const clamp = (x, a, b) => Math.max(a, Math.min(b, x));
const dot = (a, b) => a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
const cross = (a, b) => [a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0]];
const norm = a => { const l = Math.hypot(...a); return a.map(x => x / l); };
function mul(a, b) { // column-major 4x4
  const m = new Float32Array(16);
  for (let c = 0; c < 4; c++) for (let r = 0; r < 4; r++) for (let k = 0; k < 4; k++) m[c * 4 + r] += a[k * 4 + r] * b[c * 4 + k];
  return m;
}
const identity = () => new Float32Array([1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]);

/** Cameras and uniforms, as SceneRenderer.uniforms in Scenes.swift. */
function uniforms(id, f, w, h) {
  const { sin, cos, PI } = Math, t = f.time, [mx, my] = f.mouse, asp = w / h, sc = SCENES[id];
  let eye = [0, 0, 5], at = [0, 0, 0], roll = 0, fov = 50;
  if (id === 'quantum') { const a = 0.35 + sin(t * 0.021) * 0.35; eye = [sin(a) * 34 + mx * 2, 17.5 + sin(t * 0.04) * 1.5 - my, -cos(a) * 34]; at = [0, 1.5, 4]; fov = 46; }
  else if (id === 'galaxy') { const a = t * 0.010 + 0.6; eye = [sin(a) * 12.0 + mx * 0.5, 5.1 + sin(t * 0.017) * 1.0 - my * 0.5, cos(a) * 12.0]; at = [0, -0.25, 0]; roll = -0.22; fov = 44; }
  else if (id === 'horizon') { const a = t * 0.006 - 0.4; eye = [sin(a) * 17 + mx * 0.6, 1.75 + sin(t * 0.020) * 0.35 - my * 0.5, cos(a) * 17]; at = [-1.1 * cos(a), -0.9, 1.1 * sin(a)]; roll = 0.24; fov = 46; }
  else if (id === 'fjord') { eye = [mx * 0.25 + sin(t * 0.02) * 0.3, 0.95 - my * 0.1, 0]; at = [sin(t * 0.013) * 0.6 + mx * 0.3, 3.35, 12]; fov = 54; }
  else if (id === 'abyss') { eye = [mx * 0.3 + sin(t * 0.03) * 0.25, -my * 0.2 + 0.1, 5.4]; at = [0, 0.15, 0]; fov = 46; }
  else if (id === 'city') {
    const z = (t * 0.42) % 6979;
    eye = [sin(t * 0.05) * 0.18 + mx * 0.12, 2.15 + sin(t * 0.031) * 0.20 - my * 0.1, z];
    at = [eye[0] + sin(t * 0.023) * 0.9 + mx * 0.4, eye[1] - 0.55, eye[2] + 8]; roll = sin(t * 0.027) * 0.015; fov = 54;
  }
  else if (id === 'glass') { eye = [mx * 0.35 + sin(t * 0.05) * 0.2, -my * 0.25 + 0.1, 6.6]; at = [0.1, 0, 0]; fov = 42; }
  else if (id === 'clouds') {
    eye = [mx * 0.4, 1.28 + sin(t * 0.03) * 0.06 - my * 0.1, 0];
    at = [eye[0] + 0.16 + sin(t * 0.011) * 0.05, eye[1] - 0.085, eye[2] + 1]; fov = 52;
  }
  const fwd = norm([at[0] - eye[0], at[1] - eye[1], at[2] - eye[2]]);
  let right = norm(cross(fwd, [0, 1, 0])), up = cross(right, fwd);
  const cr = cos(roll), sr = sin(roll);
  [right, up] = [right.map((v, i) => v * cr + up[i] * sr), up.map((v, i) => v * cr - right[i] * sr)];
  const tanH = Math.tan(fov * PI / 360), n = 0.05, fa = 160;
  const view = [right[0], up[0], -fwd[0], 0, right[1], up[1], -fwd[1], 0, right[2], up[2], -fwd[2], 0, -dot(right, eye), -dot(up, eye), dot(fwd, eye), 1];
  const proj = [1 / (asp * tanH), 0, 0, 0, 0, 1 / tanH, 0, 0, 0, 0, fa / (n - fa), -1, 0, 0, n * fa / (n - fa), 0];
  const pal = f.theme || sc.palette || DEFAULT_PALETTE;
  const pulse = f.sincePulse < 4 ? Math.pow(1 - f.sincePulse / 4, 1.5) : 0;
  return {
    vp: mul(proj, view), pvp: identity(),
    eye: [...eye, tanH], right: [...right, asp], up: [...up, 0], fwd: [...fwd, 0],
    a: [...pal[0], 1], b: [...pal[1], 1], c: [...pal[2], 1],
    t: [t, f.energy, pulse, f.sincePulse], m: [mx, my, f.light && sc.lightNative ? 1 : 0, f.theme ? 1 : 0],
    res: [w, h, h / 1000, f.detail], j: [0, 0, 0, 0], k: [0, 0, 0, 0],
  };
}

/** GPU side: the passes of SceneRenderer. Returns null if the context cannot render to float targets. */
function makeRenderer(gl) {
  if (!gl.getExtension('EXT_color_buffer_float')) return null;
  const floatLinear = gl.getExtension('OES_texture_float_linear');
  const samples4 = Math.min(4, gl.getParameter(gl.MAX_SAMPLES));
  const programs = new Map();
  gl.bindVertexArray(gl.createVertexArray());

  const noise = gl.createTexture();
  gl.activeTexture(gl.TEXTURE3);
  gl.bindTexture(gl.TEXTURE_3D, noise);
  gl.texImage3D(gl.TEXTURE_3D, 0, floatLinear ? gl.R32F : gl.R16F, 64, 64, 64, 0, gl.RED, gl.FLOAT, makeNoise());
  for (const a of ['MIN', 'MAG']) gl.texParameteri(gl.TEXTURE_3D, gl[`TEXTURE_${a}_FILTER`], gl.LINEAR);
  for (const a of ['S', 'T', 'R']) gl.texParameteri(gl.TEXTURE_3D, gl[`TEXTURE_WRAP_${a}`], gl.REPEAT);

  function shader(type, src, name) {
    const s = gl.createShader(type);
    gl.shaderSource(s, src); gl.compileShader(s);
    if (!gl.getShaderParameter(s, gl.COMPILE_STATUS) && !gl.isContextLost()) throw new Error(`${name} compile:\n${gl.getShaderInfoLog(s)}`);
    return s;
  }
  function program(v, f) {
    const key = `${v}|${f}`;
    let pr = programs.get(key);
    if (pr) return pr;
    const id = gl.createProgram();
    gl.attachShader(id, shader(gl.VERTEX_SHADER, vertexSource(v), v));
    gl.attachShader(id, shader(gl.FRAGMENT_SHADER, fragmentSource(f), f));
    gl.linkProgram(id);
    if (!gl.getProgramParameter(id, gl.LINK_STATUS) && !gl.isContextLost()) throw new Error(`${key} link:\n${gl.getProgramInfoLog(id)}`);
    const cache = new Map();
    pr = { id, loc: n => { if (!cache.has(n)) cache.set(n, gl.getUniformLocation(id, n)); return cache.get(n); } };
    gl.useProgram(id);
    ['tex0', 'tex1', 'tex2'].forEach((n, i) => gl.uniform1i(pr.loc(n), i));
    gl.uniform1i(pr.loc('nz'), 3);
    programs.set(key, pr);
    return pr;
  }
  function use(v, f, u) {
    const pr = program(v, f);
    gl.useProgram(pr.id);
    if (u) for (const name in u) {
      const loc = pr.loc(`u.${name}`);
      if (!loc) continue;
      if (u[name].length === 16) gl.uniformMatrix4fv(loc, false, u[name]); else gl.uniform4fv(loc, u[name]);
    }
    return pr;
  }

  function texture(w, h, format) {
    const t = gl.createTexture();
    gl.activeTexture(gl.TEXTURE0);
    gl.bindTexture(gl.TEXTURE_2D, t);
    gl.texStorage2D(gl.TEXTURE_2D, 1, format, w, h);
    for (const a of ['MIN', 'MAG']) gl.texParameteri(gl.TEXTURE_2D, gl[`TEXTURE_${a}_FILTER`], gl.LINEAR);
    for (const a of ['S', 'T']) gl.texParameteri(gl.TEXTURE_2D, gl[`TEXTURE_WRAP_${a}`], gl.CLAMP_TO_EDGE);
    const fbo = gl.createFramebuffer();
    gl.bindFramebuffer(gl.FRAMEBUFFER, fbo);
    gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, t, 0);
    return { t, fbo, w, h };
  }
  const drop = x => { if (x) { gl.deleteTexture(x.t); gl.deleteFramebuffer(x.fbo); } };

  // Render targets, rebuilt when the size or the scene's sample count changes.
  let key = '', color = null, chain = [], scene3d = null;
  let history = null, spare = null, historyKey = '', age = 0, lastVP = identity(), lastTime = 0, frameIndex = 0;

  function targets(samples, w, h) {
    const id = `${w}x${h}s${samples}`;
    if (id === key) return;
    key = id;
    drop(color); chain.forEach(drop);
    if (scene3d) { gl.deleteFramebuffer(scene3d.fbo); scene3d.buffers.forEach(b => gl.deleteRenderbuffer(b)); }
    color = texture(w, h, gl.RGBA16F);
    const buffer = (format, attachment) => {
      const b = gl.createRenderbuffer();
      gl.bindRenderbuffer(gl.RENDERBUFFER, b);
      gl.renderbufferStorageMultisample(gl.RENDERBUFFER, samples > 1 ? samples : 0, format, w, h);
      gl.framebufferRenderbuffer(gl.FRAMEBUFFER, attachment, gl.RENDERBUFFER, b);
      return b;
    };
    const fbo = gl.createFramebuffer();
    gl.bindFramebuffer(gl.FRAMEBUFFER, fbo);
    const buffers = [buffer(gl.DEPTH_COMPONENT32F, gl.DEPTH_ATTACHMENT)];
    if (samples > 1) buffers.push(buffer(gl.RGBA16F, gl.COLOR_ATTACHMENT0));
    else gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, color.t, 0);
    scene3d = { fbo, buffers, samples };
    chain = [];
    for (let i = 0, cw = w >> 1, ch = h >> 1; i < 5 && cw > 4 && ch > 4; i++, cw >>= 1, ch >>= 1) chain.push(texture(cw, ch, gl.R11F_G11F_B10F));
  }

  function drawScene(id, detail, u) {
    const { w, h } = color;
    gl.bindFramebuffer(gl.FRAMEBUFFER, scene3d.fbo);
    gl.viewport(0, 0, w, h);
    gl.enable(gl.DEPTH_TEST);
    gl.depthMask(true);
    gl.clearDepth(1);
    gl.clear(gl.DEPTH_BUFFER_BIT);
    // depth: 'on' tests and writes, 'read' tests only, 'off' neither
    function draw(v, f, count, { inst = 1, blend, depth = 'on', points = false, variant = 0 } = {}) {
      const pr = use(v, f, u);
      gl.depthFunc(depth === 'off' ? gl.ALWAYS : gl.LESS);
      gl.depthMask(depth === 'on');
      if (blend) { gl.enable(gl.BLEND); gl.blendFuncSeparate(gl.ONE, blend === 'add' ? gl.ONE : gl.ONE_MINUS_SRC_ALPHA, gl.ONE, gl.ONE); }
      else gl.disable(gl.BLEND);
      gl.uniform1i(pr.loc('variant'), variant);
      gl.drawArraysInstanced(points ? gl.POINTS : gl.TRIANGLES, 0, count, inst);
    }
    const bg = f => draw('full_v', f, 3, { depth: 'off' });
    const points = { blend: 'add', depth: 'off', points: true };
    if (id === 'quantum') { bg('quantum_bg'); draw('quantum_v', 'quantum_f', 30, { inst: 112 * 112 }); }
    else if (id === 'galaxy') {
      bg('galaxy_bg');
      draw('galaxy_v', 'galaxy_f', detail > 0.5 ? 620 : 300, { ...points, variant: 1 });
      draw('galaxy_v', 'galaxy_f', detail > 0.5 ? 90000 : 50000, points);
    }
    else if (id === 'horizon') bg('horizon_f');
    else if (id === 'fjord') { bg('fjord_bg'); draw('fjord_v', 'fjord_f', 320 * 160 * 6, { inst: 2 }); }
    else if (id === 'abyss') {
      bg('abyss_bg');
      draw('tent_v', 'tent_f', 18 * 30 * 6, { inst: 11, blend: 'premul', depth: 'off' });
      draw('bell_v', 'bell_f', 22 * 44 * 6, { inst: 11, blend: 'premul', depth: 'off' });
      draw('plankton_v', 'plankton_f', 1800, points);
    }
    else if (id === 'city') {
      bg('city_bg');
      draw('city_v', 'city_f', 60, { inst: 30 * 44, variant: 1 });
      draw('traffic_v', 'traffic_f', 150, { blend: 'add', depth: 'read', points: true, variant: 1 });
      draw('ground_v', 'ground_f', 6, { blend: 'premul' });
      draw('city_v', 'city_f', 60, { inst: 30 * 44 });
      draw('traffic_v', 'traffic_f', 150, { blend: 'add', depth: 'read', points: true });
    }
    else if (id === 'glass') { bg('glass_bg'); draw('glass_v', 'glass_f', 64 * 112 * 6, { inst: 9 }); }
    else if (id === 'clouds') bg('clouds_f');
    gl.depthMask(true);
    gl.disable(gl.BLEND);
    gl.disable(gl.DEPTH_TEST);
    if (scene3d.samples > 1) {
      gl.bindFramebuffer(gl.READ_FRAMEBUFFER, scene3d.fbo);
      gl.bindFramebuffer(gl.DRAW_FRAMEBUFFER, color.fbo);
      gl.blitFramebuffer(0, 0, w, h, 0, 0, w, h, gl.COLOR_BUFFER_BIT, gl.NEAREST);
    }
  }

  function fullscreen(f, sources, dst, post, u) {
    const pr = use('full_v', f, u);
    gl.bindFramebuffer(gl.FRAMEBUFFER, dst ? dst.fbo : null);
    gl.viewport(0, 0, dst ? dst.w : gl.drawingBufferWidth, dst ? dst.h : gl.drawingBufferHeight);
    sources.forEach((s, i) => { gl.activeTexture(gl.TEXTURE0 + i); gl.bindTexture(gl.TEXTURE_2D, s.t); });
    if (post) for (const name in post) gl.uniform4fv(pr.loc(`p.${name}`), post[name]);
    gl.drawArrays(gl.TRIANGLES, 0, 3);
    sources.forEach((_, i) => { gl.activeTexture(gl.TEXTURE0 + i); gl.bindTexture(gl.TEXTURE_2D, null); });
  }

  /** Bloom, tone and dim, into the canvas. */
  function finish(sc, f, picture) {
    const texel = t => ({ a: [0.5 / t.w, 0.5 / t.h, 0, 0] });
    let src = picture;
    for (const c of chain) { fullscreen('down_f', [src], c, texel(src)); src = c; }
    // widest level stays untouched as the far-blur source; the rest build the bloom
    for (let i = chain.length - 2; i >= 0; i--) fullscreen('up_f', [chain[i + 1]], chain[i], texel(chain[i + 1]));
    fullscreen('composite_f', [picture, chain[0], chain[chain.length - 1]], null, {
      a: [0, 0, sc.bloom ?? 0.14, f.light && !sc.lightNative ? 1 : 0],
      b: [f.dim, f.blur, f.saturation, 0.45],
      c: [f.light ? 1 : 0, (sc.exposure ?? 1) * (f.light && sc.lightNative ? 0.84 : 1), frameIndex, 0],
    });
  }

  return {
    /** Draws one frame of scene `id` into the canvas (already at its output size). */
    render(id, f) {
      const sc = SCENES[id];
      const q = clamp((sc.res ?? 1) * f.scale, 0.4, 1); // below this it turns to mush
      const w = Math.max(16, Math.floor(gl.drawingBufferWidth * q)), h = Math.max(16, Math.floor(gl.drawingBufferHeight * q));
      targets((sc.samples ?? 1) > 1 ? samples4 : 1, w, h);
      if (!chain.length) return;
      gl.activeTexture(gl.TEXTURE3);
      gl.bindTexture(gl.TEXTURE_3D, noise);
      const u = uniforms(id, f, w, h);
      if (sc.temporal === undefined) {
        frameIndex = (frameIndex + 1) % 64;
        drop(history); drop(spare); history = spare = null; historyKey = '';
        drawScene(id, f.detail, u);
        finish(sc, f, color);
        return;
      }
      // Start over when the picture is not a continuation of the last one; a new size just resamples the old picture.
      const hk = `${id}${f.light}${f.theme}`;
      if (hk !== historyKey || Math.abs(f.time - lastTime) > 0.5) { historyKey = hk; age = 0; lastVP = u.vp; lastTime = f.time; }
      if (!history) age = 0;
      const halton = b => { let i = frameIndex % 16 + 1, r = 0, k = 1; while (i > 0) { k /= b; r += k * (i % b); i = Math.floor(i / b); } return r - 0.5; };
      // The first picture is settled in one go, so it never starts out grainy (and a still picture never stays so).
      for (let n = age === 0 ? 12 : 1; n > 0; n--) {
        frameIndex = (frameIndex + 1) % 64;
        u.pvp = lastVP;
        u.j = [halton(2) * 2 / w, halton(3) * 2 / h, frameIndex, Math.min(0.92, age / (age + 1))];
        u.k = [sc.temporal, id === 'clouds' ? (f.time - lastTime) * 0.16 : 0, 0, 0];
        drawScene(id, f.detail, u);
        if (!spare || spare.w !== w || spare.h !== h) { drop(spare); spare = texture(w, h, gl.RGBA16F); }
        const dst = spare;
        fullscreen('temporal_f', [color, history || color], dst, null, u);
        spare = history; history = dst;
        lastVP = u.vp; lastTime = f.time; age++;
      }
      finish(sc, f, history);
    },
  };
}

export function createScene(canvas) {
  const gl = canvas.getContext('webgl2', { alpha: false, antialias: false, depth: false, stencil: false });
  if (!gl) return null;
  let renderer = makeRenderer(gl);
  if (!renderer) return null;

  const o = { kind: 'none', palette: null, strength: 0.75, light: false, themed: false, quality: 'balanced', fps: 30, pauses: true };
  const reduce = matchMedia('(prefers-reduced-motion: reduce)');
  const timer = () => gl.getExtension('EXT_disjoint_timer_query_webgl2');
  let timing = timer(), queries = [], samples = [], governor = 1;
  let raf = 0, running = false, dirty = true, last = 0, time = Math.random() * 120, pulseAt = -Infinity;
  let mouse = [0, 0], want = [0, 0], cssW = 0, cssH = 0;

  const onPointer = e => {
    want = [clamp((e.clientX - innerWidth / 2) / Math.max(1, innerWidth / 2), -1, 1), clamp(-(e.clientY - innerHeight / 2) / Math.max(1, innerHeight / 2), -1, 1)];
  };
  const wake = () => { dirty = true; };
  const observer = new ResizeObserver(([e]) => { cssW = e.contentRect.width; cssH = e.contentRect.height; dirty = true; });
  const onLost = e => e.preventDefault();
  const onRestored = () => { renderer = makeRenderer(gl); timing = timer(); queries = []; dirty = true; };
  canvas.addEventListener('webglcontextlost', onLost);
  canvas.addEventListener('webglcontextrestored', onRestored);

  /** SceneGovernor: lower the render resolution when frames cost more than their share of GPU time. */
  function govern() {
    while (queries.length && gl.getQueryParameter(queries[0], gl.QUERY_RESULT_AVAILABLE)) {
      const q = queries.shift(), ms = gl.getQueryParameter(q, gl.QUERY_RESULT) / 1e6;
      gl.deleteQuery(q);
      if (gl.getParameter(timing.GPU_DISJOINT_EXT) || ms <= 0 || ms >= 1000) continue;
      samples.push(ms);
      if (samples.length < 20) continue;
      const med = samples.sort((a, b) => a - b)[10];
      samples = [];
      const budget = 1000 / Math.max(15, o.fps) * (o.quality === 'ultra' ? 0.5 : 0.22);
      if (med > budget) governor = Math.max(0.35, governor * Math.max(0.75, Math.sqrt(budget / med)));
      else if (med < budget * 0.45 && governor < 1) governor = Math.min(1, governor * 1.08);
    }
  }

  function frame(now) {
    raf = requestAnimationFrame(frame);
    if (!renderer || gl.isContextLost() || cssW <= 8 || cssH <= 8) return;
    const moving = !reduce.matches && !document.hidden && !(o.pauses && !document.hasFocus());
    // A change or a resize draws one picture even while paused.
    if (!dirty && (!moving || now - last < 1000 / o.fps - 4)) return;
    const dt = moving && last ? clamp((now - last) / 1000, 0, 0.1) : 0;
    last = now; dirty = false;
    time += dt;
    const k = 1 - Math.exp(-dt * 2.5);
    mouse = reduce.matches ? [0, 0] : mouse.map((m, i) => m + (want[i] - m) * k);

    const dpr = devicePixelRatio || 1;
    const scale = o.quality === 'eco' ? 1 : o.quality === 'high' || o.quality === 'ultra' ? dpr : Math.min(dpr, 1.5);
    const w = Math.max(16, Math.round(cssW * scale)), h = Math.max(16, Math.round(cssH * scale));
    if (canvas.width !== w || canvas.height !== h) { canvas.width = w; canvas.height = h; }

    let query = null;
    if (timing) { govern(); if (queries.length < 3) { query = gl.createQuery(); gl.beginQuery(timing.TIME_ELAPSED_EXT, query); } }
    try {
      renderer.render(o.kind, {
        time, energy: 0, mouse, light: o.light, theme: o.themed ? o.palette : null,
        sincePulse: Math.min(100, (performance.now() - pulseAt) / 1000),
        dim: 1 - o.strength, blur: 0, saturation: 1, detail: o.quality === 'eco' ? 0 : 1,
        scale: Math.min(1, governor) * (o.quality === 'ultra' ? 1.25 : 1),
      });
      canvas.style.opacity = '1';
    } catch (error) {
      api.error = error;
      console.error(error);
      canvas.dispatchEvent(new CustomEvent('sceneerror', { detail: error }));
      halt();
    } finally {
      if (query) { gl.endQuery(timing.TIME_ELAPSED_EXT); queries.push(query); }
    }
  }

  function start() {
    if (running) return;
    running = true; last = 0; dirty = true;
    addEventListener('pointermove', onPointer);
    addEventListener('focus', wake);
    observer.observe(canvas);
    raf = requestAnimationFrame(frame);
  }
  function halt() {
    running = false;
    cancelAnimationFrame(raf);
    removeEventListener('pointermove', onPointer);
    removeEventListener('focus', wake);
    observer.disconnect();
  }

  const api = {
    error: null,
    /** Partial updates. `time` (seconds of scene time) is only there to reproduce a particular picture. */
    set({ time: t, ...changes } = {}) {
      const kind = o.kind;
      Object.assign(o, changes);
      if (t !== undefined) time = t;
      if (!SCENES[o.kind]) o.kind = 'none';
      if (o.kind !== kind) {
        governor = 1; samples = []; api.error = null;
        canvas.style.transition = 'none';
        canvas.style.opacity = '0';
        if (o.kind !== 'none') { void canvas.offsetWidth; canvas.style.transition = 'opacity 0.7s'; }
      }
      dirty = true;
      if (o.kind === 'none') halt(); else start();
    },
    pulse() { pulseAt = performance.now(); dirty = true; },
    stop() { halt(); },
  };
  return api;
}
