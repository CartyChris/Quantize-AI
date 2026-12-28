// The web twin of SettingsView.swift and ToolServerSettings (ToolServers.swift).
import { h } from './lib.js';
import { icon } from './icons.js';
import { PRESETS, button, bytes, spinner, segmented, select, toggle, slider, stepper, field, group, note, menu, disclosure } from './components.js';
import { chatSettings } from './screens/chat.js';
import { PROVIDERS, activeKind } from './screens/quantize.js';

const TABS = [['ai', 'AI', 'sparkles'], ['tools', 'Tools', 'wrench.and.screwdriver'], ['roles', 'Roles', 'person.2.badge.gearshape'], ['machine', 'My Machine', 'desktopcomputer'], ['look', 'Appearance', 'paintpalette'],
  ['quantize', 'Quantize', 'square.stack.3d.down.forward'], ['chat', 'Chat', 'bubble.left.and.bubble.right.fill'], ['engines', 'Engines', 'gearshape.2'], ['general', 'General', 'folder']];

export function render(state, api, ui) {
  const tab = ui.local.tab || 'ai';
  const pane = { ai: providers, tools, roles, machine, look, quantize, chat: chatSettings, engines, general }[tab];
  return h('div.settings', h('div.tabs', TABS.map(([id, t, s]) => h('button', { class: tab === id && 'on', 'aria-pressed': String(tab === id), onclick: () => { ui.local.tab = id; ui.render(); } }, icon(s, 19), t))),
    h('div.settings-body', { 'data-key': tab }, pane(state, api, ui)));
}

const text = (value, onchange, props = {}) => h('input', { type: 'text', 'aria-label': props.placeholder, ...props, onchange: (e) => onchange(e.target.value), value: value ?? '' });
const mono = { style: { 'font-family': 'ui-monospace,Menlo,monospace', 'font-size': '12px', flex: '1' } };
const good = (ok, t, symbol) => h('div.line', { class: ok ? 'good-text' : 'warn-text' }, icon(symbol || (ok ? 'checkmark.circle.fill' : 'exclamationmark.circle'), 13), t);

const SUB = { claudeCode: 'Uses your Claude subscription through the claude CLI', codex: 'Uses your ChatGPT subscription through the codex CLI', zai: 'GLM models through your Z.ai coding plan key', openAICompatible: 'OpenAI, OpenRouter, Ollama, LM Studio, or any /chat/completions endpoint',
  anthropicCompatible: 'Anthropic API or any /v1/messages endpoint', opencode: 'Uses whatever provider opencode is signed in to', gemini: 'Uses your Google account through the gemini CLI', kimi: 'Uses your Kimi plan through the kimi CLI', qwen: 'Uses your Qwen account through the qwen CLI',
  goose: 'Uses whatever provider goose is set up with', local: 'Let the local model you loaded in Chat drive the app — fully offline', customCLI: 'Any command that reads a prompt and prints a reply (ZCode, Aider, your own scripts…)' };
const CLI = { claudeCode: 'claude', codex: 'codex', opencode: 'opencode', gemini: 'gemini', kimi: 'kimi', qwen: 'qwen', goose: 'goose' };
const KEYED = ['zai', 'openAICompatible', 'anthropicCompatible'];
const PRESET_URLS = [['OpenAI', 'https://api.openai.com/v1'], ['OpenRouter', 'https://openrouter.ai/api/v1'], ['Z.ai Coding Plan (OpenAI format)', 'https://api.z.ai/api/coding/paas/v4'], ['Ollama (local)', 'http://localhost:11434/v1'], ['LM Studio (local)', 'http://localhost:1234/v1']];

