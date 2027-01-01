// The web twin of NvidiaView.swift.
import { h } from '../lib.js';
import { chip, button, card, markdown } from '../components.js';
import * as k from '../studio-kit.js';

export const title = 'NVIDIA';
export const subtitle = () => 'CUDA training, vLLM and TensorRT-LLM on your own GPU machine';

const LANES = [
  ['LoRA and QLoRA training', 'Yes, with PyTorch (Train)', 'CUDA PyTorch with bitsandbytes'],
  ['FlashAttention', 'Only with a CUDA GPU', 'Built into PyTorch; flash-attn optional'],
  ['Serving', 'llama.cpp (Chat)', 'vLLM or TensorRT-LLM'],
  ['GPU containers', 'Not used', 'Docker with NVIDIA’s toolkit'],
  ['Asking about and editing weights', 'Yes (Weight Lab)', 'Not needed'],
];

export function render(state, api, ui) {
  if (!document.querySelector('[data-key="nvidia-page"]')) api.call('train.refresh');
  const n = state.nvidia || {};
  return h('div.page.studio', { 'data-key': 'nvidia-page' },
    card(null, h('div.stack',
      k.label('What runs where', 'arrow.left.arrow.right'),
      h('div.scroll-x', h('table.lanes', { style: { width: 'auto' } },
        h('tr', h('th', ''), h('th', 'This PC'), h('th', 'An NVIDIA machine')),
        LANES.map((l) => h('tr', h('td', l[0]), h('td', l[1]), h('td', l[2]))))),
      k.note('CUDA software needs an NVIDIA GPU, so this screen prepares the work here and runs it on a Linux machine you own or rent. The kit has not been run on a real GPU by its author; Check and the rehearsal are there to catch problems before you pay for time.'))),
    h('div.two', recipe(state, api, ui, n), machine(state, api, ui, n)),
    (n.busy || n.message || n.error || n.lines?.length) ? status(api, n) : null,
    n.connected ? server(state, api, ui, n) : null);
}

const problemOf = (n) => n.baseProblem || (n.config?.baseModel?.trim() ? null : 'missing');

function recipe(state, api, ui, n) {
  const set = k.setter(state, api, ui), c = n.config || {}, t = state.train || {}, off = !!n.busy, bad = !!problemOf(n);
  const conf = (key, v) => set('nvidia.config.' + key, v);
  const open = !!ui.local.settings;
  const step = (text, key, value, min, max, by) => h('div', k.stepper(text, value, (v) => conf(key, v), { min, max, step: by, disabled: off }));
  const epochs = c.epochs ?? 3, rank = c.rank ?? 16, batch = c.batch ?? 2, maxSeq = c.maxSeq ?? 2048, serve = c.serveContext ?? 8192;
  return card({ fill: true },
    k.label('1 · Recipe', 'list.clipboard'),
    k.field(c.baseModel, (v) => conf('baseModel', v), { placeholder: 'Original model, e.g. Qwen/Qwen2.5-7B-Instruct', cls: 'full', disabled: off, key: 'baseModel' }),
    c.baseModel && n.baseProblem ? h('div.note.tiny.orange', n.baseProblem) : null,
    h('div.row', { style: { 'flex-wrap': 'nowrap' } }, h('span', { style: { 'font-size': '12px' } }, 'Lessons'),
      k.select([['', 'None (serve only)'], ...(t.datasets || []).map((d) => [d.id, `${d.name} — ${d.trainCount} train / ${d.evalCount} held out`])], t.selectedDataset ?? '', (v) => set('train.selectedDataset', v || null), { disabled: off, title: 'Lessons' })),
    k.field(c.runName ?? 'my-model', (v) => conf('runName', v), { placeholder: 'Short name', cls: 'full', disabled: off, key: 'runName' }),
    h('button.disclose', { class: open && 'open', disabled: off, 'aria-expanded': String(open), onclick: () => { ui.local.settings = !open; ui.render(); } }, k.chevron(), h('span', 'Training settings')),
    open && h('div.stack', { style: { gap: '7px' } },
      h('div', k.toggle('4-bit QLoRA (bitsandbytes), fits larger models', c.fourBit ?? true, (v) => conf('fourBit', v), { checkbox: true, disabled: off })),
      h('div', k.toggle('Also compile the flash-attn package (slow build, rarely needed)', c.flashAttention, (v) => conf('flashAttention', v), { checkbox: true, disabled: off })),
      step(`${Math.round(epochs)} passes over the lessons`, 'epochs', epochs, 1, 20, 1),
      step(`LoRA rank ${rank}`, 'rank', rank, 4, 128, 4),
      step(`Batch size ${batch}`, 'batch', batch, 1, 64, 1),
      step(`Up to ${maxSeq} tokens per example`, 'maxSeq', maxSeq, 256, 32768, 256),
      step(`Serve with ${serve} tokens of context`, 'serveContext', serve, 2048, 131072, 2048)),
    h('div.row',
      button('Rehearse Here', { symbol: 'checklist', tint: 'accent', disabled: off || bad || !t.selectedDataset, title: 'Runs the real training script on this PC with your lessons and a tiny stand-in model. Downloads only the tokenizer.', onclick: () => api.call('nvidia.rehearse') }),
      button('Save Kit', { symbol: 'square.and.arrow.down', disabled: off || bad, title: 'Writes the folder, to copy to any machine yourself', onclick: () => api.call('nvidia.export') })));
}

