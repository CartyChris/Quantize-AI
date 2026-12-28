// The web twin of QuantizeView.swift and LadderView.swift.
import { h } from '../lib.js';
import { icon } from '../icons.js';
import { card, chip, fitChip, button, sectionTitle, metricTile, fidelityRing, formatIcon, progress, bytes, params, duration, FORMATS, fitFor, budget, spinner, tool, segmented, select, toggle, stepper, field, group, note, menu, disclosure } from '../components.js';

export const title = 'Quantize';
export const heading = (state) => state.quantize?.source?.name;
export const subtitle = (s) => { const m = s.quantize?.source; return m ? `${FORMATS[m.format] || m.format} · ${params(m.paramCount)} parameters · ${bytes(m.sizeBytes)}` : ''; };
export const toolbar = (state, api, ui) => {
  const q = state.quantize || {};
  return q.source ? [tool('plus', 'Attach a different model', () => attach(api), { disabled: q.isRunning }),
    tool('slider.horizontal.3', 'Quality, calibration and output options', () => { ui.local.options = !ui.local.options; ui.render(); }, { on: ui.local.options })] : [];
};

async function attach(api) { const url = await api.pick({ kind: 'model', title: 'Choose a GGUF file, or a folder containing an MLX or Hugging Face model' }); if (url) api.call('quantize.attach', { url }); }

export const render = (state, api, ui) => {
  const q = state.quantize || {};
  const drop = (over) => (e) => {
    e.preventDefault();
    if (over === null) { e.stopPropagation(); const f = e.dataTransfer?.files?.[0], p = f && api.pathFor(f); if (p && !q.isRunning) api.call('quantize.attach', { url: p }); }
    if (ui.local.over !== !!over) { ui.local.over = !!over; ui.render(); }
  };
  return h('div.quantize', { ondragover: drop(true), ondragleave: (e) => { if (!e.currentTarget.contains(e.relatedTarget)) drop(false)(e); }, ondrop: drop(null) },
    q.source ? [h('div.center-col', session(state, api, ui), actionBar(state, api, ui), ui.local.over && h('div.drop-hint')), ui.local.options && inspector(state, api, ui)]
      : h('div.center-col', h('div.screen', hero(state, api, ui))));
};

function hero(state, api, ui) {
  const q = state.quantize || {}, app = state.app || {}, hw = app.hardware, over = ui.local.over;
  const ai = app.aiStatus, mlx = app.mlx;
  return h('div.hero',
    h('div.readable', h('h1', 'Make any model fit your PC'),
      h('p.lead', 'Attach a GGUF file or an MLX folder. Quantize AI walks it down a ladder of sizes, measures what each step keeps, and tells you which one to run.')),
    h('div.dropzone', { class: over && 'over' },
      h('div.drop-mark', q.isInspecting ? spinner() : icon(over ? 'arrow.down' : 'square.stack.3d.down.forward.fill', 34)),
      h('div', h('h2', q.isInspecting ? 'Reading model…' : over ? 'Release to attach' : 'Drop a model here'), h('p', '.gguf file  ·  MLX folder  ·  Hugging Face safetensors folder')),
      button('Choose Model…', { kind: 'primary', symbol: 'folder', disabled: q.isInspecting, onclick: () => attach(api) })),
    q.loadError && h('div.line.bad-text', icon('exclamationmark.triangle.fill', 13), q.loadError),
    h('div.row.center',
      hw && chip(hw.summary || `${hw.chip} · ${Math.round(hw.ramGB)} GB`, 'memorychip', 'accent'),
      ai && chip(ai.text || ai.title, 'sparkles', ai.ok ? 'green' : 'orange'),
      chip(app.llama ? 'GGUF engine ready' : 'GGUF engine missing', 'shippingbox', app.llama ? 'green' : 'red'),
      chip(mlx ? `MLX ${mlx.version} ready` : app.enginesChecked ? 'MLX not installed' : 'Checking MLX…', 'cube.transparent', mlx ? 'green' : undefined)),
    app.library?.length ? h('div.col', { style: { width: '100%', 'max-width': '780px', gap: '10px' } }, sectionTitle('Already on this PC'),
      h('div.picks', app.library.slice(0, 6).map((m) => h('button.pick', { onclick: () => api.call('quantize.attach', { url: m.url }) }, formatIcon(m.format, 30),
        h('div.grow', h('b.ellipsis', m.name), h('small.ellipsis', `${m.origin} · ${bytes(m.sizeBytes)}${m.quant ? ` · ${m.quant}` : ''}`)), h('span.tertiary', icon('chevron.right', 11)))))) : null);
}