function providers(state, api, ui) {
  const app = state.app || {}, kind = ui.local.kind || activeKind(app)?.[0] || 'claudeCode';
  const [, title, symbol] = PROVIDERS.find((p) => p[0] === kind) || PROVIDERS[0];
  const config = (app.providers || []).find((p) => p.kind === kind) || { kind, model: '', baseURL: '', command: '' };
  const health = (k) => app.providerHealth?.[k];
  const found = (k) => (app.providers || []).find((p) => p.kind === k);
  const avail = found(kind), localReady = kind === 'local' && state.chat?.status === 'ready';
  const ok = localReady || (avail?.ok && health(kind) !== false);
  const setConfig = (k) => (v) => api.call('app.setConfig', { kind, [k]: v });
  const result = ui.local.result?.kind === kind ? ui.local.result : null;
  const test = async () => {
    ui.local.testing = kind; ui.local.result = null; ui.render();
    const r = await api.call('app.testProvider', { kind });
    ui.local.testing = null; if (r) ui.local.result = { kind, ok: r.ok, text: r.text }; ui.render();
  };
  const cli = CLI[kind];
  return h('div.providers',
    h('nav', PROVIDERS.map(([k, t, s]) => h('button', { class: k === kind && 'on', onclick: () => { ui.local.kind = k; ui.render(); } }, h('span.brand-icon', icon(s, 15)),
      h('div.grow', h('div', t), app.activeProvider === k && h('div.small.good-text', 'In use')),
      h('span.dot', { title: health(k) === true ? 'Verified' : found(k)?.ok ? 'Found, not tested yet' : 'Not set up', style: { background: health(k) === true ? 'var(--green)' : found(k)?.ok && health(k) !== false ? 'var(--a)' : 'var(--tertiary)' } })))),
    h('div', { 'data-key': kind },
      group(null, h('div.row', h('div.format-icon', { style: { width: '44px', height: '44px', 'border-radius': '12px' } }, icon(symbol, 21)), h('div.col', { style: { gap: '2px' } }, h('b', { style: { 'font-size': '16px' } }, title), h('div.secondary', SUB[kind]))),
        field('Status', good(ok, ok ? (health(kind) === true ? 'Signed in and ready' : localReady ? `Using ${state.chat.model?.name || 'the loaded model'}` : 'Found — press Test to confirm it answers') : health(kind) === false ? 'Not signed in' : avail?.detail || 'Not set up'))),
      group('Connection',
        KEYED.includes(kind) && [text(config.baseURL, setConfig('baseURL'), { placeholder: 'Base URL', ...mono }),
          kind === 'openAICompatible' && h('div', menu(ui, 'presets', { cls: 'btn soft', content: 'Presets' }, PRESET_URLS.map(([t, u]) => ({ label: t, onclick: () => setConfig('baseURL')(u) })), { left: true })),
          h('input', { type: 'password', placeholder: 'API key', 'aria-label': 'API key', onchange: (e) => api.call('app.setKey', { account: kind, value: e.target.value }), value: '' }),
          note('Stored in your macOS Keychain. Never written to disk in plain text.')],
        kind === 'local' ? note('Open Chat, load any model, then come back. Bigger models follow multi-step instructions better; a 4B model handles simple requests.')
          : kind === 'customCLI' ? [text(config.command, setConfig('command'), { placeholder: 'my-cli --model best {prompt}', ...mono }), note('Use {prompt} or {prompt_file} in the command. Without a placeholder, the prompt is piped to standard input. The reply is read from standard output.')]
          : h('div.row', text(config.model, setConfig('model'), { placeholder: cli ? 'Model (blank = the CLI’s default)' : 'Model', ...mono }),
            KEYED.includes(kind) && [menu(ui, 'models', { cls: 'btn soft', content: 'Models' }, ui.local.models?.length ? ui.local.models.map((m) => ({ label: m, onclick: () => setConfig('model')(m) })) : [{ label: 'Press Fetch first', disabled: true }]),
              button('Fetch', { onclick: async () => { const r = await api.call('app.listModels', { kind }); if (r) { ui.local.models = r; ui.local.result = { kind, ok: true, text: `${r.length} models available.` }; ui.render(); } } })]),
        cli && note(`Quantize AI runs \`${cli}\` in non-interactive mode, with no tools and no access to your files. Sign in once by running \`${cli}\` in Terminal.`)),
      group(null, h('div.row', button(app.activeProvider === kind ? 'In Use' : 'Use This AI', { symbol: app.activeProvider === kind ? 'checkmark' : 'bolt.fill', disabled: app.activeProvider === kind, onclick: () => api.set('app.activeProvider', kind) }),
        h('button.btn.soft', { disabled: ui.local.testing === kind, onclick: test }, ui.local.testing === kind && spinner(), ui.local.testing === kind ? 'Testing…' : 'Test Connection'),
        health(kind) === false && ['claudeCode', 'codex'].includes(kind) && button('Sign In…', { title: 'Opens Terminal on the official sign-in. Come back here when it is done.', onclick: () => api.call('app.signIn', { kind }) })),
      result && h('div.line.selectable', { class: result.ok ? 'good-text' : 'bad-text' }, icon(result.ok ? 'checkmark.circle.fill' : 'xmark.octagon.fill', 13), result.text))));
}

