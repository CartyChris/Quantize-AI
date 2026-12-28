// The web twin of ChatView, MessageRow and ChatSettings (HarnessViews.swift).
import { h } from '../lib.js';
import { icon } from '../icons.js';
import { chip, button, formatIcon, markdown, bytes, ORIGINS, spinner, tool, menu, disclosure, select, toggle, slider, stepper, field, group, note } from '../components.js';

export const title = 'Chat';
export const heading = (s) => s.chat?.model?.name || 'Chat';
const statusOf = (c) => (typeof c.status === 'string' ? c.status : c.status ? Object.keys(c.status)[0] : 'idle');
const failureOf = (c) => c.statusError || c.status?.failed?._0 || c.status?.failed || '';
export const subtitle = (s) => {
  const c = s.chat || {};
  return { loading: 'Loading into memory…', ready: `Ready · loaded in ${(c.loadSeconds || 0).toFixed(1)}s · ${c.apiBase || ''}`, failed: 'Could not load' }[statusOf(c)] || (c.model ? 'Not loaded' : 'Run any GGUF or MLX model locally');
};

const runnable = (app) => (app.library || []).filter((m) => m.format !== 'hf' || app.mlx);
const load = (api, path) => api.call('chat.load', { path });
async function fromDisk(api) { const p = await api.pick({ kind: 'model', title: 'Choose a GGUF file, or a folder containing an MLX or Hugging Face model' }); if (p) load(api, p); }
const ago = (d) => { const s = (Date.now() - Date.parse(d)) / 1000; const [v, u] = s < 3600 ? [s / 60, 'minute'] : s < 86400 ? [s / 3600, 'hour'] : [s / 86400, 'day']; return Number.isFinite(v) ? new Intl.RelativeTimeFormat('en', { numeric: 'auto' }).format(-Math.round(v), u) : ''; };

export const toolbar = (state, api, ui) => {
  const c = state.chat || {}, app = state.app || {}, history = c.history || [], messages = c.messages || [];
  const current = history.find((x) => x.id === c.conversationID);
  const past = history.length ? history.slice(0, 40).map((x) => ({ label: `${x.title}  ·  ${ago(x.updated)}`, onclick: () => api.call('chat.open', { id: x.id }) })) : [{ label: 'No saved chats yet', disabled: true }];
  if (messages.length && current) past.push('-', { label: 'Delete This Chat', danger: true, onclick: () => api.call('chat.delete', { id: current.id }) });
  const models = ORIGINS.flatMap((o) => { const g = runnable(app).filter((m) => m.origin === o); return g.length ? [{ section: o }, ...g.map((m) => ({ label: `${m.name}  ·  ${bytes(m.sizeBytes)}`, onclick: () => load(api, m.url) }))] : []; });
  models.push('-', { label: 'Choose from Disk…', onclick: () => fromDisk(api) });
  const drop = (symbol) => [icon(symbol, 17), icon('chevron.down', 10)];
  return [menu(ui, 'history', { title: 'Saved chats', content: drop('clock.arrow.circlepath') }, past),
    menu(ui, 'models', { title: c.model ? 'Switch Model' : 'Load Model', content: drop('shippingbox') }, models),
    c.model && tool('square.and.pencil', 'Clear the conversation', () => api.call('chat.clear')),
    c.model && tool('slider.horizontal.3', 'Parameters', () => { ui.local.params = !ui.local.params; ui.render(); }, { on: ui.local.params }),
    c.model && tool('eject', 'Unload the model and free memory', () => api.call('chat.eject'))].filter(Boolean);
};

export const render = (state, api, ui) => {
  const c = state.chat || {}, messages = c.messages || [], status = statusOf(c);
  const body = !c.model && !messages.length ? picker(state, api) : !messages.length ? empty(state, api)
    : h('div.chat-scroll', { 'data-key': 'messages' }, h('div.chat-col', messages.map((m, i) => row(state, api, ui, m, i === messages.length - 1))));
  return h('div.chat', { ondragover: (e) => e.preventDefault(), ondrop: (e) => { e.preventDefault(); e.stopPropagation(); const urls = [...(e.dataTransfer?.files || [])].map((f) => api.pathFor(f)).filter(Boolean); if (urls.length) api.call('chat.attach', { urls }); } },
    h('div.chat-main', body, c.model && composer(c, status, api, ui), ui.local.params && c.model && settingsPanel(state, api, ui)),
    c.previewHTML && preview(c.previewHTML, api));
};