// MemoryEstimate.estimate in Models.swift, for a server that does not send the estimate with each step.
function estimate(q, step) {
  if (step.estimate) return step.estimate;
  const m = q.source; if (!m) return null;
  const weights = q.rows?.[step.label]?.metrics?.sizeBytes || Math.floor((m.paramCount || 0) * step.bpw / 8) + 6e6;
  const kv = (m.kvBytesPerToken || 0) * Math.max(512, q.context || 8192) || Math.floor(weights * 0.08);
  return { weights, total: weights + kv + 4e8 + Math.floor(weights * 0.03) };
}
const recommended = (q) => q.recommendedLabel ?? q.report?.recommended ?? q.planRecommended;
const hasResults = (q) => Object.values(q.rows || {}).some((r) => r.metrics);

function session(state, api, ui) {
  const q = state.quantize, rep = q.report;
  return h('div.session', { 'data-key': 'session' }, h('div.session-in',
    headerCard(q.source, ui),
    h('div.duo', h('div.target', targetCard(state, api)), h('div.plan', planCard(state, api, ui))),
    rep?.recommended ? resultCard(rep, api) : null,
    q.runError && card(null, h('div.line.bad-text.selectable', icon('exclamationmark.triangle.fill', 13), q.runError)),
    ladderCard(state, api, ui),
    q.aiFeed?.length ? card(null, h('div.col', h('div.line.brand-icon', icon('sparkles', 13), h('b', 'AI notes')), q.aiFeed.map((l) => h('p.secondary.selectable', l)))) : null),
    ui.local.details && details(q.source, ui));
}

function headerCard(m, ui) {
  return card(null, h('div.row', { style: { 'flex-wrap': 'nowrap', gap: '16px' } }, formatIcon(m.format, 54),
    h('div.col.grow', { style: { gap: '7px' } }, h('div.model-name.rounded.ellipsis', m.name),
      h('div.row', { style: { gap: '6px' } }, chip(FORMATS[m.format] || m.format, null, 'accent'), chip(m.architecture, 'cpu'), chip(`${params(m.paramCount)} params`, 'number'), chip(m.precisionLabel, 'dial.medium'),
        chip(`${(m.bitsPerWeight || 0).toFixed(1)} bpw`), m.layerCount > 0 && chip(`${m.layerCount} layers`, 'square.3.layers.3d'))),
    h('div.col', { style: { 'align-items': 'flex-end', gap: '2px' } }, h('div.big-size.rounded', bytes(m.sizeBytes)), h('div.small.secondary', 'original size')),
    h('button.plain', { title: 'Model details', 'aria-label': 'Model details', onclick: () => { ui.local.details = true; ui.render(); } }, icon('info.circle', 17))),
  m.isQuantized && h('div.line.secondary', { style: { 'margin-top': '10px', 'font-size': '12px' } }, icon('info.circle.fill', 13),
    `This model is already quantized (${m.precisionLabel}). Re-quantizing works, but starting from the full-precision original gives better results at every step.`));
}

function details(m, ui) {
  return h('div.popover-sheet', { onclick: (e) => { if (e.target === e.currentTarget) { ui.local.details = false; ui.render(); } } },
    h('div.sheet', { style: { width: '600px' } }, h('b', 'Model details'), h('div.mono.secondary.selectable', m.url),
      m.tensorMix?.length ? [sectionTitle('Tensor types'), m.tensorMix.slice(0, 6).map((r) => h('div.row', { style: { 'flex-wrap': 'nowrap' } }, h('b.mono', { style: { width: '70px' } }, r.type),
        h('div.grow', progress(r.params / Math.max(1, m.paramCount))), h('span.small.secondary', { style: { width: '150px', 'text-align': 'right' } }, `${r.tensors} tensors · ${params(r.params)}`)))] : null,
      sectionTitle('Metadata'),
      h('div.col.selectable', { style: { height: '260px', overflow: 'auto', gap: '5px', flex: 'none' } }, (m.details || []).map((d) => h('div.row.mono', { style: { 'flex-wrap': 'nowrap', 'align-items': 'flex-start', 'font-size': '11px' } },
        h('span.secondary', { style: { width: '230px', flex: 'none' } }, d.key), h('span.grow', String(d.value)))))));
}