function tools(state, api, ui) {
  const store = state.toolServers || {}, servers = store.servers || [];
  const write = (s, k) => (v) => api.set('toolServers.servers', servers.map((x) => (x.id === s.id ? { ...x, [k]: v } : x)));
  const row = (s) => {
    const st = store.status?.[s.id], busy = store.testing?.includes(s.id);
    return h('div.col', { style: { gap: '6px' } }, h('div.row', { style: { 'flex-wrap': 'nowrap', gap: '10px' } }, h('span.brand-icon', icon('wrench.and.screwdriver.fill', 16)),
      h('div.col.grow', { style: { gap: '1px' } }, h('b', s.name), h('div.mono.secondary.ellipsis', [s.command, ...(s.args || [])].join(' '))),
      busy && spinner(), button('Test', { disabled: busy, onclick: () => api.call('toolServers.test', { id: s.id }) }),
      h('input', { type: 'checkbox', checked: !!s.enabled, 'aria-label': `Use ${s.name}`, onchange: (e) => write(s, 'enabled')(e.target.checked) }),
      h('button.plain', { title: 'Remove', 'aria-label': 'Remove', onclick: () => api.call('toolServers.remove', { id: s.id }) }, icon('trash', 14))),
    toggle('Ask me before each call', s.askFirst, write(s, 'askFirst')),
    st && h('div.line.selectable', { class: st.ok ? 'good-text' : 'bad-text' }, icon(st.ok ? 'checkmark.circle.fill' : 'exclamationmark.triangle.fill', 12), st.text),
    st?.tools?.length ? disclosure(ui, `tools-${s.id}`, 'Tools', st.tools.map((t) => h('div', h('b.mono', t.name), h('div.small.secondary', t.summary)))) : null);
  };
  const add = () => api.call('toolServers.add', { name: ui.local.name || '', command: ui.local.command || '' }).then(() => { ui.local.name = ui.local.command = ''; for (const i of document.querySelectorAll('.add-server input')) i.value = ''; ui.render(); });
  const input = (k, label, placeholder) => field(label, h('input', { type: 'text', placeholder, 'aria-label': label, style: { width: '520px' }, oninput: (e) => { ui.local[k] = e.target.value; ui.render(); }, value: ui.local[k] || '' }));
  return [group(null, h('p.secondary', 'Give your AI tools from outside this app: files, GitHub, databases, web search, anything that speaks the Model Context Protocol. The agent (Ctrl+K) can call them next to Quantize AI’s own tools.')),
    servers.length ? group('Servers', servers.map(row)) : null,
    group('Add a server', h('div.col.add-server', input('name', 'Name', 'files'), input('command', 'Command or URL', 'npx -y @modelcontextprotocol/server-filesystem ~/Documents   or   https://…/mcp')),
      h('div.row', button('Add', { disabled: !(ui.local.command || '').trim(), onclick: add }),
        button('Import from a JSON File…', { onclick: async () => { const url = await api.pick({ kind: 'file', title: 'Choose a file with an “mcpServers” section, such as Claude Desktop’s configuration.', filters: [{ name: 'JSON', extensions: ['json'] }] }); if (url) api.call('toolServers.importJSON', { url }); } })),
      note('A server is a program that runs on this PC with your permissions. Add only ones you trust. Its environment variables are kept in your Keychain.'))];
}