function preview(html, api) {
  const b = (symbol, title, onclick) => h('button.plain', { title, 'aria-label': title, onclick }, icon(symbol, 14));
  return h('div.preview', h('div.row', { style: { padding: '9px 12px', gap: '10px' } }, h('div.line.grow', icon('play.rectangle.fill', 13), h('b', 'Preview')),
    b('doc.on.doc', 'Copy the HTML', () => { navigator.clipboard.writeText(html); api.call('app.flash', { message: 'HTML copied' }); }),
    b('square.and.arrow.down', 'Save as a file', async () => { const url = await api.pick({ kind: 'save', title: 'app.html' }); if (url) api.call('chat.savePreview', { url }); }), b('xmark', 'Close preview', () => api.set('chat.previewHTML', null))),
  h('iframe', { sandbox: 'allow-scripts', title: 'Preview', srcdoc: html }));
}

function picker(state, api) {
  const app = state.app || {}, list = runnable(app);
  return h('div.chat-center', h('div.readable', h('span.brand-icon', icon('bubble.left.and.bubble.right.fill', 56)), h('h1', 'Chat with any local model'),
    h('p.secondary', { style: { 'max-width': '520px', 'font-size': '14px' } }, 'Load a quantized step to feel the difference yourself. Every loaded model also gets a local OpenAI-compatible endpoint you can point other tools at.')),
  list.length ? h('div.picks', list.slice(0, 12).map((m) => h('button.pick', { onclick: () => load(api, m.url) }, formatIcon(m.format, 30),
    h('div.grow', h('b.ellipsis', m.name), h('small.ellipsis', `${m.origin} · ${bytes(m.sizeBytes)}${m.quant ? ` · ${m.quant}` : ''}`)), h('span.brand-icon', icon('play.circle.fill', 20)))))
    : button('Choose a Model…', { kind: 'primary', onclick: async () => { const p = await api.pick({ kind: 'model' }); if (p) { await api.set('app.extraPaths', [...(app.extraPaths || []), p]); api.call('app.refreshLibrary'); } } }));
}

const STARTERS = [['lightbulb', 'Explain how attention works in a transformer, simply.'], ['chevron.left.forwardslash.chevron.right', 'Write a Swift function that debounces an async closure.'],
  ['function', 'A bat and a ball cost $1.10 total. The bat costs $1 more than the ball. What does the ball cost?'], ['text.alignleft', 'Summarise the trade-offs of 4-bit quantization in five bullet points.']];

function empty(state, api) {
  const c = state.chat, status = statusOf(c), m = c.model;
  if (status === 'failed') return h('div.chat-center', h('span.warn-text', icon('exclamationmark.triangle.fill', 34)), h('h2', 'This model could not be loaded'),
    h('p.mono.secondary.selectable', { style: { 'max-width': '560px' } }, failureOf(c)), m && button('Try Again', { tint: 'accent', onclick: () => load(api, m.url) }));
  return h('div.chat-center', m && formatIcon(m.format, 56), h('h2.ellipsis', { style: { 'max-width': '100%' } }, status === 'loading' ? `Loading ${m?.name || 'model'}…` : m?.name || ''),
    status === 'loading' && spinner(),
    status === 'ready' && c.apiBase && h('button.btn.soft.mono', { title: 'Local OpenAI-compatible endpoint — click to copy', onclick: () => { navigator.clipboard.writeText(c.apiBase); api.call('app.flash', { message: 'Endpoint copied' }); } }, icon('network', 13), c.apiBase),
    status === 'ready' && h('div.starters', STARTERS.map(([s, t]) => h('button', { onclick: () => api.call('chat.send', { text: t }) }, h('span.brand-icon', icon(s, 15)), h('span', t)))));
}

const CHECKS = { ran: ['Code runs without crashing', 'checkmark', 'green'], fixed: ['Runs now: fixed after an automatic check', 'wrench.and.screwdriver', 'green'], failed: ['Code still crashes when run', 'xmark', 'orange'],
  voted: ['Replaced by the answer most samples agreed with when run', 'checkmark.seal', 'green'], 'vote-kept': ['Most samples agreed with this answer when run', 'checkmark.seal', 'green'] };