function targetCard(state, api) {
  const q = state.quantize, p = state.app?.profile || {}, hw = state.app?.hardware || {}, run = q.isRunning;
  const mine = Math.abs((q.budgetGB || 0) - (p.effectiveRAM || 0)) < 1;
  const replan = (path, value) => api.set(path, value);
  const contexts = [...new Set([2048, 4096, 8192, 16384, 32768, 65536, 131072, q.context || 8192])].sort((a, b) => a - b);
  const choices = q.budgetChoices || [...new Set([8, 16, 24, 32, 48, 64, q.budgetGB || 16])].sort((a, b) => a - b);
  const labelled = (t, c) => h('div.col', { style: { gap: '4px' } }, h('div.small.secondary', t), c);
  const num = (path, value, width, title) => h('input', { type: 'number', min: 0, title, 'aria-label': title, disabled: run, style: { width }, onchange: (e) => { const v = Number(e.target.value); if (v > 0) replan(path, v); }, value: String(value ?? '') });
  return card({ fill: true }, h('div.col', { style: { gap: '10px', height: '100%' } },
    h('div.row.spread', sectionTitle('Fit target'), mine && chip('This PC', 'laptopcomputer', 'green')),
    segmented(choices.map((g) => [g, String(Math.floor(g))]), q.budgetGB, (v) => replan('quantize.budgetGB', v), run),
    h('div.secondary', { style: { 'font-size': '11.5px' } }, mine ? `Sized for the ${Math.floor(p.effectiveRAM)} GB in this ${p.effectiveChip} PC.` : `Planning for a ${Math.floor(q.budgetGB)} GB machine. This PC has ${Math.round(hw.ramGB || 0)} GB.`),
    h('div.grow'),
    h('div.row', { style: { gap: '14px', 'align-items': 'flex-end' } },
      labelled('Context', select(q.context, contexts.map((c) => [c, c % 1024 === 0 ? `${c / 1024}K tokens` : `${c} tokens`]), (v) => replan('quantize.context', v), { disabled: run, label: 'Context' })),
      q.source?.format === 'hf' && labelled('Output format', segmented([['mlx', 'MLX'], ['gguf', 'GGUF']], q.targetFormat, (v) => api.set('quantize.targetFormat', v), run)),
      labelled('Custom GB and tokens', h('div.row', { style: { gap: '5px' } }, num('quantize.budgetGB', q.budgetGB, '62px', 'Memory budget in GB'), num('quantize.context', q.context, '76px', 'Context length in tokens'))))));
}

export const PROVIDERS = [['claudeCode', 'Claude Code', 'sparkle'], ['codex', 'Codex', 'chevron.left.forwardslash.chevron.right'], ['zai', 'Z.ai Coding Plan', 'bolt.horizontal.circle'], ['openAICompatible', 'OpenAI-compatible API', 'network'],
  ['anthropicCompatible', 'Anthropic-compatible API', 'server.rack'], ['opencode', 'opencode', 'terminal'], ['gemini', 'Gemini CLI', 'diamond'], ['kimi', 'Kimi Code', 'moon.stars'], ['qwen', 'Qwen Code', 'cloud'], ['goose', 'Goose', 'bird'], ['local', 'Model loaded in Chat', 'laptopcomputer'], ['customCLI', 'Custom CLI', 'apple.terminal']];
export const activeKind = (app) => PROVIDERS.find(([k]) => k === app?.activeProvider);
export const hasAI = (app) => app?.hasClient ?? !!app?.aiStatus?.ok;

