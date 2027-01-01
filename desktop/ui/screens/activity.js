// The web twin of ActivityView, TracesView and ActivityLogView (HarnessViews.swift).
import { h } from '../lib.js';
import { icon } from '../icons.js';
import { button, emptyPane, segmented, select, tool } from '../components.js';

export const title = 'Activity';
const tabOf = (ui) => (ui.local.tab ??= localStorage.getItem('activity.tab') || 'log');
const following = (ui) => (ui.local.follow ??= localStorage.getItem('activity.follow') !== 'false');
const shown = (state, ui) => { const s = (ui.local.search || '').toLowerCase(), k = ui.local.kind; return (state.app?.console || []).filter((l) => (!k || l.kind === k) && (!s || l.text.toLowerCase().includes(s))); };
export const subtitle = (state) => `${(state.app?.console || []).length} line${state.app?.console?.length === 1 ? '' : 's'}`;
const stamp = (t) => { const d = new Date(t); return d.toDateString() === new Date().toDateString() ? d.toLocaleTimeString() : d.toLocaleString([], { month: 'short', day: 'numeric', hour: '2-digit', minute: '2-digit' }); };
const text = (lines) => lines.map((l) => `${stamp(l.time)}  ${l.text}`).join('\n');
async function save(api, name, method, extra) { const url = await api.pick({ kind: 'save', title: name }); if (url) api.call(method, { url, ...extra }); }
// Spans are not part of the state, so the tab asks for them, every two seconds like the Mac's TimelineView.
function poll(api, ui) {
  if (ui.local.polling) return;
  ui.local.polling = true;
  api.call('app.traces').then((r) => { const next = JSON.stringify(r || []); if (next !== ui.local.json) { ui.local.json = next; ui.local.traces = r || []; ui.render(); } setTimeout(() => { ui.local.polling = false; if (ui.local.tab === 'traces') ui.render(); }, 2000); });
}

export const toolbar = (state, api, ui) => {
  if (tabOf(ui) === 'traces') return [
    tool('square.and.arrow.down', 'Save all spans as JSON', () => save(api, 'quantize-ai-traces.json', 'app.exportTraces')),
    tool('trash', 'Clear Traces', () => api.call('app.clearTraces'))];
  const lines = shown(state, ui);
  return [
    select(ui.local.kind || '', [['', 'Everything'], ['info', 'Notes'], ['command', 'Commands'], ['ai', 'AI'], ['error', 'Errors']], (v) => { ui.local.kind = v; ui.render(); }, { label: 'Show' }),
    tool('arrow.down.to.line', 'Keep the newest line in view', () => { ui.local.follow = !following(ui); localStorage.setItem('activity.follow', ui.local.follow); ui.render(); }, { on: following(ui) }),
    tool('doc.on.doc', 'Copy the lines shown', () => { navigator.clipboard.writeText(text(lines)); api.call('app.flash', { message: 'Log copied' }); }, { disabled: !lines.length }),
    tool('square.and.arrow.down', 'Save the lines shown as a text file', () => save(api, 'quantize-ai-log.txt', 'app.saveConsole', { ids: lines.map((l) => l.id) }), { disabled: !lines.length }),
    tool('trash', 'Clear the log', () => api.call('app.clearConsole'), { disabled: !state.app?.console?.length }),
    h('input.search', { type: 'search', placeholder: 'Search the log', 'aria-label': 'Search the log', oninput: (e) => { ui.local.search = e.target.value; ui.render(); }, value: ui.local.search || '' })];
};

export const render = (state, api, ui) => {
  const tab = tabOf(ui);
  return h('div.activity', segmented([['log', 'Log'], ['traces', 'Traces']], tab, (v) => { ui.local.tab = v; localStorage.setItem('activity.tab', v); ui.render(); }),
    tab === 'traces' ? traces(api, ui) : log(state, api, ui));
};

function log(state, api, ui) {
  const all = state.app?.console || [], lines = shown(state, ui);
  if (following(ui) && lines.length && lines.at(-1).id !== ui.local.last) {
    ui.local.last = lines.at(-1).id;
    requestAnimationFrame(() => requestAnimationFrame(() => { const el = document.querySelector('.activity-body'); if (el) el.scrollTop = el.scrollHeight; }));
  }
  const body = !all.length ? emptyPane('Nothing yet', 'waveform.path.ecg', 'Every command Quantize AI runs, and every note from your AI, is logged here.',
    button('Quantize a Model', { tint: 'accent', onclick: () => api.set('app.section', 'quantize') }), button('Ask AI…', { onclick: () => api.set('agent.showBar', true) }))
    : !lines.length ? emptyPane('No matches', 'magnifyingglass', 'No logged line matches that search and filter.',
      button('Show Everything', { tint: 'accent', onclick: () => { ui.local.search = ''; ui.local.kind = ''; const s = document.querySelector('input.search'); if (s) s.value = ''; ui.render(); } }))
    : h('div.log', lines.map((l) => h('div', { 'data-key': l.id }, h('time', stamp(l.time)), h('span', { class: l.kind }, l.text))));
  return h('div.activity-body', { 'data-key': 'log' }, body);
}

function traces(api, ui) {
  poll(api, ui);
  const roots = ui.local.traces || [], open = (ui.local.open ||= new Set());
  if (!roots.length) return h('div.activity-body', { 'data-key': 'traces' }, emptyPane('No traces yet', 'point.3.connected.trianglepath.dotted', 'Every AI request, local-model call and tool call made while the app runs appears here as a tree.'));
  const rows = (n, depth) => {
    const s = n.span, is = open.has(s.id);
    return h('div.col', { style: { gap: '3px' } },
      h('button', { style: { 'padding-left': `${depth * 16}px` }, 'aria-expanded': String(is), onclick: () => { is ? open.delete(s.id) : open.add(s.id); ui.render(); } },
        h('span', { class: s.error ? 'bad-text' : 'brand-icon' }, icon(s.kind === 'run' ? 'flag.checkered' : s.kind === 'tool' ? 'wrench.and.screwdriver' : 'sparkles', 11)),
        h('span.ellipsis.grow', { style: { 'font-size': '12px', 'font-weight': depth ? 400 : 600 } }, s.name), s.error && h('span.bad-text.ellipsis', s.error),
        h('span.secondary', s.ms == null ? 'running…' : s.ms >= 1000 ? `${(s.ms / 1000).toFixed(1)}s` : `${s.ms} ms`), h('span.tertiary', `${(s.inChars || 0).toLocaleString()} → ${(s.outChars || 0).toLocaleString()} chars`)),
      is && h('div', { style: { 'padding-left': `${depth * 16 + 20}px` } }, s.input && h('pre.secondary', `IN  ${s.input.slice(-1200)}`), s.output && h('pre', `OUT ${s.output.slice(0, 1500)}`)),
      (n.children || []).map((c) => rows(c, depth + 1)));
  };
  return h('div.activity-body', { 'data-key': 'traces' }, h('div.col', { style: { padding: '18px', gap: '10px' } }, roots.map((r) => h('div.trace',
    (r.flags || []).map((f) => h('div.line', { class: f.severity === 'high' ? 'bad-text' : 'warn-text' }, icon(f.severity === 'high' ? 'exclamationmark.triangle.fill' : 'exclamationmark.circle', 12), f.message)), rows(r, 0)))));
}
