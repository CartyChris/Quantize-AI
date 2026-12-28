// The web twins of Theme.swift's components. Keep the two in step.
import { h } from './lib.js';
import { icon } from './icons.js';

export const PRESETS = {
  Indigo: [[0.25, 0.52, 1.0], [0.40, 0.38, 0.98], [0.66, 0.36, 0.97]], Ocean: [[0.10, 0.70, 0.90], [0.08, 0.50, 0.94], [0.18, 0.36, 0.90]],
  Aurora: [[0.10, 0.75, 0.62], [0.12, 0.58, 0.78], [0.44, 0.42, 0.95]], Sunset: [[0.98, 0.55, 0.25], [0.94, 0.34, 0.46], [0.72, 0.30, 0.80]],
  Forest: [[0.36, 0.74, 0.36], [0.16, 0.60, 0.44], [0.10, 0.48, 0.50]], Graphite: [[0.52, 0.56, 0.62], [0.42, 0.46, 0.54], [0.34, 0.37, 0.45]],
};
export const card = (opts, ...kids) => h('div.card', { class: [opts?.highlighted && 'highlighted', opts?.fill && 'fill'].filter(Boolean).join(' ') || false, style: opts?.padding !== undefined ? { padding: opts.padding + 'px' } : false }, ...kids);
export const chip = (text, symbol, tint, filled) => h('span.chip', { class: [tint, filled && 'filled'].filter(Boolean).join(' ') || false }, symbol && icon(symbol, 11), text);
const FIT = { comfortable: ['Fits', 'checkmark', 'green'], tight: ['Tight', 'exclamationmark', 'orange'], tooBig: ['Too big', 'xmark', 'red'] };
export const fitChip = (fit, title) => { const [t, s, c] = FIT[fit] || ['Unknown', 'questionmark', 'gray']; return chip(title || t, s, c); };
export const button = (label, { kind = 'soft', symbol, tint, disabled, onclick, title } = {}) =>
  h('button.btn', { class: `${kind}${tint ? ' ' + tint : ''}`, disabled, onclick, title, 'aria-label': label || title }, symbol && icon(symbol, kind === 'primary' ? 15 : 13), label);
export const emptyPane = (title, symbol, text, ...actions) =>
  h('div.empty', h('div.empty-card', h('div.empty-mark', icon(symbol, 34)), h('h2', title), h('p', text), actions.length ? h('div.row', ...actions) : null));
export const sectionTitle = (t) => h('h3.section-title', t);
export const metricTile = (title, value, caption, tint) => h('div.metric', h('div.metric-title', title), h('div.metric-value', { class: tint || false }, value), caption && h('div.metric-caption', caption));
export const fidelityRing = (value, size = 44) => {
  const color = value >= 93 ? 'var(--green)' : value >= 82 ? 'rgb(51,179,209)' : value >= 65 ? 'var(--orange)' : 'var(--red)';
  const w = size * 0.11, r = (size - w) / 2, c = 2 * Math.PI * r;
  return h('svg.ring', { width: size, height: size, viewBox: `0 0 ${size} ${size}` },
    h('circle', { cx: size / 2, cy: size / 2, r, fill: 'none', stroke: color, 'stroke-opacity': 0.18, 'stroke-width': w }),
    h('circle', { cx: size / 2, cy: size / 2, r, fill: 'none', stroke: color, 'stroke-width': w, 'stroke-linecap': 'round', 'stroke-dasharray': `${c * Math.max(0.02, Math.min(1, value / 100))} ${c}`, transform: `rotate(-90 ${size / 2} ${size / 2})` }),
    h('text', { x: size / 2, y: size / 2, 'text-anchor': 'middle', 'dominant-baseline': 'central', 'font-size': size * 0.34 }, String(Math.round(value))));
};
export const formatIcon = (format, size = 44) => h('div.format-icon', { style: { width: size + 'px', height: size + 'px', 'border-radius': size * 0.27 + 'px' } },
  icon(format === 'mlx' ? 'cube.transparent.fill' : format === 'hf' ? 'square.stack.3d.up.fill' : 'shippingbox.fill', Math.round(size * 0.5)));
export const progress = (value) => value === undefined || value === null ? h('div.spinner') : h('div.bar', h('div', { style: { width: `${Math.round(value * 100)}%` } }));

