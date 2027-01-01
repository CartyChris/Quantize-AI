// The web twin of LibraryView and ModelCard (HarnessViews.swift).
import { h } from '../lib.js';
import { icon } from '../icons.js';
import { chip, fitChip, button, sectionTitle, formatIcon, emptyPane, bytes, FORMATS, ORIGINS, fitFor, budget, tool, segmented, menu } from '../components.js';

export const title = 'Library';
export const subtitle = (s) => { const l = s.app?.library || []; return `${l.length} models · ${bytes(l.reduce((t, m) => t + m.sizeBytes, 0))}`; };

async function add(state, api) {
  const path = await api.pick({ kind: 'model', title: 'Choose a GGUF file, or a folder containing an MLX or Hugging Face model' });
  if (!path) return;
  api.call('app.addExtraPath', { path });
}

export const toolbar = (state, api, ui) => [
  segmented([['', 'All'], ['gguf', 'GGUF'], ['mlx', 'MLX']], ui.local.filter || '', (v) => { ui.local.filter = v; ui.render(); }),
  tool('plus', 'Add a model from disk', () => add(state, api)),
  tool('arrow.clockwise', 'Rescan', () => api.call('app.refreshLibrary')),
  h('input.search', { type: 'search', placeholder: 'Search models', 'aria-label': 'Search models', oninput: (e) => { ui.local.search = e.target.value; ui.render(); }, value: ui.local.search || '' }),
];

export const render = (state, api, ui) => {
  const app = state.app || {}, library = app.library || [];
  const q = (ui.local.search || '').toLowerCase(), f = ui.local.filter;
  const models = library.filter((m) => (!f || m.format === f) && (!q || [m.name, m.group, m.quant].some((x) => (x || '').toLowerCase().includes(q))));
  if (!library.length) return emptyPane(app.libraryLoading ? 'Looking for models…' : 'No models yet', 'books.vertical', 'Models you quantize appear here, along with models found in LM Studio, Ollama and the Hugging Face cache.',
    button('Add a Model…', { tint: 'accent', onclick: () => add(state, api) }), button('Find One in Discover', { onclick: () => api.set('app.section', 'discover') }));
  if (!models.length) return emptyPane('No matches', 'magnifyingglass', 'No model matches that search and format.',
    button('Clear', { tint: 'accent', onclick: () => { ui.local.search = ''; ui.local.filter = ''; document.querySelector('input.search').value = ''; ui.render(); } }));
  return h('div.lib', ORIGINS.map((origin) => {
    const group = models.filter((m) => m.origin === origin);
    return group.length ? h('div.col', { style: { gap: '10px' } },
      h('div.row', sectionTitle(origin), h('b.small.tertiary', String(group.length)), h('span.small.tertiary', `· ${bytes(group.reduce((t, m) => t + m.sizeBytes, 0))}`)),
      h('div.lib-grid', group.map((m) => modelCard(state, api, ui, m)))) : null;
  }));
};

function modelCard(state, api, ui, m) {
  const app = state.app || {}, id = m.id, picked = (state.compare?.selected || []).includes(id);
  const owned = m.origin === 'Quantize AI' || m.origin === 'Added';
  const items = [
    { label: picked ? 'Remove from Compare' : 'Add to Compare', onclick: () => api.call('compare.toggle', { id }) },
    { label: 'Show in File Manager', onclick: () => api.call('app.reveal', { path: m.url }) },
    { label: 'Copy Path', onclick: () => navigator.clipboard.writeText(m.url) }, '-',
    m.format === 'gguf' && m.origin !== 'Ollama' && { label: 'Add to Ollama', onclick: () => api.call('app.addToOllama', { url: m.url, name: m.name }) },
    m.origin !== 'LM Studio' && { label: 'Add to LM Studio', onclick: () => api.call('app.linkIntoLMStudio', { url: m.url, name: m.group || m.name }) },
    owned && '-', owned && { label: 'Move to Trash', danger: true, onclick: () => api.call('app.trashModel', { id }) },
  ];
  return h('div.model-card', { class: picked && 'picked' },
    h('div.row', { style: { 'flex-wrap': 'nowrap', gap: '12px' } }, formatIcon(m.format, 40),
      h('div.col.grow', { style: { gap: '2px' } }, h('b.ellipsis', { title: m.url, style: { 'font-size': '13.5px' } }, m.name), h('div.small.secondary.ellipsis', m.group || '')),
      h('b.rounded', { style: { 'font-size': '14px' } }, bytes(m.sizeBytes))),
    h('div.row', chip(FORMATS[m.format] || m.format, null, 'accent'), m.quant && chip(m.quant, 'dial.medium'), fitChip(fitFor(m.sizeBytes * 1.08 + 6e8, budget(state)))),
    h('div.row',
      button('Quantize', { symbol: 'square.stack.3d.down.forward', tint: 'accent', disabled: state.quantize?.isRunning, onclick: () => api.call('quantize.attach', { url: m.url }) }),
      button('Lab', { symbol: 'cube.transparent', title: 'See and edit the weights', onclick: () => api.call('lab.open', { url: m.url }) }),
      (m.format !== 'hf' || app.mlx) && button('Chat', { symbol: 'bubble.left.fill', onclick: () => { api.set('app.section', 'chat'); api.call('chat.load', { id }); } }),
      h('div.grow'),
      menu(ui, `card:${id}`, { title: 'More', content: icon('ellipsis.circle', 17) }, items, { up: true })));
}
