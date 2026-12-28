// The web twin of LabView.swift.
import { h } from '../lib.js';
import { icon } from '../icons.js';
import { card, chip, button, metricTile, segmented, toggle, markdown, sectionTitle } from '../components.js';
import * as k from '../studio-kit.js';

export const title = 'Weight Lab';
export const heading = (state) => state.lab?.model?.name;
export const subtitle = (state) => {
  const m = state.lab?.model;
  return m ? `${(m.tensors || []).length} tensors · ${m.layerCount} blocks · ${k.fmt.params(m.paramCount)} parameters` : 'See and edit the weights';
};
export const toolbar = (state, api) => (state.lab?.model ? [
  k.modelMenu(state, api, 'Open Model', 'folder', (url) => api.call('lab.open', { url }), { cls: 'tool' }),
  h('button.tool', { title: 'Refresh Statistics', 'aria-label': 'Refresh Statistics', disabled: state.lab.statsLoading, onclick: () => api.call('lab.loadStats') }, icon('arrow.clockwise', 18)),
] : []);

export function render(state, api, ui) {
  const lab = state.lab || {};
  if (!lab.model) {
    return picker(state, api, 'cube.transparent.fill', 'Open a model in the Weight Lab',
      'See every tensor as a 3D tower, inspect the weights themselves, then edit them: rescale, prune, add or remove blocks, change metadata — by hand or by asking your AI.',
      lab.error, (url) => api.call('lab.open', { url }));
  }
  const mode = lab.searchMode ? 'search' : 'map';
  return h('div.lab', { 'data-key': 'lab' },
    h('div.lab-left', h('div.lab-modes', segmented([['map', 'Map'], ['search', 'Search']], mode, (v) => k.setter(state, api, ui)('lab.searchMode', v === 'search'))),
      h('div.lab-body', { 'data-key': mode }, lab.searchMode ? searchPane(state, api, ui, lab) : mapPane(state, api, ui, lab))),
    h('div.lab-side', inspector(state, api, ui, lab)));
}

export function picker(state, api, symbol, heading, message, error, onPick) {
  const models = state.app?.library ?? [];
  return h('div.picker-page',
    h('div.picker-hero', icon(symbol, 46), h('h1', heading), h('p', message), error && k.warning(error, 12),
      button('Choose Model…', { kind: 'primary', symbol: 'folder', onclick: async () => { const u = await k.pickModel(api); if (u) onPick(u); } })),
    models.length ? h('div.picker-grid', models.slice(0, 9).map((m) => h('button.tile', { onclick: () => onPick(m.url) },
      h('div.format-icon', { style: { width: '30px', height: '30px', 'border-radius': '8px' } }, icon(m.format === 'mlx' ? 'cube.transparent.fill' : m.format === 'hf' ? 'square.stack.3d.up.fill' : 'shippingbox.fill', 15)),
      h('div.col.grow', { style: { gap: '1px' } }, h('b.ellipsis', m.name), h('span.secondary.small', `${k.FORMATS[m.format] || m.format} · ${k.fmt.bytes(m.sizeBytes)}${m.quant ? ` · ${m.quant}` : ''}`))))) : null);
}

// Tensor helpers: the computed Swift properties, recomputed here when the server does not send them.
const layerOf = (t) => t.layer ?? (/(?:^|\.)(?:blk|layers|h)\.(\d+)\./.exec(t.name) ? Number(/(?:^|\.)(?:blk|layers|h)\.(\d+)\./.exec(t.name)[1]) : null);
const roleOf = (t) => t.role ?? t.name.replace(/^.*?(?:blk|layers|h)\.\d+\./, '').replace(/\.(weight|scales|biases)$/, '');
const rawValue = (lab, t) => {
  const s = lab.stats?.[t.name], l = layerOf(t);
  switch (lab.metric || 'Spread (σ)') {
    case 'Bits per weight': return t.bits;
    case 'Spread (σ)': return s?.std;
    case 'Magnitude': return s?.absmean;
    case 'Sparsity': return s?.sparsity;
    default: return l === null ? null : lab.importance?.[l];
  }
};
const leastImportant = (lab, n) => {
  const imp = lab.importance || [];
  if (imp.length <= 4) return [];
  return imp.map((v, i) => [i, v]).filter(([i]) => i >= 2 && i < imp.length - 1).sort((a, b) => a[1] - b[1]).slice(0, n).map((x) => x[0]).sort((a, b) => a - b);
};

const STOPS = [[0, [0.2, 0.46, 1]], [0.35, [0.42, 0.36, 0.98]], [0.65, [0.78, 0.33, 0.92]], [0.85, [0.98, 0.42, 0.55]], [1, [1, 0.72, 0.25]]];
function heat(v) {
  if (v === null || v === undefined) return [0.45, 0.45, 0.45];
  const x = Math.min(1, Math.max(0, v));
  const i = STOPS.findIndex((s, n) => n > 0 && x <= s[0]);
  const [a, b] = [STOPS[i - 1], STOPS[i]], t = (x - a[0]) / (b[0] - a[0]);
  return a[1].map((c, n) => c + (b[1][n] - c) * t);
}
const rgb = (c, light = 1, add = 0) => `rgb(${c.map((x) => Math.round(Math.min(1, x * light + add) * 255)).join(',')})`;
const HEAT_CSS = `linear-gradient(90deg,${STOPS.map(([p, c]) => `${rgb(c)} ${p * 100}%`).join(',')})`;
const format = (v) => (Math.abs(v) >= 10 ? v.toFixed(0) : v.toFixed(3));

