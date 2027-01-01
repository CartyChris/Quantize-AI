// Controls shared by the Weight Lab, Train, NVIDIA, Brain and overlay modules.
import { h } from './lib.js';
import { icon } from './icons.js';
import { button } from './components.js';

export const fmt = {
  bytes: (n = 0) => (n >= 1e9 ? (n / 1e9).toFixed(n >= 1e10 ? 1 : 2) + ' GB' : n >= 1e6 ? (n / 1e6).toFixed(0) + ' MB' : n >= 1e3 ? (n / 1e3).toFixed(0) + ' KB' : n + ' B'),
  params: (n = 0) => (n >= 1e9 ? (n / 1e9).toFixed(n >= 1e10 ? 0 : 1) + 'B' : n >= 1e6 ? (n / 1e6).toFixed(0) + 'M' : n >= 1e3 ? (n / 1e3).toFixed(0) + 'K' : String(n)),
  duration: (s) => (s < 1 ? (s * 1000).toFixed(0) + ' ms' : s < 60 ? s.toFixed(1) + 's' : s < 3600 ? `${Math.floor(s / 60)}m ${Math.floor(s % 60)}s` : `${Math.floor(s / 3600)}h ${Math.floor(s / 60) % 60}m`),
};
export const FORMATS = { gguf: 'GGUF', mlx: 'MLX', hf: 'Safetensors' };
export const ORIGINS = ['Quantize AI', 'LM Studio', 'Ollama', 'Hugging Face', 'Added'];
export const fidelity = (v) => (v >= 93 ? 'var(--green)' : v >= 82 ? 'rgb(51,179,209)' : v >= 65 ? 'var(--orange)' : 'var(--red)');

// A SwiftUI binding: show the change at once, then tell the server.
export function setter(state, api, ui) {
  return (path, value) => {
    const keys = path.split('.'), last = keys.pop();
    let o = state;
    for (const k of keys) o = o[k] ||= {};
    o[last] = value;
    api.set(path, value);
    ui.render();
  };
}
export function go(state, api, ui, section) { state.app = { ...state.app, section }; api.set('app.section', section); ui.render(); }
export function copy(api, text, message) { navigator.clipboard?.writeText(text).catch(() => {}); if (message) api.call('app.flash', { message }); }

export const label = (text, symbol, size = 14) => h('div.label', { style: { 'font-size': size + 'px' } }, icon(symbol, size + 2), text);
export const note = (text, cls = '') => h('p.note', { class: cls }, text);
export const warning = (text, size = 12.5) => h('div.warn-line.selectable', { style: { 'font-size': size + 'px' } }, icon('exclamationmark.triangle.fill', size + 1), h('span', text));
export const spinning = () => h('span.spinner');
export const link = (text, onclick, disabled) => h('button.linkish', { onclick, disabled }, text);
export const iconButton = (symbol, title, onclick, size = 14, disabled) => h('button.plain.quiet', { title, 'aria-label': title, onclick, disabled }, icon(symbol, size));

export const segmented = (options, value, onPick, { disabled, width } = {}) =>
  h('div.segmented.even', { style: width ? { width: width + 'px' } : false, role: 'radiogroup' },
    options.map(([v, t]) => h('button', { class: v === value && 'on', disabled, role: 'radio', 'aria-checked': String(v === value), onclick: () => onPick(v) }, t)));

export const select = (options, value, onPick, { disabled, title, width } = {}) =>
  h('select', { disabled, title, style: width ? { width: width + 'px' } : false, onchange: (e) => onPick(options[e.target.selectedIndex][0]) },
    options.map(([v, t]) => h('option', { value: String(v), selected: v === value }, t)));

export function stepper(text, value, onSet, { min, max, step = 1, disabled } = {}) {
  const move = (d) => onSet(Math.round(Math.min(max, Math.max(min, value + d)) * 1000) / 1000);
  return h('div.stepper', h('span', text), h('span.arrows',
    h('button', { disabled: disabled || value >= max, 'aria-label': `More: ${text}`, onclick: () => move(step) }, icon('chevron.up', 9)),
    h('button', { disabled: disabled || value <= min, 'aria-label': `Less: ${text}`, onclick: () => move(-step) }, icon('chevron.down', 9))));
}

