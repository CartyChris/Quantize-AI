// The web twin of DiscoverView (Studio.swift).
import { h } from '../lib.js';
import { icon } from '../icons.js';
import { chip, fitChip, button, formatIcon, progress, emptyPane, bytes, fitFor, budget, spinner, segmented } from '../components.js';

export const title = 'Discover';
export const subtitle = () => 'Open models on Hugging Face';
const compact = new Intl.NumberFormat('en', { notation: 'compact', maximumFractionDigits: 1 });
const nameOf = (m) => m.name || m.id.split('/').pop();
const authorOf = (m) => m.author || m.id.split('/')[0];

export const render = (state, api, ui) => {
  const d = state.discover || {}, format = d.format || 'gguf';
  if (state.discover && !ui.local.searched && !d.results?.length && !d.loading) { ui.local.searched = true; api.call('discover.search'); }
  return h('div.split',
    h('div.pane.discover-list',
      h('div.hub-search', h('span.secondary', icon('magnifyingglass', 15)),
        h('input', { type: 'text', placeholder: 'Search Hugging Face models', 'aria-label': 'Search Hugging Face models', oninput: (e) => api.set('discover.query', e.target.value), onkeydown: (e) => { if (e.key === 'Enter') api.call('discover.search'); }, value: d.query || '' }),
        d.loading && spinner(),
        segmented([['gguf', 'GGUF'], ['mlx', 'MLX'], ['safetensors', 'Safetensors']], format, (v) => { if (v !== format) api.set('discover.format', v); })),
      d.error && h('div.line.warn-text', { style: { padding: '0 16px 8px' } }, icon('wifi.exclamationmark', 13), d.error),
      h('div.hub-rows', (d.jobs || []).map((j) => job(d, api, j)), (d.results || []).map((m) => {
        const on = d.selected?.id === m.id;
        const stat = (s, n) => h('span.stat', icon(s, 12), compact.format(n || 0));
        return h('button.hub-row', { class: on && 'on', onclick: () => api.call('discover.open', { id: m.id }) },
          formatIcon(format === 'gguf' ? 'gguf' : format === 'mlx' ? 'mlx' : 'hf', 34),
          h('div.col.grow', { style: { gap: '2px' } }, h('b.ellipsis', nameOf(m)), h('div.small.secondary', authorOf(m))),
          m.gated && chip('Gated', 'lock.fill', 'orange'), stat('arrow.down.circle', m.downloads), stat('heart', m.likes));
      }))),
    h('div.discover-detail', { class: d.selected && 'on' }, detail(state, api, d, format)));
};

function job(d, api, j) {
  return h('div.hub-row.job', h('div.col.grow', { style: { gap: '4px' } }, h('b.ellipsis', j.label),
    j.error ? h('div.small.warn-text', j.error) : j.finished ? h('div.small.good-text', 'In your library') : [progress(j.done / Math.max(1, j.total)), h('div.small.secondary', `${bytes(j.done)} of ${bytes(j.total)}`)]),
  j.finished ? button('Show', { onclick: () => api.call('app.reveal', { path: j.dir }) })
    : !j.error ? h('button.plain', { title: 'Stop', 'aria-label': 'Stop', onclick: () => api.call('discover.cancel', { id: j.id }) }, icon('xmark.circle.fill', 15))
    : h('button.plain', { title: 'Remove', 'aria-label': 'Remove', onclick: () => api.call('discover.removeJob', { id: j.id }) }, icon('trash', 14)));
}

function detail(state, api, d, format) {
  const m = d.selected, app = state.app || {};
  if (!m) return emptyPane('Pick a model', 'sparkle.magnifyingglass', 'See its files, how each one fits your machine, and download it into your library.');
  const files = d.files || [];
  const row = (name, group) => {
    const size = group.reduce((t, f) => t + f.size, 0);
    const busy = (d.jobs || []).some((j) => j.repo === m.id && !j.finished && !j.error);
    return h('div.file-row', h('div.col.grow', { style: { gap: '3px' } }, h('b.ellipsis', { title: name }, name.split('/').pop()),
      h('div.row', h('span.small.secondary', bytes(size)), fitChip(fitFor(size * 1.08 + 6e8, budget(state))))),
    button('Get', { symbol: 'arrow.down.circle.fill', tint: 'accent', disabled: busy || !group.length, onclick: () => api.call('discover.start', { repo: m.id, files: group.map((f) => f.path) }) }));
  };
  let list;
  if (d.filesLoading) list = spinner();
  else if (format === 'gguf') {
    // Split GGUF files are one choice.
    const groups = {};
    for (const f of files) { const p = f.path.toLowerCase(); if (p.endsWith('.gguf') && !p.includes('mmproj')) (groups[f.path.replace(/-\d{5}-of-\d{5}\.gguf$/, '.gguf')] ||= []).push(f); }
    list = Object.entries(groups).sort((a, b) => a[1].reduce((t, f) => t + f.size, 0) - b[1].reduce((t, f) => t + f.size, 0)).map(([n, g]) => row(n, g));
  } else {
    // HuggingFaceHub.weightFiles
    const w = files.filter((f) => (d.weightFiles || []).includes(f.path));
    list = row(`Whole model (${w.length} files)`, w);
  }
  const url = `https://huggingface.co/${m.id}`;
  return h('div.col', { style: { padding: '18px', gap: '14px' } }, h('h2.selectable', { style: { 'font-size': '19px' } }, nameOf(m)),
    h('div.row', chip(authorOf(m), 'person.fill'), m.gated && chip('Gated', 'lock.fill', 'orange')),
    h('a.brand-icon', { href: '#', title: url, onclick: (e) => { e.preventDefault(); api.call('app.openURL', { url }); } }, 'View on Hugging Face'),
    app.freeBytes != null && h('div.small.secondary', `Free on this PC: ${bytes(app.freeBytes)}`), h('hr.rule'), list);
}