function mapPane(state, api, ui, lab) {
  const set = k.setter(state, api, ui), tensors = lab.model.tensors || [];
  let lo = Infinity, hi = -Infinity;
  for (const t of tensors) { const v = rawValue(lab, t); if (v !== null && v !== undefined) { lo = Math.min(lo, v); hi = Math.max(hi, v); } }
  if (lo > hi) [lo, hi] = [0, 1];
  const surface = !!(ui.local.surface && lab.grid);
  const metrics = ['Bits per weight', 'Spread (σ)', 'Magnitude', 'Sparsity', 'Block importance'];
  view.set({
    blocks: tensors.map((t) => { const v = rawValue(lab, t); return { name: t.name, layer: layerOf(t), params: t.params, value: v === null || v === undefined ? null : hi > lo ? (v - lo) / (hi - lo) : 0.5 }; }),
    grid: surface ? lab.grid : null, selected: lab.selected, onSelect: (name) => api.call('lab.select', { name }),
  });
  queueMicrotask(() => view.mount());
  return h('div.lab-map',
    h('canvas.lab3d', { 'data-keep': '', 'data-key': 'lab3d', 'aria-label': '3D weight map' }),
    h('div.lab-controls.glass',
      h('div.row',
        k.select(metrics.map((m) => [m, m]), lab.metric || 'Spread (σ)', (v) => set('lab.metric', v), { width: 180, title: 'Metric' }),
        k.segmented([[false, 'Tower'], [true, 'Surface']], surface, (v) => { ui.local.surface = v; ui.render(); }, { width: 150, disabled: !lab.grid }),
        (lab.statsLoading || lab.gridLoading) && k.spinning()),
      h('div.row', h('span.secondary.small', format(lo)), h('div.heat-bar', { style: { background: HEAT_CSS } }), h('span.secondary.small', format(hi))),
      !['Bits per weight', 'Block importance'].includes(lab.metric) && !Object.keys(lab.stats || {}).length && !lab.statsLoading && k.note('Statistics need the Python runtime (Settings → Engines).', 'tiny'),
      lab.metric === 'Block importance' && !lab.importance?.length && button(lab.scanning ? 'Scanning…' : 'Scan block importance', { symbol: 'waveform.badge.magnifyingglass', tint: 'accent', disabled: lab.scanning, onclick: () => api.call('lab.scanLayers') })),
    h('div.lab-hint.glass', surface ? 'Height and colour show the size of the weights across this tensor. Drag to orbit, scroll to zoom.'
      : 'Each floor is a transformer block; each slab is a tensor, sized by parameter count. Click a slab to inspect it. Drag to orbit, scroll to zoom.'));
}