function planCard(state, api, ui) {
  const q = state.quantize, app = state.app || {}, kind = activeKind(app), ai = hasAI(app);
  const text = q.planSummary || (!ai ? 'Connect Claude Code, Codex, a Z.ai coding plan or any other AI to have a frontier model design the ladder, protect the weights that matter, and review every step. Until then, Quantize AI uses its built-in rules.'
    : `Let ${kind?.[1] || 'your AI'} design the ladder for this model and this PC: which steps to produce, which tensors to protect, and where to stop.`);
  const providers = [...PROVIDERS.map(([k, t, s]) => ({ label: t, symbol: s, checked: app.activeProvider === k, onclick: () => api.set('app.activeProvider', k) })), '-',
    { label: 'No AI (built-in rules)', onclick: () => api.set('app.activeProvider', '') }, { label: 'Provider Settings…', onclick: ui.openSettings }];
  return card({ fill: true, highlighted: !!q.planProvider }, h('div.row', { style: { 'flex-wrap': 'nowrap', 'align-items': 'flex-start', gap: '14px' } },
    h('div.orb', { class: q.isPlanning && 'pulse' }, icon('sparkles', 18)),
    h('div.col.grow',
      h('div.row', h('b', { style: { 'font-size': '15px', 'white-space': 'nowrap', 'margin-right': 'auto' } }, q.planProvider ? `Plan by ${q.planProvider}` : 'AI plan'),
        menu(ui, 'provider', { cls: 'plain', content: [icon(kind?.[2] || 'sparkles.slash', 13), kind?.[1] || 'No AI', icon('chevron.down', 10)] }, providers),
        q.planProvider && button('Reset', { disabled: q.isRunning, onclick: () => api.call('quantize.rebuildLadder') }),
        h('button.btn.soft.accent', { disabled: q.isPlanning || q.isRunning || !ai, onclick: () => api.call('quantize.planWithAI') }, q.isPlanning && spinner(), q.isPlanning ? 'Thinking…' : q.planProvider ? 'Re-plan' : 'Plan with AI')),
      h('p.selectable', { class: !q.planSummary && 'secondary' }, text),
      q.planError && h('div.line.warn-text.selectable', icon('exclamationmark.triangle.fill', 12), q.planError),
      h('input', { type: 'text', placeholder: 'What will you use this model for? e.g. coding assistant, long documents, roleplay (optional)', disabled: q.isRunning, oninput: (e) => api.set('quantize.goal', e.target.value), value: q.goal || '' }))));
}

function chart(points) {
  const W = 330, H = 170, L = 30, B = 30, T = 16, R = 16;
  const xs = points.map((p) => p.gb), lo = Math.max(0, Math.min(...points.map((p) => p.f)) - 8), hi = 104;
  const x0 = Math.min(...xs) * 0.9, x1 = Math.max(...xs) * 1.05 || 1;
  const x = (v) => L + (v - x0) / (x1 - x0 || 1) * (W - L - R), y = (v) => H - B - (v - lo) / (hi - lo) * (H - B - T);
  const sorted = [...points].sort((a, b) => a.gb - b.gb);
  const t = (tx, ty, s, anchor = 'middle', fill = 'var(--secondary)') => h('text', { x: tx, y: ty, 'text-anchor': anchor, 'font-size': 9.5, fill }, s);
  return h('svg', { width: W, height: H, viewBox: `0 0 ${W} ${H}` },
    [0, 0.5, 1].map((k) => { const v = lo + (100 - lo) * k; return h('g', h('line', { x1: L, x2: W - R, y1: y(v), y2: y(v), stroke: 'var(--line)' }), t(L - 4, y(v) + 3, String(Math.round(v)), 'end')); }),
    [x0, (x0 + x1) / 2, x1].map((v) => t(x(v), H - B + 12, v.toFixed(1))),
    h('polyline', { points: sorted.map((p) => `${x(p.gb)},${y(p.f)}`).join(' '), fill: 'none', stroke: 'var(--accent)', 'stroke-opacity': 0.5, 'stroke-width': 2 }),
    sorted.map((p) => h('g', h('circle', { cx: x(p.gb), cy: y(p.f), r: p.rec ? 6.5 : 4, fill: p.rec ? 'var(--c)' : 'var(--accent)' }), t(x(p.gb), y(p.f) - 9, p.id, 'middle', p.rec ? 'var(--text)' : 'var(--secondary)'))),
    t(W - R, H - 3, 'GB on disk', 'end'), t(2, 9, '% retained', 'start'));
}

