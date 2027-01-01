// The web twin of BrainView and KnowledgePane (TrainView.swift).
import { h } from '../lib.js';
import { icon } from '../icons.js';
import { chip, button, markdown } from '../components.js';
import * as k from '../studio-kit.js';
import { runHistory } from './train.js';

export const title = 'Brain';
export const subtitle = (state) => {
  const t = state.train || {}, sets = t.datasets || [];
  return `${sets.length} dataset${sets.length === 1 ? '' : 's'} · ${sets.reduce((s, d) => s + d.trainCount + d.evalCount, 0)} traces · ${(t.runs || []).length} runs`;
};
export const toolbar = (state, api) => [
  h('button.tool', { title: 'The Brain is plain files you can back up or share', 'aria-label': 'Open Brain Folder', disabled: !state.app?.brainRoot, onclick: () => api.call('app.reveal', { path: state.app.brainRoot }) }, icon('folder', 18)),
  h('button.tool', { title: 'Refresh', 'aria-label': 'Refresh', onclick: () => api.call('train.refresh') }, icon('arrow.clockwise', 18)),
];

export function render(state, api, ui) {
  if (!document.querySelector('[data-key="brain-page"]')) { api.call('train.refresh'); ui.local.files = null; ui.local.hits = []; }
  const tab = ui.local.tab || 'traces', runs = state.train?.runs || [];
  const body = tab === 'evals'
    ? h('div.scroll', runs.length ? h('div.page.studio', runHistory(state, api, ui))
      : k.emptyCard('No evaluations yet', 'chart.bar.doc.horizontal', 'Every training and coaching run stores its held-out answers and the teacher’s grades here.', button('Open Train', { tint: 'accent', onclick: () => k.go(state, api, ui, 'train') })))
    : tab === 'knowledge' ? knowledge(state, api, ui) : tab === 'notes' ? notes(state, api, ui) : traces(state, api, ui);
  return h('div.brain', { 'data-key': 'brain-page' },
    h('div.brain-tabs', k.segmented([['traces', 'Golden traces'], ['evals', 'Evaluations'], ['knowledge', 'Knowledge'], ['notes', 'Notes the AI reads']], tab, (v) => { ui.local.tab = v; ui.render(); })),
    h('div.brain-body', { 'data-key': tab }, body));
}

function traces(state, api, ui) {
  const t = state.train || {}, sets = t.datasets || [], set = k.setter(state, api, ui), filter = ui.local.filter || 'all';
  const d = sets.find((x) => x.id === t.selectedDataset);
  const shown = (t.traces || []).filter((x) => filter === 'all' || (filter === 'user' ? x.source?.startsWith('user') : x.split === filter));
  return [
    h('div.side-list', h('h4', 'Datasets'),
      sets.map((x) => h('div.side-row', { class: x.id === t.selectedDataset && 'on' },
        h('button', { onclick: () => { set('train.selectedDataset', x.id); api.call('train.refresh'); } },
          h('div.ellipsis', { style: { 'font-size': '12.5px', 'font-weight': '500' } }, x.name),
          h('div.secondary.ellipsis', { style: { 'font-size': '10.5px' } }, `${x.trainCount} train · ${x.evalCount} held out${x.teacher ? ` · ${x.teacher}` : ''}`)),
        k.iconButton('trash', 'Move to Trash', () => { api.call('app.deleteDataset', { id: x.id }); set('train.selectedDataset', null); api.call('train.refresh'); }, 12)))),
    h('div.scroll',
      h('div.stack', { style: { padding: '18px', gap: '8px' } },
        d && h('div.row', { style: { 'padding-bottom': '6px', 'flex-wrap': 'nowrap' } },
          h('div.col.grow', { style: { gap: '3px' } }, h('div', d.goal), h('div.row', { style: { gap: '5px' } }, (d.skills || []).slice(0, 8).map((s) => chip(s, null, 'accent')))),
          k.segmented([['all', 'All'], ['train', 'Train'], ['eval', 'Held out'], ['user', 'Mine']], filter, (v) => { ui.local.filter = v; ui.render(); }, { width: 250 })),
        shown.map((x) => traceRow(api, ui, t, x))),
      !shown.length && k.emptyCard(!sets.length ? 'The Brain is empty' : 'Nothing here yet', 'brain.head.profile',
        'Golden traces are task-and-ideal-answer pairs. Create lessons in Train, or import your own JSONL, documents or code.',
        ...(!sets.length ? [button('Create Lessons in Train', { tint: 'accent', onclick: () => k.go(state, api, ui, 'train') })] : []))),
  ];
}