// A small painter's-algorithm renderer standing in for SceneKit: boxes (the tower) or a height field (one tensor).
const view = (() => {
  let canvas = null, data = null, signature = '', boxes = [], quads = [], extent = 10, raf = 0, last = 0;
  let spin = 0, pitch = null, zoom = 1, drag = null, faces = [];
  const FOV = 38 * Math.PI / 180;

  function tower(blocks) {
    const floors = new Map(), loose = blocks.filter((b) => b.layer === null && b.params > 4096);
    let maxParams = 1;
    for (const b of blocks) { maxParams = Math.max(maxParams, b.params); if (b.layer !== null) { if (!floors.has(b.layer)) floors.set(b.layer, []); floors.get(b.layer).push(b); } }
    const keys = [...floors.keys()].sort((a, b) => a - b), floorH = 0.42, gap = 0.16, height = keys.length * (floorH + gap);
    const width = (p) => 0.35 + 2.6 * (p / maxParams) ** 0.42;
    let widest = 4;
    boxes = [];
    keys.forEach((f, row) => {
      const items = floors.get(f).filter((b) => b.params > 4096).sort((a, b) => (a.name < b.name ? -1 : 1));
      const total = items.reduce((s, b) => s + width(b.params) + 0.12, 0);
      widest = Math.max(widest, total);
      let x = -total / 2;
      for (const b of items) { const w = width(b.params); boxes.push({ ...b, c: [x + w / 2, row * (floorH + gap) - height / 2, 0], s: [w, floorH, 2.4] }); x += w + 0.12; }
    });
    // Embeddings, output head and other loose tensors form the plinth.
    let x = -loose.length * 1.7;
    for (const b of loose.sort((a, b) => b.params - a.params).slice(0, 6)) { const w = Math.max(1.2, width(b.params) * 1.15); boxes.push({ ...b, c: [x + w / 2, -height / 2 - 0.9, 0], s: [w, 0.5, 3.4] }); x += w + 0.25; }
    extent = Math.max(widest * 1.15, height + 3, 8);
  }
  function surface(g) {
    const size = 12, at = (r, c) => { const v = g.values[r][Math.min(c, g.values[r].length - 1)]; return { p: [c / (g.cols - 1) * size - size / 2, v * 3.2 - 1.2, r / (g.rows - 1) * size - size / 2], v }; };
    quads = [];
    for (let r = 0; r < g.rows - 1; r++) for (let c = 0; c < g.cols - 1; c++) {
      const q = [at(r, c), at(r + 1, c), at(r + 1, c + 1), at(r, c + 1)];
      quads.push({ pts: q.map((x) => x.p), colour: heat(q.reduce((s, x) => s + x.v, 0) / 4) });
    }
    boxes = []; extent = 12;
  }

  function draw() {
    const ctx = canvas.getContext('2d'), dpr = devicePixelRatio || 1, W = canvas.clientWidth, H = canvas.clientHeight;
    if (!W || !H) return;
    if (canvas.width !== Math.round(W * dpr) || canvas.height !== Math.round(H * dpr)) { canvas.width = Math.round(W * dpr); canvas.height = Math.round(H * dpr); }
    ctx.setTransform(dpr, 0, 0, dpr, 0, 0); ctx.clearRect(0, 0, W, H);
    const dist = extent / 2 / Math.tan(FOV / 2) * 1.12, target = [0, extent * 0.03, 0];
    const rest = [dist * 0.52, dist * 0.24 - target[1], dist * 0.82];
    const radius = Math.hypot(...rest) * zoom, yaw = Math.atan2(rest[0], rest[2]) - spin, el = pitch ?? Math.asin(rest[1] / Math.hypot(...rest));
    // The model turns under a fixed camera; turning the camera the other way is the same picture.
    const eye = [radius * Math.cos(el) * Math.sin(yaw), target[1] + radius * Math.sin(el), radius * Math.cos(el) * Math.cos(yaw)];
    const fwd = norm(sub(target, eye)), right = norm(cross(fwd, [0, 1, 0])), up = cross(right, fwd);
    const f = H / 2 / Math.tan(FOV / 2);
    const project = (p) => { const d = sub(p, eye), z = Math.max(0.1, dot(d, fwd)); return [W / 2 + dot(d, right) * f / z, H / 2 - dot(d, up) * f / z]; };
    const light = norm([eye[0] * 0.6 + right[0] * radius * 0.4, eye[1] + radius * 0.5, eye[2] * 0.6 + right[2] * radius * 0.4]);
    const shade = (n) => 0.45 + 0.62 * Math.max(0, dot(n, light));
    faces = [];
    const paint = (pts, fill, name) => {
      ctx.beginPath(); pts.forEach(([x, y], i) => (i ? ctx.lineTo(x, y) : ctx.moveTo(x, y))); ctx.closePath();
      ctx.fillStyle = fill; ctx.strokeStyle = fill; ctx.lineWidth = 0.6; ctx.lineJoin = 'round'; ctx.fill(); ctx.stroke();
      if (name) faces.push({ pts, name });
    };
    if (boxes.length) {
      // Separated boxes have an exact back-to-front order: the one on the far side of the gap from the eye goes first.
      const order = (a, b) => {
        for (const i of [1, 0, 2]) {
          const gap = (a.s[i] + b.s[i]) / 2 - 1e-4;
          if (b.c[i] - a.c[i] >= gap) { const mid = (a.c[i] + a.s[i] / 2 + b.c[i] - b.s[i] / 2) / 2; return eye[i] > mid ? -1 : 1; }
          if (a.c[i] - b.c[i] >= gap) { const mid = (b.c[i] + b.s[i] / 2 + a.c[i] - a.s[i] / 2) / 2; return eye[i] > mid ? 1 : -1; }
        }
        return 0;
      };
      for (const box of [...boxes].sort(order)) {
        const base = heat(box.value), glow = box.name === data.selected ? 0.42 : 0;
        for (let axis = 0; axis < 3; axis++) for (const side of [-1, 1]) {
          if ((eye[axis] - (box.c[axis] + side * box.s[axis] / 2)) * side <= 0) continue;
          const [u, v] = [(axis + 1) % 3, (axis + 2) % 3];
          const pts = [[-1, -1], [1, -1], [1, 1], [-1, 1]].map(([a, b]) => { const p = [...box.c]; p[axis] += side * box.s[axis] / 2; p[u] += a * box.s[u] / 2; p[v] += b * box.s[v] / 2; return project(p); });
          const n = [0, 0, 0]; n[axis] = side;
          paint(pts, rgb(base, shade(n), glow), box.name);
        }
      }
    } else {
      const depth = (q) => q.pts.reduce((s, p) => s + dot(sub(p, eye), fwd), 0);
      for (const q of quads.map((q) => [depth(q), q]).sort((a, b) => b[0] - a[0]).map((x) => x[1])) {
        let n = norm(cross(sub(q.pts[1], q.pts[0]), sub(q.pts[3], q.pts[0])));
        if (n[1] < 0) n = n.map((x) => -x);
        paint(q.pts.map(project), rgb(q.colour, shade(n)));
      }
    }
  }
  const sub = (a, b) => [a[0] - b[0], a[1] - b[1], a[2] - b[2]];
  const dot = (a, b) => a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
  const cross = (a, b) => [a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0]];
  const norm = (a) => { const l = Math.hypot(...a) || 1; return a.map((x) => x / l); };

  function loop(now) {
    if (!canvas.isConnected) { raf = 0; return; }
    raf = requestAnimationFrame(loop);
    if (now - last < 33) return;             // a slow turntable does not need 60
    if (!drag && !matchMedia('(prefers-reduced-motion: reduce)').matches) spin += Math.min(100, now - (last || now)) / 90000 * Math.PI * 2;
    last = now; draw();
  }
  const inside = (pts, x, y) => pts.reduce((hit, [ax, ay], i) => { const [bx, by] = pts[(i + pts.length - 1) % pts.length]; return (ay > y) !== (by > y) && x < (bx - ax) * (y - ay) / (by - ay) + ax ? !hit : hit; }, false);

  function wire(el) {
    el.onpointerdown = (e) => { drag = { x: e.clientX, y: e.clientY, moved: 0 }; el.setPointerCapture(e.pointerId); };
    el.onpointermove = (e) => {
      if (!drag) return;
      const dx = e.clientX - drag.x, dy = e.clientY - drag.y;
      drag = { x: e.clientX, y: e.clientY, moved: drag.moved + Math.abs(dx) + Math.abs(dy) };
      spin += dx * 0.008; pitch = Math.max(-1.45, Math.min(1.45, (pitch ?? 0.24) + dy * 0.008)); draw();
    };
    el.onpointerup = (e) => {
      if (drag && drag.moved < 4 && boxes.length) {
        const r = el.getBoundingClientRect();
        data.onSelect(faces.findLast((f) => inside(f.pts, e.clientX - r.left, e.clientY - r.top))?.name ?? null);
      }
      drag = null;
    };
    el.onwheel = (e) => { e.preventDefault(); zoom = Math.max(0.3, Math.min(3, zoom * Math.exp(e.deltaY * 0.001))); draw(); };
  }

  return {
    set(next) {
      const sig = JSON.stringify([next.blocks, next.grid?.rows, next.grid?.values?.[0]?.[0]]);
      data = next;
      if (sig !== signature) { signature = sig; if (next.grid && next.grid.rows > 1 && next.grid.cols > 1) surface(next.grid); else tower(next.blocks); }
    },
    mount() {
      const slot = document.querySelector('canvas.lab3d');
      if (!slot) return;
      if (!canvas) { canvas = slot; wire(canvas); } else if (slot !== canvas) slot.replaceWith(canvas);
      draw();
      raf ||= requestAnimationFrame(loop);
    },
  };
})();