function resultCard(report, api) {
  const rec = (report.results || []).find((r) => r.step.label === report.recommended)?.metrics;
  const points = (report.results || []).filter((r) => r.metrics && (r.metrics.aiScore ?? r.metrics.top1) != null)
    .map((r) => ({ id: r.step.label, gb: r.metrics.sizeBytes / 1e9, f: r.metrics.aiScore ?? r.metrics.top1, rec: r.step.label === report.recommended }));
  const sep = report.outputDir?.includes('\\') ? '\\' : '/';
  return card({ highlighted: true }, h('div.row', { style: { 'align-items': 'flex-start', gap: '18px' } },
    h('div.col.grow', { style: { gap: '10px', 'min-width': '260px' } },
      h('div.row.brand-icon', icon('star.circle.fill', 24), h('h2', { style: { 'font-size': '19px', color: 'var(--text)' } }, `Recommended: ${report.recommended || '—'}`)),
      report.headline && h('p', { style: { 'font-size': '14px', 'font-weight': 500 } }, report.headline),
      report.reasoning && h('p.secondary.selectable', report.reasoning),
      (report.tips || []).map((t) => h('div.line.secondary', icon('lightbulb', 13), t)),
      h('div.row', rec && button(`Chat with ${report.recommended || 'it'}`, { kind: 'primary', symbol: 'bubble.left.and.bubble.right.fill', onclick: () => api.call('chat.load', { path: rec.outputPath }) }),
        rec && button('Show in File Manager', { symbol: 'folder', onclick: () => api.call('app.reveal', { path: rec.outputPath }) }),
        button('Report', { symbol: 'doc.text', onclick: () => api.call('app.reveal', { path: `${report.outputDir}${sep}REPORT.md` }) }))),
    points.length > 1 && h('div.col', { style: { gap: '4px' } }, sectionTitle('Size vs. fidelity'), chart(points))));
}

function memBar(need, scale, budgetBytes, color, running) {
  const w = Math.min(100, 100 * need / Math.max(1, scale)), line = Math.min(99.7, 100 * budgetBytes / Math.max(1, scale));
  return h('div.membar', h('i', { style: { width: `${w}%`, background: color, opacity: running == null ? '0.9' : '0.28' } }),
    running != null && h('i', { style: { width: `${w * running}%`, background: 'var(--brand-h)' } }), h('u', { style: { left: `${line}%` } }));
}
const FIT_COLOR = { comfortable: 'var(--green)', tight: 'var(--orange)', tooBig: 'var(--red)' };
const gb = 1073741824;

function ladderCard(state, api, ui) {
  const q = state.quantize, ladder = q.ladder || [], rows = q.rows || {};
  const visible = ladder.filter((s) => ui.local.showAll || s.enabled || rows[s.label]);
  const budgetBytes = (q.budgetGB || 0) * gb;
  const scale = Math.max(budgetBytes * 1.15, Math.max(0, ...ladder.filter((s) => s.enabled).map((s) => estimate(q, s)?.total || 0)) * 1.05);
  const legend = (t, c) => h('span.legend', h('i', { style: { background: c } }), t);
  const ref = q.reference, hidden = ladder.length - visible.length;
  return h('div.card.flush',
    h('div.ladder-head', h('b', 'Ladder'), h('span.secondary.ellipsis.grow', { style: { 'font-size': '12px' } }, 'Each step is quantized from the original and saved as its own file.'),
      legend('Fits', 'var(--green)'), legend('Tight', 'var(--orange)'), legend('Too big', 'var(--red)'),
      h('span.legend', h('i', { style: { width: '1.5px', height: '11px', 'border-radius': 0, background: 'var(--secondary)' } }), `${Math.floor(q.budgetGB || 0)} GB`)),
    ref && q.referenceLabel && !ladder.some((s) => s.label === q.referenceLabel) && h('div.rung', h('div.rung-row',
      h('div.rung-mark.secondary', icon('flag.checkered.circle.fill', 20)), h('div.rung-name', h('b.rounded', 'Original'), h('small', `${q.referenceLabel} · reference`)),
      h('div.rung-bar', memBar(ref.memoryBytes ?? ref.sizeBytes, scale, budgetBytes, 'var(--secondary)')),
      h('div.rung-size.rounded', bytes(ref.sizeBytes)), h('div.rung-fit', fitChip(ref.fit)),
      h('div.rung-tail', ref.perplexity != null && h('span', `ppl ${ref.perplexity.toFixed(2)}`), ref.tokensPerSecond != null && h('span', `${ref.tokensPerSecond.toFixed(0)} tok/s`)), h('div.rung-chev'))),
    visible.map((s) => rung(state, api, ui, s, scale)),
    (hidden > 0 || ui.local.showAll) && h('button.plain.ladder-more', { onclick: () => { ui.local.showAll = !ui.local.showAll; ui.render(); } },
      icon(ui.local.showAll ? 'chevron.up' : 'chevron.down', 12), ui.local.showAll ? 'Hide unused steps' : `Show ${hidden} more step${hidden === 1 ? '' : 's'}`));
}