function roles(state, api, ui) {
  const app = state.app || {}, main = activeKind(app)?.[1] || 'none';
  const ROLES = [['planner', 'Planning ladders'], ['judge', 'Reviewing steps and comparing answers'], ['teacher', 'Teaching and grading'], ['agent', 'Operating the app (Agent)']];
  return [group('Who does what', ROLES.map(([r, t]) => field(t, select(app.roles?.[r] || '', [['', `Main AI (${main})`], ...PROVIDERS.map(([k, n]) => [k, n])], (v) => api.set('app.roles', { ...app.roles, [r]: v }), { label: t }))),
    note('If the chosen AI is unavailable, the main AI is used instead.')),
  group('Agent', stepper(`Up to ${app.agentMaxSteps ?? 12} steps per request`, app.agentMaxSteps ?? 12, 3, 60, 1, (v) => api.set('app.agentMaxSteps', v)),
    stepper(`Wait up to ${app.aiTimeoutMinutes ?? 10} min for each reply`, app.aiTimeoutMinutes ?? 10, 1, 60, 1, (v) => api.set('app.aiTimeoutMinutes', v)),
    toggle('Send Brain notes with every request', app.shareBrainNotes, (v) => api.set('app.shareBrainNotes', v), { sw: true }),
    app.agentTools && disclosure(ui, 'agentTools', `Tools your AI can use (${app.agentTools.length})`, app.agentTools.map((t) => field(h('span.mono', t.name), h('span.small.secondary', t.summary))))),
  group('Activity box', toggle('Show the floating activity box', app.hudEnabled, (v) => api.set('app.hudEnabled', v), { sw: true }),
    toggle('Bounce the Dock icon and play a sound when a task finishes in the background', app.notifyWhenDone, (v) => api.set('app.notifyWhenDone', v), { sw: true }))];
}

function machine(state, api) {
  const app = state.app || {}, p = app.profile || {}, hw = app.hardware || {};
  const set = (k) => (v) => api.set('app.profile', { ...p, [k]: v });
  const gb = (label, k) => field(label, h('input.numbox', { type: 'number', min: 0, 'aria-label': label, onchange: (e) => set(k)(Number(e.target.value) || 0), value: String(p[k] ?? 0) }), 'GB');
  return [group('Plan for', toggle(`Use this PC’s own specs (${hw.summary || `${hw.chip} · ${Math.round(hw.ramGB || 0)} GB`})`, p.useDetected, set('useDetected'), { sw: true }),
    p.useDetected === false && [field('Chip', text(p.chip, set('chip'), { placeholder: 'Apple M2 Pro' })), gb('Memory', 'ramGB')], gb('Keep free for other apps', 'reservedGB'), field('Available for models', `${Math.floor(p.modelBudgetGB || 0)} GB`)),
  group('Tell your AI more', h('textarea', { rows: 5, 'aria-label': 'Tell your AI more', onchange: (e) => set('notes')(e.target.value), value: p.notes || '' }), note('For example: “I usually have Xcode open”, “prefer speed over quality”, “also plan for my 8 GB MacBook Air”.')),
  group('What every AI request includes', h('div.mono.secondary.selectable', { style: { 'white-space': 'pre-wrap' } }, p.promptText || ''))];
}

// SceneKind (Scenes.swift): id, title, blurb, and a gradient standing in for the thumbnail.
const SCENES = [['none', 'None', 'Just the colour wash', '#555,#333'], ['quantum', 'Quantum Field', 'Weights snapping to fewer levels', '#123,#46a'], ['galaxy', 'Spiral Galaxy', '90,000 stars in slow rotation', '#103,#a7c'],
  ['horizon', 'Event Horizon', 'Light bent around a black hole', '#000,#d73'], ['fjord', 'Aurora Fjord', 'Northern lights over still water', '#023,#4c8'], ['abyss', 'Abyss', 'Jellyfish drifting in the deep', '#012,#269'],
  ['city', 'Neon City', 'A night flight with no end', '#204,#e4a'], ['glass', 'Liquid Glass', 'Iridescent drops in a studio', '#9bd,#dac'], ['clouds', 'Cloud Sea', 'Volumetric clouds at golden hour', '#857,#eb8']];