const heatmaps = new WeakMap();
function heatmap(grid) {
  let url = heatmaps.get(grid);
  if (!url) {
    const c = document.createElement('canvas'); c.width = grid.cols; c.height = grid.rows;
    const ctx = c.getContext('2d');
    grid.values.forEach((row, r) => row.forEach((v, i) => { ctx.fillStyle = rgb(heat(v)); ctx.fillRect(i, r, 1, 1); }));
    heatmaps.set(grid, (url = c.toDataURL()));
  }
  return h('img.heatmap', { src: url, alt: 'Heat map of the sampled weights' });
}

const DEFAULT_AMOUNT = { scale: 1.05, prune: 0.1, noise: 0.01, clip: 4 };
function inspector(state, api, ui, lab) {
  const set = k.setter(state, api, ui), m = lab.model, local = ui.local, layers = m.layerCount || 0;
  local.opKind ??= 'scale'; local.pattern ??= ''; local.amount ??= 1.05; local.context ??= ''; local.slim ??= 2; local.grow ??= 2;
  const ops = lab.ops || [], keep = (patch) => { Object.assign(local, patch); ui.render(); };
  const addOp = (op, name) => { api.call('lab.addOp', op); if (name) set('lab.outputName', name); };
  const selected = (m.tensors || []).find((t) => t.name === lab.selected);
  const importance = lab.importance || [];
  return [
    selected && tensorCard(api, lab, selected),
    askCard(state, api, ui, lab),
    m.format !== 'gguf' && programCard(state, api, ui, lab),

    card(null, h('div.stack',
      k.label('Structure', 'square.3.layers.3d'),
      k.note('Change how many blocks the model has. Fewer blocks means fewer parameters active on every token; extra blocks add capacity that training can then fill.'),
      h('div.row.spread',
        k.stepper(`Slim by ${local.slim} block${local.slim === 1 ? '' : 's'}`, local.slim, (v) => keep({ slim: v }), { min: 1, max: Math.max(1, Math.floor(layers / 2)) }),
        button('Add', { tint: 'accent', onclick: () => {
          const mid = Math.floor(layers / 2);
          const pick = importance.length ? leastImportant(lab, local.slim) : Array.from({ length: local.slim }, (_, i) => mid + i);
          addOp({ op: 'drop_layers', layers: pick }, `slim${layers - pick.length}L`);
        } })),
      !importance.length && m.format !== 'gguf' ? k.link(lab.scanning ? 'Scanning…' : 'Scan first, so the least useful blocks are removed', () => api.call('lab.scanLayers'), lab.scanning)
        : importance.length ? k.note(`Least important blocks: ${leastImportant(lab, 6).join(', ')}`, 'tiny') : null,
      h('div.row.spread',
        k.stepper(`Grow by ${local.grow} block${local.grow === 1 ? '' : 's'}`, local.grow, (v) => keep({ grow: v }), { min: 1, max: Math.max(1, layers) }),
        button('Add', { tint: 'accent', onclick: () => {
          const lo = Math.max(0, Math.floor(layers / 2) - Math.floor(local.grow / 2));
          addOp({ op: 'grow_layers', layers: Array.from({ length: Math.max(0, Math.min(layers, lo + local.grow) - lo) }, (_, i) => lo + i) }, `grown${layers + local.grow}L`);
        } })),
      k.note('New blocks start neutral: output is identical to the original until you teach them in Train (set “Blocks trained” to all).', 'tiny'))),

    archCards(state, api, ui, lab),

    card(null, h('div.stack',
      k.label('Weights', 'slider.horizontal.below.square.and.square.filled'),
      k.segmented([['scale', 'Scale'], ['prune', 'Prune'], ['noise', 'Noise'], ['clip', 'Clip']], local.opKind, (v) => keep({ opKind: v, amount: DEFAULT_AMOUNT[v] })),
      k.field(local.pattern, (v) => keep({ pattern: v }), { placeholder: 'Tensor name contains… (blank = every weight matrix)', mono: true, key: 'pattern' }),
      h('div.row.spread', h('span', { style: { 'font-size': '12px' } }, { scale: 'Multiply by', prune: 'Zero the smallest', noise: 'Noise, as a share of σ', clip: 'Clip beyond (σ)' }[local.opKind]),
        h('div.row', k.field(local.amount, (v) => keep({ amount: v }), { number: true, width: 80, key: 'amount' }), local.opKind === 'prune' && h('span.secondary.small', `(${Math.trunc(local.amount * 100)}%)`))),
      h('div.row.spread', lab.selected ? k.link('Use selected tensor', () => keep({ pattern: lab.selected })) : h('span'),
        button('Add', { tint: 'accent', onclick: () => addOp({ op: local.opKind, pattern: local.pattern, amount: local.amount }) })))),

    m.format === 'gguf' && card(null, h('div.stack',
      k.label('Context window', 'arrow.left.and.right.text.vertical'),
      k.note(`This model was trained for ${(m.contextLength || 0).toLocaleString()} tokens. You can raise the limit stored in the file; pair it with “Extend context (YaRN)” in Chat so quality holds up beyond the trained length.`),
      h('div.row', k.field(local.context, (v) => keep({ context: v }), { placeholder: `New limit, e.g. ${Math.max(8192, (m.contextLength || 0) * 2)}`, width: 190, key: 'context' }),
        button('Add', { tint: 'accent', onclick: () => {
          const n = Number(local.context.replace(/,/g, ''));
          if (Number.isInteger(n) && n >= 256) addOp({ op: 'set_meta', key: `${m.architecture}.context_length`, value: String(n) }, `ctx${Math.floor(n / 1024)}k`);
        } })))),

    card({ highlighted: ops.length > 0 }, h('div.stack',
      k.label('Changes to apply', 'list.bullet.rectangle'),
      !ops.length && k.note('Nothing queued. Add a structure or weight change above, or ask your AI: “remove the two least important blocks from this model”.', 'big'),
      ops.map((op) => h('div.row.spread', { style: { 'flex-wrap': 'nowrap' } }, h('span', { style: { 'font-size': '12px' } }, op.summary),
        k.iconButton('xmark.circle.fill', 'Remove', () => api.call('lab.removeOp', { id: op.id })))),
      ops.length ? [
        h('div.row', { style: { 'flex-wrap': 'nowrap' } }, h('span', { style: { 'font-size': '12px', 'white-space': 'nowrap' } }, 'Save as'), k.field(lab.outputName ?? 'edited', (v) => set('lab.outputName', v), { placeholder: 'name', key: 'outputName' })),
        k.note('The original is never changed; a new model is written beside your other outputs.', 'tiny'),
        lab.busy && [h('div.bar', h('div', { style: { width: `${Math.round((lab.progress || 0) * 100)}%` } })), h('div.note.tiny.ellipsis', lab.note)],
        h('div', button(lab.busy ? 'Working…' : 'Apply and Save', { kind: 'primary', symbol: 'wand.and.stars', disabled: lab.busy, onclick: () => api.call('lab.apply') })),
      ] : null,
      lab.lastOutput && [h('hr.divider'), h('b', { style: { 'font-size': '12px' } }, `Saved ${String(lab.lastOutput).split(/[\\/]/).pop()}`),
        h('div.row',
          button('Open in Lab', { symbol: 'cube.transparent', onclick: () => api.call('lab.open', { url: lab.lastOutput }) }),
          button('Chat', { symbol: 'bubble.left.fill', onclick: () => api.call('chat.load', { path: lab.lastOutput }) }),
          button('Train', { symbol: 'graduationcap.fill', onclick: () => api.call('train.setStudent', { url: lab.lastOutput }) }))],
      lab.error && k.warning(lab.error, 11.5))),
  ];
}