function rung(state, api, ui, s, scale) {
  const q = state.quantize, row = q.rows?.[s.label], m = row?.metrics, est = estimate(q, s);
  const fit = m?.fit || (est && fitFor(est.total, q.budgetGB)), rec = recommended(q) === s.label, running = row?.state === 'running', open = ui.local.expanded === s.label;
  const big = (name, color) => h('span', { style: { color, display: 'grid' } }, icon(name, 20));
  const mark = running ? spinner() : row?.state === 'done' ? big('checkmark.circle.fill', 'var(--green)') : row?.state === 'failed' ? big('xmark.circle.fill', 'var(--red)')
    : row?.state === 'skipped' ? big('forward.end.circle', 'var(--tertiary)') : row?.state === 'pending' && q.isRunning ? big('circle.dotted', 'var(--tertiary)')
    : h('button', { class: s.enabled && 'on', disabled: q.isRunning, title: s.enabled ? 'Skip this step' : 'Include this step', 'aria-label': s.enabled ? 'Skip this step' : 'Include this step',
      onclick: (e) => { e.stopPropagation(); api.set(`quantize.ladder.${q.ladder.indexOf(s)}.enabled`, !s.enabled); } }, icon(s.enabled ? 'checkmark.circle.fill' : 'circle', 20));
  const custom = s.tokenEmbeddingType || s.outputTensorType || s.overrides?.length || s.groupSize;
  const f = m?.aiScore ?? m?.top1;
  const tail = m && f != null ? [h('div', h('div', m.aiScore != null ? 'AI score' : 'retained'), m.tokensPerSecond != null && h('div', `${m.tokensPerSecond.toFixed(0)} tok/s`)), fidelityRing(f, 34)]
    : m?.isReference ? chip('Reference', 'flag.checkered') : s.needsImatrix ? h('span.tertiary', 'imatrix') : null;
  return h('div.rung', { class: [rec && 'rec', !s.enabled && !row && 'off'].filter(Boolean).join(' ') || false },
    h('div.rung-row', { onclick: () => { ui.local.expanded = open ? null : s.label; ui.render(); } },
      h('div.rung-mark', mark),
      h('div.rung-name', h('b.rounded', s.label, rec && h('span.brand-icon', { title: 'Recommended for this budget' }, icon('star.fill', 11)), (s.fromAI || custom) && h('span', { title: 'Customised by AI', style: { color: 'var(--c)' } }, icon('sparkles', 11))),
        h('small.ellipsis', `${s.quality} · ${(m?.bpw || s.bpw).toFixed(2)} bpw`)),
      h('div.rung-bar', memBar(est?.total || 0, scale, q.budgetGB * gb, FIT_COLOR[fit] || 'var(--secondary)', running ? row.fraction || 0 : null),
        running && row.note ? h('div.rung-note.ellipsis', row.note) : row?.note && ['failed', 'skipped'].includes(row.state) ? h('div.rung-note', { class: row.state === 'failed' && 'bad-text' }, row.note) : null),
      h('div.rung-size.rounded', { class: !m && 'secondary' }, m?.sizeBytes > 0 ? bytes(m.sizeBytes) : `~${bytes(est?.weights)}`),
      h('div.rung-fit', fitChip(fit)), h('div.rung-tail', tail),
      h('button.rung-chev', { 'aria-label': `Details for ${s.label}`, 'aria-expanded': String(open) }, icon(open ? 'chevron.down' : 'chevron.right', 11))),
    open && detail(state, api, ui, s, m, est));
}