function row(state, api, ui, m, last) {
  const size = { 'font-size': `${13.5 * (state.app?.textScale || 1)}px` };
  if (m.role === 'user' && m.automatic) return h('div.line.secondary.center', { 'data-key': m.id, title: m.content }, icon('wrench.and.screwdriver', 12), m.content.split('\n```')[0] || 'Automatic check');
  if (m.role === 'user') return h('div.bubble-row', { 'data-key': m.id }, h('div.col', { style: { 'align-items': 'flex-end', gap: '5px' } }, h('div.bubble', { style: size }, m.content),
    m.attachments?.length ? h('div.row', m.attachments.map((a) => chip(a, 'paperclip'))) : null));
  const html = m.html, check = CHECKS[m.check], c = state.chat;
  const action = (symbol, title, onclick, label) => h('button.plain', { title, 'aria-label': title, onclick }, icon(symbol, 12), label);
  return h('div.reply', { 'data-key': m.id }, h('div.avatar', icon('sparkle', 13)), h('div.col.grow',
    m.reasoning && disclosure(ui, `think-${m.id}`, [icon('brain', 13), !m.content && m.streaming ? 'Thinking…' : 'Thought process'], h('div.secondary.selectable.prose', { style: { 'font-size': '12px' } }, m.reasoning)),
    m.content && h('div', { style: size }, markdown(m.content, api)),
    m.streaming && !m.content && !m.reasoning && spinner(),
    check && h('div', chip(...check)),
    m.error && h('div.line.bad-text', icon('exclamationmark.triangle.fill', 12), m.error),
    !m.streaming && last && statusOf(c) === 'ready' && (!m.content?.trim() && m.reasoning
      ? h('div.col', { style: { gap: '7px', 'align-items': 'flex-start' } }, h('div.line.secondary', icon('hourglass', 13), 'The model spent its whole reply thinking and never answered.'), button('Answer Without Thinking', { symbol: 'bolt.fill', tint: 'accent', onclick: () => api.call('chat.regenerate', { thinking: false }) }))
      : m.finish === 'length' && h('div', button('Continue — the reply hit its limit', { symbol: 'arrow.forward.circle.fill', tint: 'accent', onclick: () => api.call('chat.continueReply') }))),
    !m.streaming && m.tps != null && h('div.meta', h('span', `${m.tps.toFixed(1)} tok/s`), m.tokens != null && h('span', `${m.tokens} tokens`),
      action('doc.on.doc', 'Copy reply', () => navigator.clipboard.writeText(m.content)),
      last && action('arrow.counterclockwise', 'Try again', () => api.call('chat.regenerate')),
      html && action('play.rectangle', 'Run this page beside the chat', () => api.set('chat.previewHTML', html), 'Preview'))));
}

function composer(c, status, api, ui) {
  const ready = status === 'ready', draft = ui.local.draft ?? c.input ?? '';
  const send = () => {
    if (!ready || c.isGenerating || !(ui.local.draft ?? c.input ?? '').trim()) return;
    api.call('chat.send', { text: ui.local.draft ?? c.input });
    ui.local.draft = ''; const box = document.querySelector('.composer textarea'); if (box) box.value = ''; ui.render();
  };
  const set = (k, v) => () => api.set(`chat.${k}`, v);
  const items = [
    { label: 'Attach Files…', symbol: 'paperclip', onclick: async () => { const p = await api.pick({ kind: 'file', title: 'Attach Files…' }); if (p) api.call('chat.attach', { urls: [p] }); } },
    { label: 'Use My Knowledge Files', checked: c.useKnowledge, onclick: set('useKnowledge', !c.useKnowledge) },
    { label: 'Run Python Code to Check It', checked: c.runCode, onclick: set('runCode', !c.runCode) },
    { section: 'Pick Code by What It Does' }, ...[[1, 'Off'], [4, 'Best of 4'], [8, 'Best of 8']].map(([v, t]) => ({ label: t, checked: (c.bestOf || 1) === v, onclick: set('bestOf', v) })),
    { section: 'Thinking' }, ...THINKING.map((t) => ({ label: t, checked: c.thinking === t, onclick: set('thinking', t) })),
  ];
  return h('div.composer', { 'data-key': 'composer' },
    c.attachments?.length ? h('div.row', c.attachments.map((a) => h('button.plain', { title: 'Remove', onclick: () => api.call('chat.removeAttachment', { id: a.id }) }, chip(`${a.name}  ×`, 'paperclip', 'accent')))) : null,
    h('div.composer-box',
      menu(ui, 'attach', { cls: 'plain', title: 'Attach and options', content: icon('plus.circle', 22) }, items, { up: true, left: true }),
      h('textarea', { rows: 1, placeholder: ready ? `Message ${c.model?.name || ''}` : 'Waiting for the model…', 'aria-label': 'Message',
        oninput: (e) => { const had = !!(ui.local.draft || '').trim(); ui.local.draft = e.target.value; if (had !== !!e.target.value.trim()) ui.render(); },
        onkeydown: (e) => { if (e.key === 'Enter' && !e.shiftKey) { e.preventDefault(); send(); } }, value: draft }),
      h('button.send', { 'aria-label': c.isGenerating ? 'Stop' : 'Send', disabled: !ready || (!c.isGenerating && !draft.trim()), onclick: () => (c.isGenerating ? api.call('chat.stop') : send()) }, icon(c.isGenerating ? 'stop.circle.fill' : 'arrow.up.circle.fill', 30))));
}

export const THINKING = ['Model default', 'On', 'Off'];