function tensorCard(api, lab, t) {
  const s = lab.stats?.[t.name], l = layerOf(t), num = (v, f) => (v === null || v === undefined ? '—' : f(v));
  return card(null, h('div.stack',
    h('div.row.spread', { style: { 'flex-wrap': 'nowrap' } },
      h('div.col.grow', { style: { gap: '2px' } }, h('div.mono.ellipsis', { style: { 'font-size': '14px', 'font-weight': '600' } }, roleOf(t)), h('span.secondary.small', l === null ? 'Shared tensor' : `Block ${l}`)),
      k.iconButton('xmark.circle.fill', 'Close', () => api.call('lab.select', { name: null }))),
    h('div.row', { style: { gap: '6px' } }, chip((t.shape || []).join(' × '), 'square.grid.3x3'), chip(t.type, 'dial.medium', 'accent'), chip(`${k.fmt.params(t.params)} params`)),
    s && h('div.tiles.pairs',
      metricTile('Spread', num(s.std, (v) => v.toFixed(4))), metricTile('Typical size', num(s.absmean, (v) => v.toFixed(4))),
      metricTile('Largest', num(s.absmax, (v) => v.toFixed(3))), metricTile('Zeros', num(s.sparsity, (v) => (v * 100).toFixed(1) + '%'))),
    lab.grid && lab.gridFor === t.name ? heatmap(lab.grid) : lab.gridLoading ? h('div.row', k.spinning(), k.note('Sampling weights…', 'tiny')) : null));
}

// WeightSearchPane in LabView.swift.
const EXAMPLES = ['Paris France capital', 'cooking food recipes', 'attention layer:2', 'max>5', 'zeros>1%', 'value:0.25'];