function detail(state, api, ui, s, m, est) {
  const q = state.quantize, ctx = `${Math.floor((q.context || 0) / 1024)}K`, c = 'accent';
  const out = [h('p.secondary', s.rationale)];
  if (s.tokenEmbeddingType || s.outputTensorType || s.overrides?.length || s.groupSize) out.push(h('div.row',
    s.tokenEmbeddingType && chip(`embeddings → ${s.tokenEmbeddingType}`, 'shield.lefthalf.filled', c), s.outputTensorType && chip(`output → ${s.outputTensorType}`, 'shield.lefthalf.filled', c),
    s.groupSize && chip(`group size ${s.groupSize}`, null, c), (s.overrides || []).map((o) => chip(`${o.pattern.replaceAll('\\', '')} → ${s.format === 'gguf' ? o.type : `${o.type}-bit`}`, 'shield.lefthalf.filled', c))));
  const tint = (v) => (v >= 93 ? 'good-text' : v >= 65 ? 'warn-text' : 'bad-text');
  if (m) {
    out.push(h('div.rtiles',
      metricTile('On disk', bytes(m.sizeBytes), `${(m.bpw || 0).toFixed(2)} bits per weight`),
      metricTile('In memory', bytes(m.memoryBytes ?? m.sizeBytes), `with ${ctx} context`, { comfortable: 'good-text', tight: 'warn-text', tooBig: 'bad-text' }[m.fit]),
      m.top1 != null && metricTile('Same top token', `${m.top1.toFixed(1)}%`, 'vs. reference', tint(m.top1)),
      m.kld != null && metricTile('KL divergence', m.kld.toFixed(4), 'lower is better'),
      m.perplexity != null && metricTile('Perplexity', m.perplexity.toFixed(2), q.reference?.perplexity != null ? `reference ${q.reference.perplexity.toFixed(2)}` : null),
      m.tokensPerSecond != null && metricTile('Speed', `${m.tokensPerSecond.toFixed(0)} tok/s`, 'on this PC'),
      m.aiScore != null && metricTile('AI score', `${m.aiScore.toFixed(0)} / 100`, m.aiVerdict, tint(m.aiScore)),
      metricTile('Quantized in', duration(m.quantSeconds || 0), m.retried ? 'after one AI retry' : null)));
    if (m.aiSummary) out.push(h('div.line.selectable', icon('sparkles', 13), m.aiSummary));
    if (m.probes?.length) out.push(disclosure(ui, `probes-${s.label}`, `Capability probes (${m.probes.length})`, m.probes.map((a) => {
      const ref = q.reference?.probes?.find((r) => r.prompt === a.prompt);
      const box = (t, x) => h('div.answer', h('small', t), h('div', x ? x.slice(0, 900) : '(no answer)'));
      return h('div.col', { style: { gap: '5px' } }, h('div.row', chip(a.category, null, c), h('b', a.prompt)), h('div.answers', box('This step', a.answer), ref && box('Reference', ref.answer)));
    })));
    const act = (method) => () => api.call(method, { url: m.outputPath, name: m.outputPath.split(/[\\/]/).pop().replace(/\.[^.]+$/, '') });
    out.push(h('div.row', button('Chat', { symbol: 'bubble.left.fill', tint: 'accent', onclick: () => api.call('chat.load', { path: m.outputPath }) }),
      button('Show in File Manager', { symbol: 'folder', onclick: () => api.call('app.reveal', { path: m.outputPath }) }),
      s.format === 'gguf' && button('Add to Ollama', { symbol: 'plus.circle', onclick: act('app.addToOllama') }),
      button('Add to LM Studio', { symbol: 'plus.circle', onclick: () => api.call('app.linkIntoLMStudio', { url: m.outputPath, name: q.source?.name || 'model' }) })));
  } else if (est) {
    out.push(h('div.rtiles', metricTile('Estimated size', bytes(est.weights)), metricTile('Estimated memory', bytes(est.total), `weights + ${ctx} context`),
      metricTile('Saves', q.source ? `${(Math.max(0, 1 - est.weights / Math.max(1, q.source.sizeBytes)) * 100).toFixed(0)}%` : '—', 'vs. original')));
  }
  return h('div.rung-detail', out);
}