function settingsPanel(state, api, ui) { return h('div.param-pop', { 'data-key': 'params' }, chatSettings(state, api, ui)); }

export function chatSettings(state, api, ui) {
  const c = state.chat || {}, set = (k) => (v) => api.set(`chat.${k}`, v);
  const limit = (label, k, unit, zero, presets) => {
    const v = c[k] ?? 0;
    return field(label, h('input.numbox', { type: 'number', min: 0, 'aria-label': label, onchange: (e) => set(k)(Math.max(0, Math.round(Number(e.target.value) || 0))), value: String(v) }),
      h('span.secondary', { style: { width: '64px' } }, v === 0 ? zero || unit : unit),
      menu(ui, `limit:${k}`, { title: 'Presets', content: icon('chevron.down.circle', 15) }, presets.map((p) => ({ label: p === 0 ? zero || '0' : p >= 1024 ? `${p / 1024 | 0}K` : String(p), onclick: () => set(k)(p) }))));
  };
  const sw = (label, k) => toggle(label, c[k], set(k), { sw: true });
  const range = (label, k, min, max) => field(label, slider(c[k] ?? min, min, max, 0.01, set(k), label), h('input.numbox', { type: 'number', step: 0.01, style: { width: '64px' }, 'aria-label': label, onchange: (e) => set(k)(Number(e.target.value)), value: String(Math.round((c[k] ?? min) * 100) / 100) }));
  return [
    group('Reply length', limit('Max reply', 'maxTokens', 'tokens', 'Unlimited', [0, 2048, 8192, 16384, 32768, 65536, 131072, 262144, 1048576]),
      sw('Keep going when a reply is cut off', 'autoContinue'), c.autoContinue && limit('Continuations', 'maxContinues', 'at most', 'No limit', [0, 4, 16, 64, 256]),
      field('Thinking', select(c.thinking, THINKING.map((t) => [t, t]), set('thinking'), { label: 'Thinking' })),
      note('If a model uses its whole allowance thinking, the app asks it to answer directly instead of returning nothing. “Off” only works for models whose template supports it.')),
    group('Context window', limit('Context', 'contextSize', 'tokens', null, [4096, 8192, 16384, 32768, 65536, 131072, 262144, 524288, 1048576]),
      c.trainedContext > 0 && field('Trained for', h('span.secondary', `${c.trainedContext.toLocaleString()} tokens`)), sw('Extend past the trained length (YaRN)', 'extendContext'),
      field('Memory for context', select(c.kvCacheType, [['f16', 'Full precision'], ['q8_0', '8-bit — half the memory'], ['q4_0', '4-bit — a quarter']], set('kvCacheType'), { label: 'Memory for context' })),
      sw('Slide the window when it fills up', 'contextShift'), c.memoryNeed != null && field('Needs about', h('span', bytes(c.memoryNeed))),
      note('YaRN, cache precision and sliding apply to GGUF models. MLX models grow their context as needed.')),
    group('Sampling', range('Temperature', 'temperature', 0, 2), range('Top-p', 'topP', 0, 1), range('Min-p', 'minP', 0, 0.5), range('Repeat penalty', 'repeatPenalty', 0.8, 1.6),
      stepper(`Top-k: ${!c.topK ? 'off' : c.topK}`, c.topK || 0, 0, 200, 5, set('topK'))),
    group('Speed', field('Draft model', h('span.secondary.ellipsis', c.draftPath ? c.draftPath.split(/[\\/]/).pop() : 'None'),
      menu(ui, 'draft', { cls: 'btn soft', content: [icon('hare', 13), 'Choose'] }, [...(state.app?.library || []).map((m) => ({ label: `${m.name}  ·  ${bytes(m.sizeBytes)}`, onclick: () => set('draftPath')(m.url) })), '-',
        { label: 'Choose from Disk…', onclick: async () => { const p = await api.pick({ kind: 'model' }); if (p) set('draftPath')(p); } }]),
      c.draftPath && button('Clear', { onclick: () => set('draftPath')('') })),
      stepper(`Expert layers kept off the GPU: ${c.cpuMoeLayers || 0}`, c.cpuMoeLayers || 0, 0, 200, 1, set('cpuMoeLayers')),
      note('A small model of the same family can draft for a big one without changing its answers. Keeping expert layers off the GPU helps very large mixture-of-experts GGUF files load.')),
    group('System prompt', h('textarea', { rows: 6, 'aria-label': 'System prompt', oninput: (e) => set('systemPrompt')(e.target.value), value: c.systemPrompt || '' })),
    c.model && group(null, h('div', button('Reload Model With These Settings', { onclick: () => api.call('chat.reload') })), note('Context, memory and speed options take effect when the model loads.')),
  ];
}