function searchPane(state, api, ui, lab) {
  const set = k.setter(state, api, ui), query = lab.searchQuery || '', withAI = !!lab.searchWithAI, a = lab.searchAnswer, r = lab.searchResult;
  const run = (q) => { if (q !== undefined) set('lab.searchQuery', q); api.call('lab.search'); };
  const row = (x, showID) => h('button.row-card.hit', { class: x.tensor && x.tensor === lab.selected && 'on', onclick: () => x.tensor && api.call('lab.select', { name: x.tensor }) },
    h('div.row.spread', { style: { 'flex-wrap': 'nowrap' } }, h('b.mono.ellipsis', (showID ? `[${x.id}] ` : '') + x.title),
      h('span.row', x.weak && h('span.warn-text.small', 'weak'), x.kind !== 'number' && h('span.secondary.small', String(Number(x.score.toPrecision(3)))))),
    h('div.secondary.small', [x.snippet, x.detail].filter(Boolean).join(' · ')));
  return h('div.search-scroll', h('div.search-col',
    h('div.search-box', icon('magnifyingglass', 17),
      h('input', { value: query, placeholder: withAI ? 'Ask anything about this model' : 'Search these weights', 'aria-label': 'Search these weights',
        oninput: (e) => set('lab.searchQuery', e.target.value), onkeydown: (e) => { if (e.key === 'Enter') run(); } }),
      lab.searching ? button('Stop', { onclick: () => api.call('lab.stopSearch') }) : button('Search', { tint: 'accent', disabled: !query.trim(), onclick: () => run() })),
    h('div.row', { class: withAI && 'dim', style: { gap: '6px' } }, (lab.searchKinds || []).map((x) => h('button.plain', { disabled: withAI, 'aria-pressed': String(x.id === lab.searchKind), onclick: () => set('lab.searchKind', x.id) }, chip(x.title, null, 'accent', x.id === lab.searchKind)))),
    h('div.row', toggle('Ask my AI', withAI, (v) => set('lab.searchWithAI', v), { sw: true, disabled: lab.searching }), withAI && aiPicker(state, api, ui, lab)),
    withAI && k.note(lab.searchPrivacy, 'tiny'),
    lab.searching && h('div.row', k.spinning(), h('span.note.tiny', lab.searchNote)),
    lab.searchError && k.warning(lab.searchError, 12),
    a ? [card(null, h('div.stack', markdown(a.answer, api), (a.warnings || []).map((w) => k.warning(w, 11)), k.note(`Answered by ${a.by}` + (a.searches.length ? ` · searched: ${a.searches.join(', ')}` : ''), 'tiny'))),
      a.cited.length ? sectionTitle('Cited results') : null, a.cited.map((x) => row(x, true))]
      : r ? [r.notes.map((n) => h('b', { style: { 'font-size': '12.5px' } }, n)),
        r.sections.map((s) => [h('div.row', sectionTitle(s.title), s.weak && chip('Weak', 'exclamationmark', 'orange')), s.note && k.note(s.note, 'tiny'), s.hits.map((x) => row(x)),
          s.total > s.hits.length && k.note(`Showing ${s.hits.length} of ${s.total.toLocaleString()}.`, 'tiny')])]
        : !lab.searching && !lab.searchError && [k.note('Find tensors, numbers, words and neurons. A match is a statistical association in the weights, not a stored fact.'),
          h('div.row', EXAMPLES.map((e) => button(e, { onclick: () => run(e) })))]));
}

function aiPicker(state, api, ui, lab) {
  const providers = (state.app?.providers || []).filter((p) => p.ok).map((p) => ({ id: p.kind, title: p.title }));
  const title = lab.aiTitle || 'No AI';
  const set = k.setter(state, api, ui);
  return k.menu(title, null, [{ id: '', title: 'Agent AI from Settings' }, ...providers].map((p) => ({ title: (p.id === (lab.labAI || '') ? '✓ ' : '') + p.title, pick: () => set('lab.labAI', p.id) })),
    { cls: 'quiet-menu', disabled: lab.asking || lab.busy, title: 'Which AI answers here. To use a model on this Mac, load it in Chat first.'.replace('Mac', 'PC') });
}
const hasAI = (state, lab) => !!lab.aiTitle;

