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
const FIT = { comfortable: ['Fits comfortably', 'checkmark', 'green'], tight: ['Tight fit', 'exclamationmark', 'orange'], tooBig: ['Too big', 'xmark', 'red'] };
export const fitChip = (fit, title) => { const [t, s, c] = FIT[fit] || ['Unknown', 'questionmark', 'gray']; return chip(title || t, s, c); };
export const button = (label, { kind = 'soft', symbol, tint, disabled, onclick, title } = {}) =>
  h('button.btn', { class: `${kind}${tint ? ' ' + tint : ''}`, disabled, onclick, title, 'aria-label': label || title }, symbol && icon(symbol, kind === 'primary' ? 15 : 13), label);
export const emptyPane = (title, symbol, text, ...actions) =>
  h('div.empty', h('div.empty-card', h('div.empty-mark', icon(symbol, 34)), h('h2', title), h('p', text)), actions.length ? h('div.row', ...actions) : null);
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