// Fenced code becomes a card; the rest gets bold, italic, inline code and links. Text is only ever added as text, never as HTML.
export function markdown(text, api) {
  const out = []; let inCode = false, lang = '', buf = [];
  const flush = (code) => {
    const body = buf.join('\n'); buf = [];
    if (!body.trim()) return;
    if (code) out.push(h('div.code', h('div.code-head', h('span', lang || 'code'), h('button.plain', { title: 'Copy code', onclick: () => navigator.clipboard.writeText(body) }, icon('doc.on.doc', 11))), h('pre', body)));
    else out.push(h('div.prose', inline(body.replace(/^\n+|\n+$/g, ''), api)));
  };
  for (const line of String(text).split('\n')) {
    if (line.trim().startsWith('```')) { flush(inCode); inCode = !inCode; lang = inCode ? line.trim().slice(3) : ''; }
    else buf.push(line);
  }
  flush(inCode);
  return h('div.markdown', out);
}
function inline(s, api) {
  const parts = []; const re = /(`[^`\n]+`)|(\*\*[^*\n]+\*\*)|(\*[^*\n]+\*)|(\[[^\]\n]+\]\(https?:\/\/[^)\s]+\))/g; let last = 0, m;
  while ((m = re.exec(s))) {
    parts.push(s.slice(last, m.index)); last = re.lastIndex;
    const t = m[0];
    if (m[1]) parts.push(h('code', t.slice(1, -1)));
    else if (m[2]) parts.push(h('strong', t.slice(2, -2)));
    else if (m[3]) parts.push(h('em', t.slice(1, -1)));
    else { const [, label, url] = t.match(/\[([^\]]+)\]\(([^)]+)\)/); parts.push(h('a', { href: '#', title: url, onclick: (e) => { e.preventDefault(); api?.call('app.openURL', { url }); } }, label)); }
  }
  parts.push(s.slice(last));
  return parts;
}

// ---- formatting (Fmt in Util.swift)
export const bytes = (n) => { n = Number(n) || 0; return n >= 1e9 ? `${(n / 1e9).toFixed(n >= 1e10 ? 1 : 2)} GB` : n >= 1e6 ? `${(n / 1e6).toFixed(0)} MB` : n >= 1e3 ? `${(n / 1e3).toFixed(0)} KB` : `${n} B`; };
export const params = (n) => { n = Number(n) || 0; return n >= 1e9 ? `${(n / 1e9).toFixed(n >= 1e10 ? 0 : 1)}B` : n >= 1e6 ? `${(n / 1e6).toFixed(0)}M` : n >= 1e3 ? `${(n / 1e3).toFixed(0)}K` : String(n); };
export const duration = (s) => { if (s < 1) return `${Math.round(s * 1000)} ms`; if (s < 60) return `${s.toFixed(1)}s`; const m = Math.floor(s / 60), r = Math.floor(s) % 60; return m < 60 ? `${m}m ${r}s` : `${Math.floor(m / 60)}h ${m % 60}m`; };
export const FORMATS = { gguf: 'GGUF', mlx: 'MLX', hf: 'Safetensors' };
export const ORIGINS = ['Quantize AI', 'LM Studio', 'Ollama', 'Hugging Face', 'Added'];
export const fitFor = (need, budgetGB) => { const b = budgetGB * 1073741824; return need <= b * 0.70 ? 'comfortable' : need <= b * 0.86 ? 'tight' : 'tooBig'; };
export const budget = (state) => state.app?.profile?.modelBudgetGB ?? state.app?.hardware?.ramGB ?? 16;

// ---- controls
export const spinner = () => h('div.spinner');
export const tool = (symbol, title, onclick, { disabled, on } = {}) => h('button.tool', { class: on && 'on', title, 'aria-label': title, disabled, onclick }, icon(symbol, 17));
export const segmented = (options, value, onpick, disabled) => h('div.segmented', options.map(([v, label]) => h('button', { class: v === value && 'on', disabled, 'aria-pressed': String(v === value), onclick: () => onpick(v) }, label)));
export const select = (value, options, onpick, { disabled, label } = {}) => h('select', { disabled, 'aria-label': label, onchange: (e) => onpick(options[e.target.selectedIndex][0]) }, options.map(([v, t]) => h('option', { selected: v === value }, t)));
export const toggle = (label, on, onset, { disabled, sw } = {}) => h('label.toggle', { class: sw && 'sw' }, h('span', label), h('input', { type: 'checkbox', checked: !!on, disabled, onchange: (e) => onset(e.target.checked) }));
export const slider = (value, min, max, step, onset, label) => h('input', { type: 'range', min, max, step, 'aria-label': label, value: String(value), oninput: (e) => onset(Number(e.target.value)) });
export const stepper = (label, value, min, max, step, onset) => h('div.field', h('span', label), h('div.pm',
  h('button', { 'aria-label': 'Decrease', disabled: value <= min, onclick: () => onset(Math.max(min, value - step)) }, '−'), h('button', { 'aria-label': 'Increase', disabled: value >= max, onclick: () => onset(Math.min(max, value + step)) }, '+')));
export const field = (label, ...kids) => h('div.field', h('span', label), h('div.field-value', ...kids));
export const group = (title, ...kids) => h('section.group', title && h('h4', title), h('div.group-body', ...kids));
export const note = (t) => h('p.hint', t);
// A SwiftUI Menu: items are {label, onclick, symbol, checked, disabled}, {section: 'Title'}, or '-' for a divider.
export function menu(ui, id, trigger, items, { up, left, cls } = {}) {
  const open = ui.local.menu === id, close = () => { ui.local.menu = null; ui.render(); };
  return h('div.popmenu', { class: cls },
    h('button', { class: `menu-trigger ${trigger.cls || 'tool'}`, title: trigger.title, 'aria-label': trigger.title, 'aria-expanded': String(open), onclick: (e) => { e.stopPropagation(); ui.local.menu = open ? null : id; ui.render(); } }, trigger.content),
    open && h('div.menu-scrim', { onclick: close }),
    open && h('div.menu-list', { class: [up && 'up', left && 'left'].filter(Boolean).join(' ') || false }, items.filter(Boolean).map((i) => i === '-' ? h('hr') : i.section ? h('div.menu-head', i.section)
      : h('button', { disabled: i.disabled, class: i.danger && 'danger', onclick: () => { close(); i.onclick?.(); } }, h('span.menu-mark', i.checked ? icon('checkmark', 12) : i.symbol ? icon(i.symbol, 13) : null), h('span', i.label)))));
}
// A SwiftUI DisclosureGroup whose open state survives re-renders.
export const disclosure = (ui, id, label, ...kids) => {
  const open = !!ui.local[id];
  return h('div.disclosure', h('button.plain.disclosure-head', { 'aria-expanded': String(open), onclick: () => { ui.local[id] = !open; ui.render(); } }, icon(open ? 'chevron.down' : 'chevron.right', 10), label), open && h('div.disclosure-body', ...kids));
};