function look(state, api) {
  const app = state.app || {}, scene = app.scene || 'none', scenes = app.scenes?.length ? app.scenes.map((s) => [s.id, s.title, s.blurb, SCENES.find((x) => x[0] === s.id)?.[3] || '#555,#333']) : SCENES, set = (k) => (v) => api.set(`app.${k}`, v);
  const sw = (label, k) => toggle(label, app[k], set(k), { sw: true });
  const pct = (label, k, min, max, fallback) => field(label, slider(app[k] ?? fallback, min, max, 0.01, set(k), label), h('span', { style: { width: '44px', 'text-align': 'right' } }, `${Math.round((app[k] ?? fallback) * 100)}%`));
  const rgb = (c) => `rgb(${c.map((x) => Math.round(x * 255)).join(',')})`;
  return [group('Theme', h('div.swatches', Object.entries(PRESETS).map(([n, c]) => h('button', { class: app.theme === n && 'on', 'aria-label': `${n} theme`, onclick: () => set('theme')(n) }, h('i', { style: { background: `linear-gradient(135deg,${c.map(rgb).join(',')})` } }), n))),
    field('Mode', segmented([['system', 'Match system'], ['light', 'Light'], ['dark', 'Dark']], app.appearance || 'system', set('appearance'))),
    scene === 'none' && sw('Colour wash behind the content', 'backdrop'),
    field('Chat text size', slider(app.textScale ?? 1, 0.8, 1.6, 0.05, set('textScale'), 'Chat text size'), `${Math.round((app.textScale ?? 1) * 100)}%`)),
  group('3D scene', h('div.scene-tiles', scenes.map(([id, t, blurb, c]) => h('button', { class: scene === id && 'on', 'aria-label': `${t} scene. ${blurb}`, onclick: () => set('scene')(id) }, h('i', { style: { background: `linear-gradient(160deg,${c})` } }), h('b', t), h('small', blurb)))),
    scene !== 'none' && [pct('Strength', 'sceneStrength', 0.15, 1, 0.75), pct('Blur', 'sceneBlur', 0, 1, 0), pct('Colour', 'sceneSaturation', 0, 1.5, 1), pct('Speed', 'sceneSpeed', 0, 2, 1),
      sw('Use my theme’s colours', 'sceneThemed'), sw('Move gently with the pointer', 'sceneParallax'), sw('React to work: glow while a model runs, ripple when it finishes', 'sceneReacts'),
      field('Change scene', select(app.sceneCycle || 0, [[0, 'Never'], [5, 'Every 5 minutes'], [15, 'Every 15 minutes'], [60, 'Every hour']], set('sceneCycle'), { label: 'Change scene' }))]),
  scene !== 'none' && group('Scene performance', field('Quality', segmented([['eco', 'Eco'], ['balanced', 'Balanced'], ['high', 'High'], ['ultra', 'Ultra']], app.sceneQuality || 'balanced', set('sceneQuality'))),
    field('Frame rate', segmented([[15, '15'], [30, '30'], [60, '60']], app.sceneFPS || 30, set('sceneFPS'))), sw('Slow down while a model is working', 'sceneYields'), sw('Pause when Quantize AI is in the background', 'scenePauses')),
  group('Fun', sw('Celebrate good results with confetti', 'celebrations'), sw('Show a desktop pet in the app', 'petEnabled'),
    app.petEnabled && [field('Name', text(app.petName, set('petName'), { placeholder: 'Name' })), field('Size', slider(app.petSize ?? 92, 48, 180, 1, set('petSize'), 'Size')), field('Colour', slider(app.petHue ?? 0.1, 0, 1, 0.01, set('petHue'), 'Colour')), sw(`Let ${app.petName || 'Pip'} talk`, 'petChatty')])];
}

function quantize(state, api) {
  const q = state.quantize || {}, set = (k) => (v) => api.set(`quantize.${k}`, v), probes = q.probes || [];
  const sw = (label, k) => toggle(label, q[k], set(k), { sw: true });
  const probe = (i, k) => (e) => set('probes')(probes.map((p, j) => (j === i ? { ...p, [k]: e.target.value } : p)));
  return [group('Every run', sw('Measure fidelity against the original', 'measureQuality'), sw('Ask capability probes', 'runProbes'), sw('AI review of each step', 'aiJudge'), sw('Importance matrix (GGUF)', 'useImatrix'), sw('AI-written calibration text', 'aiCalibration'), sw('Stop at a quality collapse', 'stopOnCliff'),
    q.stopOnCliff && field('Collapse means below', slider(q.cliff ?? 60, 30, 95, 1, set('cliff'), 'Collapse means below'), `${Math.floor(q.cliff ?? 60)}%`),
    stepper(`CPU threads: ${q.threads ?? 1}`, q.threads ?? 1, 1, Math.max(1, state.app?.hardware?.cores || 64), 1, set('threads'))),
  group('Capability probes', probes.map((p, i) => h('div.row', { style: { 'flex-wrap': 'nowrap', 'align-items': 'flex-start' } },
    h('input', { type: 'text', style: { width: '110px' }, 'aria-label': 'Category', onchange: probe(i, 'category'), value: p.category }),
    h('textarea.grow', { rows: 1, 'aria-label': 'Prompt', onchange: probe(i, 'prompt'), value: p.prompt }),
    h('button.plain', { title: 'Remove', 'aria-label': 'Remove probe', onclick: () => api.call('quantize.removeProbe', { index: i }) }, icon('minus.circle', 15)))),
  h('div.row', button('Add Probe', { onclick: () => api.call('quantize.addProbe') }), button('Restore Defaults', { onclick: () => api.call('quantize.restoreProbes') })))];
}