function machine(state, api, ui, n) {
  ui.local.readyFor = ui.local.readyFor === undefined ? n.host : ui.local.readyFor;
  const set = k.setter(state, api, ui), off = !!n.busy || !!problemOf(n) || !(n.host || '').trim();
  const b = (text, symbol, method, params, extra = {}) => button(text, { symbol, disabled: off || extra.disabled, tint: extra.tint, title: extra.title, onclick: () => { if (method === 'nvidia.check') ui.local.readyFor = n.host; api.call(method, params); } });
  return card({ fill: true },
    h('div.row.spread', k.label('2 · GPU machine', 'server.rack'), n.ready != null && ui.local.readyFor === n.host && chip(n.ready ? 'Ready' : 'Not ready', null, n.ready ? 'green' : 'orange')),
    k.field(n.host, (v) => { ui.local.readyFor = null; set('nvidia.host', v); }, { placeholder: 'What you type after “ssh”, e.g. gpubox or me@10.0.0.2', cls: 'full', disabled: n.busy, key: 'host' }),
    k.note('Uses the SSH keys already on this PC. The app never asks for a password or key.', 'tiny'),
    h('div.row', b('Check', 'stethoscope', 'nvidia.check', {}, { tint: 'accent' }), b('Train', 'graduationcap.fill', 'nvidia.train', { reconnect: false }, { tint: 'accent', disabled: !state.train?.selectedDataset }),
      b('Reconnect', null, 'nvidia.train', { reconnect: true }, { title: 'Follow a training run that is already going' })),
    h('div.row', b('vLLM', 'bolt.fill', 'nvidia.serve', { engine: 'vllm' }), b('TensorRT-LLM', 'bolt.horizontal.fill', 'nvidia.serve', { engine: 'trtllm' })),
    h('div.row', b('Bring Model Back', 'arrow.down.circle', 'nvidia.fetch'), b('Stop Everything There', 'stop.circle', 'nvidia.stopRemote')));
}

function status(api, n) {
  return card({ highlighted: n.busy }, h('div.stack', { style: { gap: '8px' } },
    n.busy && [h('div.row', { style: { 'flex-wrap': 'nowrap' } }, k.spinning(), h('b.grow', { style: { 'font-size': '12.5px', 'font-weight': '500' } }, n.stage), button('Stop Following', { onclick: () => api.call('nvidia.cancel') })),
      n.progress != null && h('div.bar', h('div', { style: { width: `${Math.round(n.progress * 100)}%` } }))],
    n.message && h('div.icon-line.green-text', { style: { 'font-size': '12.5px' } }, k.doneIcon(), h('span', n.message)),
    n.error && k.warning(n.error),
    n.lines?.length ? h('div.mono.secondary.pre.selectable', { style: { 'font-size': '11px' } }, n.lines.slice(-12).join('\n')) : null));
}

function server(state, api, ui, n) {
  const set = k.setter(state, api, ui), address = n.address || `http://127.0.0.1:${n.port || 8019}/v1`;
  return card({ highlighted: true }, h('div.stack',
    h('div.row.spread', k.label(`${n.serving || 'Server'} is answering`, 'bolt.circle.fill'), button('Copy Address', { onclick: () => k.copy(api, address, 'Address copied') })),
    h('div.note.selectable', `${address} · model “${n.config?.runName ?? 'my-model'}”. To use it as an AI in this app, enter both under Settings → OpenAI-compatible API, with any key.`),
    h('div.row', { style: { 'flex-wrap': 'nowrap' } }, k.field(n.prompt, (v) => set('nvidia.prompt', v), { placeholder: 'Ask it something', onEnter: () => api.call('nvidia.send'), key: 'ask' }), button('Send', { tint: 'accent', onclick: () => api.call('nvidia.send') })),
    n.reply ? markdown(n.reply, api) : null));
}