export const toggle = (text, on, onSet, { disabled, checkbox } = {}) =>
  h(checkbox ? 'label.check' : 'label.switch', h('input', { type: 'checkbox', role: checkbox ? false : 'switch', checked: !!on, disabled, onchange: (e) => onSet(e.target.checked) }), h('span', text));

export function field(value, onSet, { placeholder, width, mono, disabled, title, number, onEnter, cls, key } = {}) {
  return h('input.tf', {
    type: 'text', class: [mono && 'mono', cls].filter(Boolean).join(' ') || false, placeholder, title, disabled, 'data-key': key, 'aria-label': title || placeholder || key,
    value: value === undefined || value === null ? '' : String(value), style: width ? { width: width + 'px', flex: 'none' } : false, spellcheck: 'false',
    [number ? 'onchange' : 'oninput']: (e) => { if (!number) return onSet(e.target.value); const n = Number(e.target.value.replace(/,/g, '')); if (Number.isFinite(n)) onSet(n); },
    onkeydown: onEnter ? (e) => { if (e.key === 'Enter') onEnter(); } : undefined,
  });
}

export const area = (value, onSet, { placeholder, rows = 2, onEnter, mono, cls, key } = {}) =>
  h('textarea.ta', { rows, placeholder, class: [mono && 'mono', cls].filter(Boolean).join(' ') || false, 'data-key': key, 'aria-label': placeholder || key, value: value || '',
    oninput: (e) => onSet(e.target.value), onkeydown: onEnter ? (e) => { if (e.key === 'Enter' && !e.shiftKey) { e.preventDefault(); onEnter(); } } : undefined });

// A borderless menu button: a native <select> lies invisibly over the label. items: [{title, pick, group?}]
export function menu(text, symbol, items, { disabled, title, cls } = {}) {
  const groups = [];
  for (const it of items) { if (!groups.length || groups.at(-1).name !== it.group) groups.push({ name: it.group, items: [] }); groups.at(-1).items.push(it); }
  const option = (it) => h('option', it.title);
  return h('span.menu', { class: [cls, disabled && 'off'].filter(Boolean).join(' ') || false, title }, symbol && icon(symbol, 14), text && h('span', text), icon('chevron.down', 10),
    h('select', { disabled, 'aria-label': title || text, onchange: (e) => { const it = items[e.target.selectedIndex - 1]; e.target.selectedIndex = 0; it?.pick(); } },
      h('option', { selected: true }, ''), groups.map((g) => (g.name ? h('optgroup', { label: g.name }, g.items.map(option)) : g.items.map(option)))));
}

export async function pickModel(api) { return api.pick({ kind: 'model', title: 'Choose a model' }); }
export function modelMenu(state, api, text, symbol, onPick, { filter = () => true, disabled, cls } = {}) {
  const library = state.app?.library ?? [];
  const items = ORIGINS.flatMap((origin) => library.filter((m) => m.origin === origin && filter(m))
    .map((m) => ({ group: origin, title: `${m.name}  ·  ${FORMATS[m.format] || m.format}  ·  ${fmt.bytes(m.sizeBytes)}`, pick: () => onPick(m.url) })));
  items.push({ group: ' ', title: 'Choose from Disk…', pick: async () => { const u = await pickModel(api); if (u) onPick(u); } });
  return menu(text, symbol, items, { disabled, cls });
}
export const softButton = (text, symbol, onclick, opts = {}) => button(text, { symbol, onclick, ...opts });
export const chevron = () => icon('chevron.right', 10);
export const doneIcon = () => icon('checkmark.circle.fill', 13);

// EmptyPane with its buttons inside the card, as on the Mac.
export const emptyCard = (title, symbol, text, ...actions) =>
  h('div.empty', h('div.empty-card', h('div.empty-mark', icon(symbol, 34)), h('h2', title), h('p', text), actions.length ? h('div.row', ...actions) : null));
export const teacherTitles = (app = {}) => {
  const chosen = (app.providers || []).filter((p) => (app.teacherKinds || []).includes(p.kind) && app.providerHealth?.[p.kind] !== false).map((p) => p.title);
  return chosen.length ? chosen : app.aiStatus?.ok && app.activeKindTitle ? [app.activeKindTitle] : [];
};