function engines(state, api) {
  const app = state.app || {}, l = app.llama, m = app.mlx;
  const item = (name, ok, what) => h('div.field', h('div.col', { style: { gap: '1px' } }, h('span.mono', name), h('span.small.secondary', what)), h('span', { class: ok ? 'good-text' : 'secondary' }, icon(ok ? 'checkmark.circle.fill' : 'minus.circle', 15)));
  return [group('GGUF engine — llama.cpp', l ? [field('Source', h('span.secondary', l.origin)), item('llama-quantize', true, 'Quantizes GGUF files'), item('llama-imatrix', l.imatrix != null, 'Importance matrices for low-bit steps'),
    item('llama-perplexity', l.perplexity != null, 'Fidelity measurement (KL divergence)'), item('llama-server', l.server != null, 'Chat, Compare and capability probes')] : h('div.line.bad-text', icon('xmark.octagon.fill', 13), 'llama.cpp tools were not found.')),
  group('MLX engine — mlx-lm', m ? [field('Runtime', h('span.secondary', `mlx-lm ${m.version} · ${m.origin}`)), field('Python', h('span.mono.secondary.ellipsis', m.python || '')), item('Safetensors → GGUF converter', !!m.hasTorch, m.hasTorch ? 'PyTorch found in this runtime' : 'Needs PyTorch in this runtime')]
    : h('div.line.secondary', icon('cube.transparent', 13), app.enginesChecked ? 'Not installed. Needed for MLX and Safetensors models.' : 'Checking…'),
  h('div.row', h('button.btn.soft', { disabled: app.mlxInstalling, onclick: () => api.call('app.installMLX') }, app.mlxInstalling && spinner(), app.mlxInstalling ? 'Installing…' : m ? 'Install Private Copy' : 'Install MLX Runtime'),
    m && !m.hasTorch && !app.mlxInstalling && button('Add GGUF Converter (PyTorch)', { onclick: () => api.call('app.installMLX', { torch: true }) }), button('Check Again', { onclick: () => api.call('app.refreshEngines') })),
  app.mlxInstalling && app.mlxLog?.length ? h('div.mono.secondary', app.mlxLog.at(-1)) : null, app.mlxError && h('div.bad-text.selectable', app.mlxError),
  field('Custom Python (optional)', text(app.customPython, async (v) => { await api.set('app.customPython', v); api.call('app.refreshEngines'); }, { placeholder: '/path/to/venv/bin/python', ...mono })),
  note('The private copy lives in ~/Library/Application Support/QuantizeAI and is about 600 MB. An existing runtime (for example Unsloth Studio’s) is reused automatically.'))];
}

function general(state, api) {
  const app = state.app || {}, hw = app.hardware || {};
  return [group('Output', field('Save quantized models to', h('span.secondary.ellipsis', app.outputRoot || '')),
    h('div.row', button('Change…', { onclick: async () => { const p = await api.pick({ kind: 'folder' }); if (p) api.set('app.outputRoot', p); } }), button('Show in Finder', { onclick: () => api.call('app.reveal', { path: app.outputRoot }) })),
    app.freeBytes != null && field('Free space', h('span.secondary', bytes(app.freeBytes)))),
  group('Hugging Face', h('input', { type: 'password', placeholder: 'Access token (only for gated models)', 'aria-label': 'Access token (only for gated models)', onchange: (e) => api.call('app.setKey', { account: 'huggingface', value: e.target.value }), value: '' }), note('Stored in your macOS Keychain.')),
  group('This PC', field('Chip', h('span.secondary', hw.chip || '')), field('Memory', h('span.secondary', `${Math.round(hw.ramGB || 0)} GB`)), field('CPU cores', h('span.secondary', `${hw.cores ?? '—'} (${hw.performanceCores ?? '—'} performance)`))),
  group('About', h('p.secondary', 'Quantize AI 1.1 — built on llama.cpp (MIT) and Apple’s mlx-lm (MIT). Quantization engines run entirely on this PC; only the planning and review prompts are sent to the AI you connect.'))];
}