function traceRow(api, ui, t, x) {
  const open = ui.local.openTrace === x.id;
  return h('div.row-card', { 'data-key': x.id, onclick: (e) => { if (e.target.closest('button,a') || String(getSelection())) return; ui.local.openTrace = open ? null : x.id; ui.render(); } },
    h('div.row', { style: { gap: '6px' } },
      chip(x.split === 'train' ? 'Train' : 'Held out', null, x.split === 'train' ? 'accent' : 'orange'), chip(x.skill),
      x.test && chip('Runnable check', 'checkmark.shield', 'green'),
      x.source?.startsWith('user') && chip(x.source.slice(5), 'person.fill', 'green'),
      h('span.grow'),
      k.iconButton('trash', 'Remove this trace', () => { api.call('app.removeTrace', { traceID: x.id }); api.call('train.refresh'); }, 13)),
    h('div.selectable', { class: !open && 'clamp2', style: { 'font-size': '12.5px', 'font-weight': '500' } }, x.prompt),
    open ? [markdown(x.answer || '', api), x.test && h('pre.well.mono.secondary.pre.selectable', { style: { 'font-size': '11px' } }, x.test), x.rubric && h('div.icon-line.note.tiny', icon('checklist', 11), h('span', x.rubric))]
      : h('div.note.clamp2', x.answer));
}

function knowledge(state, api, ui) {
  const local = ui.local;
  const refresh = async () => { local.files = (await api.call('app.knowledgeFiles')) || []; local.hits = []; ui.render(); };
  if (!local.files) { local.files = []; refresh(); }
  const files = local.files ?? [], hits = local.hits || [];
  const add = async () => { const got = await api.pick({ kind: 'file', multiple: true, title: 'Add Files…' }); if (got) { await api.call('app.knowledgeAdd', { urls: [].concat(got) }); refresh(); } };
  const search = async () => { local.hits = (await api.call('app.knowledgeSearch', { query: local.query || '' })) || []; ui.render(); };
    return h('div.pane-page',
    h('p.secondary', { style: { 'font-size': '12.5px' } }, 'Files here can be searched by every model. Turn on “Use My Knowledge Files” in Chat and the most relevant passages are added to your message — all on this PC, with nothing uploaded unless you send it to a cloud AI yourself.'),
    h('div.row', button('Add Files…', { symbol: 'plus', tint: 'accent', onclick: add }),
      k.toggle('Use in Chat', state.chat?.useKnowledge, (v) => k.setter(state, api, ui)('chat.useKnowledge', v)),
      h('span.grow'),
      k.field(local.query, (v) => { local.query = v; }, { placeholder: 'Try a search', width: 240, onEnter: search, key: 'query' })),
    h('div.stack', { style: { flex: '1', overflow: 'auto', gap: '8px' } },
      hits.map((x) => h('div.well.stack.tight', h('div', chip(x.source, 'doc.text', 'accent')), h('div.note', String(x.text).slice(0, 420)))),
      files.map((f) => h('div.well.row', { style: { 'flex-wrap': 'nowrap' } }, h('span', { style: { color: 'var(--accent)' } }, icon('doc.text', 14)),
        h('span.ellipsis.grow', { style: { 'font-size': '12.5px' } }, f.split(/[\\/]/).pop()),
        k.iconButton('trash', 'Remove', async () => { await api.call('app.knowledgeRemove', { path: f }); refresh(); }, 13)))),
    !files.length && !hits.length && k.emptyCard('No knowledge files yet', 'books.vertical', 'Add notes, documentation, PDFs or source code. You can also drop files anywhere here.', button('Add Files…', { tint: 'accent', onclick: add })));
}

function notes(state, api, ui) {
  const set = k.setter(state, api, ui);
  return h('div.pane-page', { style: { gap: '10px', 'max-width': '900px' } },
    h('p.secondary', { style: { 'font-size': '12.5px' } }, 'Everything written here is sent along with every AI request in this app, next to your machine profile. Runs add their own lessons automatically; edit or add anything you want your AI to remember.'),
    k.area(state.train?.notes, (v) => set('train.notes', v), { mono: true, key: 'notes' }),
    h('div.row', k.toggle('Share these notes with the AI', state.app?.shareBrainNotes, (v) => set('app.shareBrainNotes', v), { checkbox: true }), h('span.grow'),
      button('Save', { kind: 'primary', symbol: 'checkmark', onclick: () => { api.call('train.saveNotes'); api.call('app.flash', { message: 'Notes saved' }); } })));
}