function actionBar(state, api, ui) {
  const q = state.quantize, app = state.app || {}, root = app.outputRoot || '';
  if (q.isRunning) {
    const since = q.startedAt ? (Date.now() - Date.parse(q.startedAt)) / 1000 : null;
    if (!ui.local.tick) ui.local.tick = setTimeout(() => { ui.local.tick = null; ui.render(); }, 1000);
    return h('div.action-bar', spinner(), h('div.col.grow', { style: { gap: '2px' } }, h('b.ellipsis', q.phase || ''),
      h('div.row.secondary', { style: { 'font-size': '11.5px', gap: '6px' } }, q.prepTitle && [h('span', q.prepTitle), q.prepFraction != null && h('span', `${Math.floor(q.prepFraction * 100)}%`), h('span', '·')], since != null && h('span', duration(Math.max(0, Math.floor(since)))))),
      h('button.btn.primary.destructive', { onclick: () => api.call('quantize.cancel') }, icon('stop.fill', 14), 'Stop'));
  }
  const on = (q.ladder || []).filter((s) => s.enabled), count = on.length;
  const total = on.reduce((t, s) => t + Math.floor((q.source.paramCount || 0) * s.bpw / 8) + 6e6, 0);
  const ready = q.targetFormat === 'gguf' && q.source.format === 'gguf' ? !!app.llama : !!app.mlx;
  const free = app.freeBytes;
  const summary = !ready ? [h('div.line.warn-text', icon('exclamationmark.triangle.fill', 13), h('b', 'This model needs the MLX runtime')), h('button.plain.small.brand-icon', { onclick: ui.openSettings }, 'Install it in Settings → Engines')]
    : q.finishedAt && q.startedAt && hasResults(q) ? [h('b', `Finished in ${duration((Date.parse(q.finishedAt) - Date.parse(q.startedAt)) / 1000)}`), h('div.secondary.ellipsis', `Saved to ${root}`)]
    : [h('b', `${count} step${count === 1 ? '' : 's'} · about ${bytes(total)} on disk`), free != null && total > free
      ? h('div.line.warn-text', icon('externaldrive.badge.exclamationmark', 12), `Only ${bytes(free)} free — steps that do not fit will be skipped`) : h('div.secondary.ellipsis', `Each step is saved separately in ${root}`)];
  return h('div.action-bar', h('div.col.grow', { style: { gap: '2px', 'align-items': 'flex-start' } }, summary),
    q.report && button('Open Folder', { symbol: 'folder', onclick: () => api.call('app.reveal', { path: q.report.outputDir }) }),
    button(hasResults(q) ? 'Run Again' : `Quantize ${count} Step${count === 1 ? '' : 's'}`, { kind: 'primary', symbol: 'play.fill', disabled: !count || q.isPlanning || !ready, onclick: () => api.call('quantize.start') }));
}

function inspector(state, api, ui) {
  const q = state.quantize, app = state.app || {}, ai = hasAI(app), off = q.isRunning;
  const set = (k) => (v) => api.set(`quantize.${k}`, v);
  const sw = (label, k, disabled) => toggle(label, q[k], set(k), { disabled: off || disabled, sw: true });
  const pick = async (opts, path) => { const p = await api.pick(opts); if (p) api.set(path, p); };
  return h('aside.inspector', { 'data-key': 'inspector' },
    group('Quality checks', sw('Measure fidelity', 'measureQuality'), note('Compares each step’s next-token predictions with the original (KL divergence and top-token agreement).'),
      sw('Capability probes', 'runProbes'), note('Asks every step the same reasoning, math, code and instruction questions.'),
      sw('AI review of each step', 'aiJudge', !ai), note('Your connected AI scores what each step retained and can retry a step with protective overrides.')),
    group('Quality cliff', sw('Stop when quality collapses', 'stopOnCliff'), q.stopOnCliff && [field('Stop below', `${Math.floor(q.cliff ?? 60)}% agreement`),
      h('input', { type: 'range', min: 30, max: 95, step: 5, disabled: off, 'aria-label': 'Stop below', onchange: (e) => set('cliff')(Number(e.target.value)), value: String(q.cliff ?? 60) })]),
    q.targetFormat === 'gguf' && group('Importance matrix', sw('Use importance matrix', 'useImatrix'), note('Learns which weights matter most before quantizing. Required for IQ steps, and improves every step at 4 bits and below.'),
      sw('AI-written calibration text', 'aiCalibration', !ai), field('Calibration file', h('span.secondary.ellipsis', q.calibrationFile?.split(/[\\/]/).pop() || 'Built-in'),
        button('Choose…', { disabled: off, onclick: () => pick({ kind: 'file' }, 'quantize.calibrationFile') }), q.calibrationFile && button('Reset', { onclick: () => set('calibrationFile')(null) }))),
    group('Performance', stepper(`CPU threads: ${q.threads ?? 1}`, q.threads ?? 1, 1, Math.max(1, app.hardware?.cores || 64), 1, set('threads'))),
    group('Output', field('Folder', h('span.secondary.ellipsis', app.outputRoot || '')), button('Change Folder…', { disabled: off, onclick: () => pick({ kind: 'folder' }, 'app.outputRoot') })));
}