function askCard(state, api, ui, lab) {
  const set = k.setter(state, api, ui), m = lab.model, answers = lab.answers || [], question = lab.question || '';
  const ideas = lab.selected ? ['What does this tensor do?', 'What stands out in it?']
    : m.format === 'gguf' ? [`Which neurons in block ${Math.floor(m.layerCount * 3 / 4)} push toward “Paris”?`, 'Which tensors look unusual?']
      : ['Which blocks matter most for “What is the capital of France?”', 'Which neurons push toward “Paris”, and do they matter?'];
  return card({ highlighted: lab.asking }, h('div.stack',
    h('div.row.spread', k.label('Ask About These Weights', 'questionmark.bubble'), aiPicker(state, api, ui, lab)),
    k.note(m.format === 'gguf' ? 'Your AI reads this model’s real weights to answer. GGUF parts can be read but not switched off here, so what they do while running stays untested; open the MLX or Safetensors version for that.'
      : 'Your AI answers by measuring: reading neurons as words, seeing which text excites them, and switching parts off to see what changes. It can’t edit anything from here.'),
    answers.map((a) => [h('div.stack.tight',
      h('b.selectable', { style: { 'font-size': '12.5px' } }, a.question),
      h('div.pre.selectable', { style: { 'font-size': '12.5px' } }, a.answer),
      (a.warnings || []).map((w) => k.warning(w, 11)),
      a.evidence?.length ? disclosure(ui, 'ev' + a.id, `${a.evidence.length} measurement${a.evidence.length === 1 ? '' : 's'} · answered by ${a.by}`,
        a.evidence.map((e) => [h('div.mono', { style: { 'font-size': '10.5px', 'font-weight': '600' } }, `E${e.id}  ${e.tool} ${e.args}`), h('div.mono.secondary.clamp14.selectable', { style: { 'font-size': '10px' } }, e.result)])) : null), h('hr.divider')]),
    k.area(question, (v) => set('lab.question', v), { placeholder: answers.length ? 'Ask a follow-up' : 'e.g. What does neuron 120 in block 5 do?', rows: 1, onEnter: () => api.call('lab.ask'), key: 'question' }),
    lab.asking ? h('div.row', { style: { 'flex-wrap': 'nowrap' } }, k.spinning(), h('div.note.tiny.clamp2.grow', lab.askNote), button('Stop', { onclick: () => api.call('lab.stopAsking') }))
      : h('div.row.spread', { style: { 'align-items': 'flex-start', 'flex-wrap': 'nowrap' } },
        !answers.length ? h('div.col.grow', { style: { gap: '4px', 'align-items': 'flex-start' } }, ideas.map((i) => h('button.linkish.ellipsis', { style: { 'max-width': '100%', 'font-size': '11px' }, onclick: () => set('lab.question', i) }, i))) : k.link('Clear', () => set('lab.answers', [])),
        button('Ask', { symbol: 'arrow.up.circle.fill', tint: 'accent', disabled: !question.trim() || !hasAI(state, lab), onclick: () => api.call('lab.ask') })),
    !hasAI(state, lab) && k.note('Connect an AI in Settings to ask.', 'tiny'),
    lab.error && k.warning(lab.error, 11)));
}

function disclosure(ui, id, text, ...kids) {
  const open = !!ui.local[id];
  return h('div.stack.tight', h('button.disclose', { class: open && 'open', 'aria-expanded': String(open), onclick: () => { ui.local[id] = !open; ui.render(); } }, icon('chevron.right', 10), h('span', text)), open && kids);
}

function programCard(state, api, ui, lab) {
  const set = k.setter(state, api, ui), goal = lab.programGoal || '', rounds = lab.programRounds ?? 3, log = lab.programLog || [], r = lab.program;
  const pc = (a, b) => `${Math.round(a)}% → ${Math.round(b)}%`;
  return card({ highlighted: !!r }, h('div.stack',
    h('div.row.spread', k.label('Program the Weights', 'wand.and.sparkles'), aiPicker(state, api, ui, lab)),
    lab.answers?.length ? k.note('The answers above are passed along as findings.', 'tiny') : null,
    k.note('Describe a change. Your AI writes tests for it, reads the model\'s weights and which neurons and heads respond to it, then edits those weights directly: no training, no data. Every edit is measured, and kept only if the tests improve while ordinary behaviour holds.'),
    k.area(goal, (v) => set('lab.programGoal', v), { placeholder: 'e.g. Stop starting replies with “Certainly!”', key: 'programGoal' }),
    h('div.row.spread', k.stepper(`${rounds} round${rounds === 1 ? '' : 's'}`, rounds, (v) => set('lab.programRounds', v), { min: 1, max: 10 }),
      button('Program', { symbol: 'wand.and.sparkles', tint: 'accent', disabled: lab.busy || !goal.trim() || !hasAI(state, lab), onclick: () => api.call('lab.programWeights') })),
    log.length && (lab.busy || r) ? h('div.stack.tight', log.slice(-6).map((l) => h('div.note.tiny.clamp3', l))) : null,
    r && [h('div.tiles', metricTile('Goal tests', pc(r.baseline, r.best), null, r.best > r.baseline ? 'green-text' : null), metricTile('Control', pc(r.baselineControl, r.bestControl))),
      (r.rounds || []).map((x) => h('div.col', { style: { gap: '2px' } },
        h('div.row', h('b', { style: { 'font-size': '11.5px' } }, `Round ${x.round}`), chip(x.kept ? 'Kept' : 'Rejected', null, x.kept ? 'green' : null), h('span.grow'), h('span.secondary.small', `${Math.trunc(x.score)}% · control ${Math.trunc(x.control)}%`)),
        h('div.mono.secondary.pre.selectable', { style: { 'font-size': '10.5px' } }, (x.ops || []).join('\n')))),
      r.outputPath ? h('div.row', button('Chat with It', { symbol: 'bubble.left.fill', tint: 'accent', onclick: () => api.call('chat.load', { path: r.outputPath }) }), button('Show', { symbol: 'folder', onclick: () => api.call('app.reveal', { path: r.outputPath }) }))
        : k.note('No edit beat the original, so nothing was saved.', 'tiny')]));
}

// ArchCards (Studio.swift): sparse-active model and team of specialists.
function archCards(state, api, ui, lab) {
  const m = lab.model, local = ui.local;
  if (local.archModel !== m.url) Object.assign(local, { archModel: m.url, parts: [] });
  local.experts ??= 8; local.active ??= 6; local.recover ??= 300;
  const keep = (patch) => { Object.assign(local, patch); ui.render(); };
  const ok = lab.sparsifySupported ?? (m.format !== 'gguf' && ['llama', 'mistral', 'qwen3'].includes(m.architecture));
  const mlp = (m.tensors || []).filter((t) => /gate_proj|up_proj|down_proj/.test(roleOf(t))).reduce((s, t) => s + t.params, 0);
  const projected = Math.round(m.paramCount - mlp * (1 - local.active / Math.max(1, local.experts)));
  const r = lab.sparse, parts = local.parts;
  const head = (text, symbol) => h('div.row', k.label(text, symbol), chip('Experimental', null, 'orange'));
  return [
    card(null, h('div.stack',
      head('Sparse-active model', 'circle.hexagongrid.fill'),
      k.note('Splits each block’s MLP into groups of neurons that fire together, and switches on only some of them per token. The dense model then re-teaches its sparse copy.'),
      ok ? [
        h('div.row', h('span', { style: { 'font-size': '12px' } }, 'Groups'), k.select([4, 8, 16].map((n) => [n, String(n)]), local.experts, (v) => keep({ experts: v, active: Math.min(local.active, v - 1) }), { title: 'Groups' })),
        h('div', k.stepper(`${local.active} of ${local.experts} active`, local.active, (v) => keep({ active: v }), { min: 1, max: local.experts })),
        h('div', k.stepper(local.recover === 0 ? 'No recovery training' : `${local.recover} recovery steps`, local.recover, (v) => keep({ recover: v }), { min: 0, max: 3000, step: 100 })),
        h('div.tiles', metricTile('Total', k.fmt.params(m.paramCount)), metricTile('Active per token', k.fmt.params(projected), `${Math.round(100 * projected / Math.max(1, m.paramCount))}% of the model`)),
        k.note('Attention always stays on, so about a third of the model is the floor. Expect a real quality cost, more so on small models: this shows you measured before-and-after numbers, and Train can win more back.', 'tiny'),
        h('div', button('Build Sparse Model', { symbol: 'circle.hexagongrid', tint: 'accent', disabled: lab.busy, onclick: () => api.call('lab.sparsify', { experts: local.experts, active: local.active, recover: local.recover }) })),
      ] : h('div.icon-line.note', icon('info.circle', 13), h('span', m.format === 'gguf' ? 'Open the MLX or Safetensors version of this model to use this.' : `Works on Llama, Mistral and Qwen3 models; this one is ${m.architecture}.`)),
      r && sparseResult(api, r))),
    card(null, h('div.stack',
      head('Team of specialists', 'person.3.fill'),
      k.note('Combines this model with your fine-tunes of it. Every specialist’s knowledge is kept; a router picks one per token, so total size grows while active size stays the same.'),
      ok ? [
        parts.map((p, i) => h('div.stack.tight',
          h('div.row.spread', { style: { 'flex-wrap': 'nowrap' } }, h('b.ellipsis', { style: { 'font-size': '12px' } }, p.name), k.iconButton('xmark.circle.fill', 'Remove', () => keep({ parts: parts.filter((x) => x !== p) }))),
          k.area(p.prompts, (v) => { p.prompts = v; ui.render(); }, { placeholder: 'Example requests it should handle, one per line', key: 'part' + i }))),
        h('div.row.spread',
          k.modelMenu(state, api, 'Add Specialist', 'plus', (url) => {
            if (!parts.length) parts.push({ url: m.url, name: m.name, prompts: 'Tell me about the history of Rome.\nWhat should I cook tonight?' });
            if (!parts.some((p) => p.url === url)) parts.push({ url, name: (state.app?.library || []).find((x) => x.url === url)?.name || String(url).split(/[\\/]/).pop(), prompts: '' });
            ui.render();
          }, { filter: (x) => x.format !== 'gguf' }),
          button('Merge', { symbol: 'arrow.triangle.merge', tint: 'accent', disabled: lab.busy || parts.length < 2 || parts.some((p) => !p.prompts.trim()),
            onclick: () => api.call('lab.mergeSpecialists', { parts: parts.map((p) => ({ url: p.url, prompts: p.prompts.split('\n').filter((x) => x.trim()) })) }) })),
      ] : k.note('Needs an MLX or Safetensors Llama, Mistral or Qwen3 model.'))),
  ];
}

function sparseResult(api, r) {
  return h('div.stack', h('hr.divider'),
    h('div.tiles.pairs',
      metricTile('Active params', k.fmt.params(r.activeParams), `of ${k.fmt.params(r.totalParams)}`),
      r.top1 != null && metricTile('Same top token', `${Math.round(r.top1)}%`, 'held-out text'),
      r.pplBefore != null && r.pplAfter != null && metricTile('Perplexity', `${r.pplBefore.toFixed(1)} → ${r.pplAfter.toFixed(1)}`, 'lower is better'),
      r.tpsBefore > 0 && r.tpsAfter != null && metricTile('Speed', `${Math.round(r.tpsBefore)} → ${Math.round(r.tpsAfter)}`, 'tokens per second')),
    r.top1 != null && r.top1 < 80 && k.warning('This is a large quality drop. Activate more groups, or train the result before using it.', 11.5),
    h('div.row',
      button('Chat', { symbol: 'bubble.left.fill', onclick: () => api.call('chat.load', { path: r.output }) }),
      button('Train', { symbol: 'graduationcap.fill', onclick: () => api.call('train.setStudent', { url: r.output }) }),
      button('Quantize', { symbol: 'square.stack.3d.down.forward.fill', onclick: () => api.call('quantize.attach', { url: r.output }) })));
}
