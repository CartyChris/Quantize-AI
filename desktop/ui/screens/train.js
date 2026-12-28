// The web twin of TrainView.swift (Train, Live run, History, Code Gym).
import { h } from '../lib.js';
import { icon } from '../icons.js';
import { card, chip, button, metricTile, fidelityRing, formatIcon, sectionTitle } from '../components.js';
import * as k from '../studio-kit.js';

export const title = 'Train';
export const subtitle = (state) => ((state.train?.method ?? 'code') === 'code' ? 'Verified coding practice: every answer is run before it is learned' : 'A frontier model teaches your local model');

const hasAI = (state) => !!state.app?.aiStatus?.ok;
const teacherTitles = (state) => k.teacherTitles(state.app);
const datasetOf = (t) => (t.datasets || []).find((d) => d.id === t.selectedDataset) ?? t.dataset ?? null;
const lossCount = (run) => run.loss?.length || 0;

export function render(state, api, ui) {
  if (!document.querySelector('[data-key="train-page"]')) api.call('train.refresh');
  const t = state.train || {}, method = t.method ?? 'code';
  return h('div.page.studio', { 'data-key': 'train-page' },
    h('div.two', studentCard(state, api, ui, t), method === 'code' ? gymBankCard(state, api, ui, t) : datasetCard(state, api, ui, t)),
    methodCard(state, api, ui, t, method),
    (t.busy || t.liveLoss?.length || t.before) && liveRunCard(t),
    method === 'code' && t.gymRounds?.length ? card(null, gymRoundsTable(t.gymRounds)) : null,
    t.error && card(null, k.warning(t.error, 13)),
    runHistory(state, api, ui));
}

const stepHead = (n, name, sub) => h('div.step-head', h('span.num', String(n)), h('div', h('b', name), h('small', sub)));

function studentCard(state, api, ui, t) {
  const m = t.student;
  return card({ fill: true },
    stepHead(1, 'Student', 'The local model that learns'),
    m ? [
      h('div.row', { style: { gap: '12px', 'flex-wrap': 'nowrap' } }, formatIcon(m.format, 40),
        h('div.col.grow', { style: { gap: '3px' } }, h('b.ellipsis', { style: { 'font-size': '14px' } }, m.name),
          h('div.row', { style: { gap: '5px' } }, chip(k.FORMATS[m.format] || m.format, null, 'accent'), chip(`${k.fmt.params(m.paramCount)} params`), chip(m.precisionLabel || '')))),
      m.format === 'gguf' && [
        h('div.icon-line.note', icon('info.circle', 13), h('span', 'A GGUF file can be coached (its system prompt), but training its weights needs the model\'s MLX or Safetensors version. Train that, then quantize the result back to GGUF.')),
        h('div', button('Find the MLX Version', { symbol: 'sparkle.magnifyingglass', tint: 'accent', onclick: () => findTrainable(state, api, ui, m) })),
      ],
    ] : k.note('Pick the model you want to improve. MLX and Safetensors models can be fine-tuned; any model can be coached.', 'big'),
    h('span.grow'),
    k.modelMenu(state, api, m ? 'Change' : 'Choose Student', 'graduationcap', (url) => api.call('train.setStudent', { url }), { disabled: t.busy }));
}

// "Qwen2.5-Coder-7B-Instruct-Q4_K_M" → "Qwen2.5-Coder-7B-Instruct", then search Discover for an MLX build.
function findTrainable(state, api, ui, m) {
  let name = (state.app?.library || []).find((x) => x.url === m.url)?.name?.split(':')[0] ?? String(m.url).split(/[\\/]/).pop().replace(/\.[^.]+$/, '');
  if (name.startsWith('sha256-')) name = m.name;
  name = name.replace(/[-_.](i?q\d.*|f16|bf16|fp16|gguf|ud-.*)$/i, '');
  const set = k.setter(state, api, ui);
  set('discover.format', 'mlx'); set('discover.query', name);
  api.call('discover.search');
  k.go(state, api, ui, 'discover');
}

async function pickFiles(api) {
  const got = await api.pick({ kind: 'file', multiple: true, title: 'Choose JSONL training files, or documents and code for the teacher to turn into examples' });
  if (got) api.call('train.addFiles', { urls: [].concat(got) });
}

function datasetCard(state, api, ui, t) {
  const set = k.setter(state, api, ui), datasets = t.datasets || [], d = datasetOf(t), goal = t.newGoal || '';
  const trainCount = t.trainCount ?? 24, evalCount = t.evalCount ?? 6, teachers = teacherTitles(state);
  const names = !teachers.length ? 'AI' : teachers.length > 2 ? `${teachers.length} Teachers` : teachers.join(' & ');
  const eligible = (state.app?.providers || []).filter((p) => p.ok && state.app?.providerHealth?.[p.kind] !== false);
  const kinds = state.app?.teacherKinds || [], open = !!ui.local.sources;
  const importMine = (text) => button(text, { symbol: 'doc.badge.plus', disabled: t.busy, onclick: () => pickFiles(api) });
  return card({ fill: true },
    stepHead(2, 'Lessons', 'Golden traces written by the teacher, plus your own data'),
    datasets.length ? [
      k.select(datasets.map((x) => [x.id, `${x.name} — ${x.trainCount} train / ${x.evalCount} held out`]), t.selectedDataset, (v) => { set('train.selectedDataset', v); api.call('train.refresh'); }, { disabled: t.busy, title: 'Lessons' }),
      d && [k.note(d.goal, 'clamp2'),
        h('div.row', button('12 More', { symbol: 'plus', disabled: t.busy || !hasAI(state), onclick: () => api.call('train.extendDataset', { by: 12 }) }),
          importMine('Add My Data'), button('Review', { symbol: 'eye', onclick: () => k.go(state, api, ui, 'brain') }))],
      h('hr.divider'),
    ] : null,
    k.area(goal, (v) => set('train.newGoal', v), { placeholder: 'New lessons: what should the model get better at?', key: 'newGoal' }),
    h('div.controls',
      k.stepper(`${trainCount} to learn from`, trainCount, (v) => set('train.trainCount', v), { min: 4, max: 2000, step: trainCount >= 100 ? 50 : 4 }),
      k.stepper(`${evalCount} held out`, evalCount, (v) => set('train.evalCount', v), { min: 0, max: 200, step: 2 })),
    h('button.disclose', { class: open && 'open', 'aria-expanded': String(open), onclick: () => { ui.local.sources = !open; ui.render(); } }, icon('chevron.right', 10), h('span', 'More sources')),
    open && h('div.stack',
      h('div.row', { style: { 'flex-wrap': 'nowrap' } },
        k.field(t.hfDataset, (v) => set('train.hfDataset', v), { placeholder: 'Hugging Face dataset, e.g. openai/gsm8k', key: 'hfDataset' }),
        k.field(t.hfLimit ?? 200, (v) => set('train.hfLimit', v), { number: true, width: 60, key: 'hfLimit' }),
        button('Import', { disabled: t.busy || !(t.hfDataset || '').includes('/'), onclick: () => api.call('train.importHuggingFace') })),
      h('b.secondary.small', 'Teachers'),
      h('div.grid', { style: { 'grid-template-columns': 'repeat(auto-fill,minmax(130px,1fr))', gap: '4px' } },
        eligible.map((p) => k.toggle(p.title, kinds.includes(p.kind), (on) => set('app.teacherKinds', [...kinds.filter((x) => x !== p.kind), ...(on ? [p.kind] : [])]), { checkbox: true }))),
      k.note('Pick several and they share the work. Providers’ terms can limit training other models on their output; check yours before you publish a model trained this way.', 'faint')),
    h('div.row',
      button(`Have ${names} Write Them`, { symbol: 'sparkles', tint: 'accent', disabled: t.busy || !hasAI(state) || !goal.trim(), onclick: () => api.call('train.buildDataset') }),
      !datasets.length && importMine('Import My Data')));
}

function methodCard(state, api, ui, t, method) {
  const set = k.setter(state, api, ui), m = t.student, canTune = !!m && m.format !== 'gguf', cfg = t.config || {};
  const conf = (key, v) => set('train.config.' + key, v);
  const labelled = (text, input) => h('div.row', { style: { gap: '6px', 'flex-wrap': 'nowrap' } }, h('span', text), input);
  let body;
  if (method === 'code') body = gymSettings(state, api, ui, t);
  else if (method === 'coach') {
    const rounds = t.coachRounds ?? 3;
    body = [k.note('No weights change. The teacher studies the student’s weakest answers and rewrites its system prompt, round after round, keeping the version that scores best. Works on every model, including heavily quantized GGUF files; the winning prompt is applied automatically in Chat.', 'big'),
      h('div', k.stepper(`${rounds} coaching round${rounds === 1 ? '' : 's'}`, rounds, (v) => set('train.coachRounds', v), { min: 1, max: 10, disabled: t.busy }))];
  } else {
    const rounds = t.campaignRounds ?? 3, per = t.tracesPerRound ?? 24, auto = cfg.autoIters ?? true, layers = cfg.numLayers ?? 8;
    body = [
      method === 'campaign' ? [
        k.note('A self-improving loop: find the weakest skills, have the teachers write lessons for exactly those, train, grade, and keep only what really improved. Repeat. The held-out questions never reach the teachers.', 'big'),
        h('div.controls', k.stepper(`${rounds} rounds`, rounds, (v) => set('train.campaignRounds', v), { min: 1, max: 20, disabled: t.busy }),
          k.stepper(`${per} new lessons each`, per, (v) => set('train.tracesPerRound', v), { min: 4, max: 400, step: 4, disabled: t.busy })),
      ] : k.note('Trains a LoRA adapter on the golden traces, checks held-out tasks before and after with the teacher grading, keeps the best checkpoint, and saves a new standalone model only if it actually improved. Code answers with a check are really run, in a locked-down sandbox.', 'big'),
      h('div.controls',
        k.toggle('Auto length', auto, (v) => conf('autoIters', v), { disabled: t.busy }),
        !auto && labelled('Iterations', k.field(cfg.iters ?? 200, (v) => conf('iters', v), { number: true, width: 70, key: 'iters', disabled: t.busy })),
        labelled('Batch', k.field(cfg.batchSize ?? 2, (v) => conf('batchSize', v), { number: true, width: 46, key: 'batch', disabled: t.busy })),
        labelled('Blocks trained', k.field(layers, (v) => conf('numLayers', v), { number: true, width: 46, key: 'layers', disabled: t.busy })),
        m?.layerCount && layers !== m.layerCount ? k.link(`All ${m.layerCount}`, () => conf('numLayers', m.layerCount), t.busy) : null,
        labelled('Learning rate', k.field(sci(cfg.learningRate ?? 1e-4), (v) => conf('learningRate', v), { number: true, width: 74, key: 'rate', disabled: t.busy })),
        k.select([['lora', 'LoRA'], ['dora', 'DoRA'], ['full', 'Full']], cfg.fineTuneType ?? 'lora', (v) => conf('fineTuneType', v), { width: 84, disabled: t.busy, title: 'Fine-tune type' })),
      !canTune && m ? h('div.warn-line', { style: { 'font-size': '11.5px' } }, icon('exclamationmark.triangle.fill', 12), h('span', 'This student is a GGUF file — switch to “Coach the prompt”, or choose its MLX/Safetensors original.')) : null,
    ];
  }
  const d = datasetOf(t), plan = t.gymPlan;
  const startLabel = { code: 'Start Code Gym', coach: 'Start Coaching', campaign: 'Start Campaign' }[method] || 'Start Training';
  const off = method === 'code' ? !canTune || (plan ? !plan.fits && !plan.needsQLoRA : true)
    : !m || !d || (method !== 'coach' && !canTune) || (method !== 'finetune' && !hasAI(state));
  return card(null, h('div.stack.wide',
    h('div.row.spread', stepHead(3, 'Method', 'How the lessons reach the model'),
      k.segmented([['code', 'Code Gym'], ['finetune', 'Fine-tune'], ['campaign', 'Campaign'], ['coach', 'Coach the prompt']], method, (v) => set('train.method', v), { width: 440, disabled: t.busy })),
    body,
    h('div.row', { style: { 'flex-wrap': 'nowrap' } },
      t.busy ? [k.spinning(), h('div.col.grow', { style: { gap: '1px' } }, h('b.ellipsis', t.stage), h('div.note.ellipsis', t.note)),
        button('Stop', { kind: 'primary', tint: 'destructive', symbol: 'stop.fill', onclick: () => api.call('train.cancel') })]
        : [h('span.secondary.grow', { style: { 'font-size': '12px' } }, readiness(state, t, method, d)),
          button(startLabel, { kind: 'primary', symbol: 'play.fill', disabled: off, onclick: () => api.call(method === 'code' ? 'train.startGym' : 'train.start') })]),
    t.busy && t.progress != null ? h('div.bar', h('div', { style: { width: `${Math.round(t.progress * 100)}%` } })) : null));
}

const sci = (v) => Number(v).toExponential().replace('e+', 'E').replace('e', 'E');

function readiness(state, t, method, d) {
  if (!t.student) return 'Choose a student model.';
  if (method === 'code') {
    const teachers = teacherTitles(state), gym = t.gym || {};
    return teachers.length ? `Teacher: ${teachers.join(' + ')} · ${gym.rounds ?? 3} rounds × ${gym.newTasksPerRound ?? 24} exercises` : 'No teacher connected: the student learns only from its own correct attempts.';
  }
  if (!d) return 'Create or choose lessons.';
  if (!d.evalCount) return `${d.trainCount} lessons, no held-out tasks — results will not be scored.`;
  return `${d.trainCount} lessons · ${d.evalCount} held-out tasks graded by ${state.app?.activeKindTitle || 'no teacher'}.`;
}

function gymSettings(state, api, ui, t) {
  const set = k.setter(state, api, ui), gym = t.gym || {}, tr = gym.train || {}, plan = t.gymPlan, dis = t.busy;
  const g = (key, v) => set('train.gym.' + key, v);
  const rounds = gym.rounds ?? 3, tasks = gym.newTasksPerRound ?? 24, samples = gym.samples ?? 4, exam = gym.teacherExam ?? 24;
  const input = (text, key, value, width) => h('div.row', { style: { gap: '6px', 'flex-wrap': 'nowrap' } }, h('span', text),
    k.field(value, (v) => g('train.' + key, v), { number: true, width, key: 'gym-' + key, disabled: dis }));
  return h('div.stack',
    k.note('Each round the teacher writes new programming exercises with hidden tests. The student tries every one several times, and every attempt is actually run. Answers that pass are learned as they are; where the student failed every time, the teacher writes the answer and it must pass the tests too. Then the student is fine-tuned on everything verified so far, optionally preference-trained to favour its correct attempts over its wrong ones, and a held-out exam it never trains on decides whether the round is kept.', 'big'),
    h('div.controls',
      k.stepper(`${rounds} round${rounds === 1 ? '' : 's'}`, rounds, (v) => g('rounds', v), { min: 1, max: 20, disabled: dis }),
      k.stepper(`${tasks} exercises each`, tasks, (v) => g('newTasksPerRound', v), { min: 0, max: 400, step: 8, disabled: dis }),
      k.stepper(`${samples} attempt${samples === 1 ? '' : 's'} per exercise`, samples, (v) => g('samples', v), { min: 1, max: 16, disabled: dis })),
    h('div.controls',
      h('div.row', { title: 'After fine-tuning, teach the model to prefer its correct attempts over its incorrect ones. Kept only if the exam improves.' }, h('span', 'Preference training'),
        k.select([['off', 'Off'], ['orpo', 'ORPO'], ['dpo', 'DPO']], gym.preference ?? 'orpo', (v) => g('preference', v), { width: 130, disabled: dis, title: 'Preference training' })),
      k.stepper(`Exam: 36 built in + ${exam} by the teacher`, exam, (v) => g('teacherExam', v), { min: 0, max: 200, step: 12, disabled: dis })),
    h('div.controls',
      input('Learning rate', 'learningRate', sci(tr.learningRate ?? 2e-5), 74), input('Blocks trained', 'numLayers', tr.numLayers ?? 16, 46),
      input('Batch', 'batchSize', tr.batchSize ?? 4, 40), input('Max length', 'maxSeqLength', tr.maxSeqLength ?? 1536, 60),
      h('div.row', { title: 'When the student has correct answers of its own, at most this share of the training set comes from the teacher or references. Its own answers change it least.' }, h('span', 'Teacher share'),
        k.select([[0.25, '25%'], [0.5, '50%'], [0.75, '75%'], [1, 'All']], gym.teacherShare ?? 0.5, (v) => g('teacherShare', v), { width: 100, disabled: dis, title: 'Teacher share' })),
      h('div', { title: 'Large models train on a 4-bit copy (QLoRA) so they fit in memory.' }, k.toggle('4-bit copy when needed', gym.autoQLoRA ?? true, (v) => g('autoQLoRA', v), { disabled: dis }))),
    h('div.icon-line.note', icon('chart.line.uptrend.xyaxis', 13), h('span', 'Gains depend on the student. In our own tests a 0.5B model did not improve on the held-out exam in any of three set-ups (the exam gate kept the original each time). Start with a 1.5B model or larger, and keep the gate on.')),
    plan && h('div.icon-line.note', { class: !(plan.fits || plan.needsQLoRA) && 'red' }, icon(plan.fits || plan.needsQLoRA ? 'memorychip' : 'exclamationmark.triangle.fill', 13), h('span', plan.advice)),
    !teacherTitles(state).length && h('div.icon-line.note.orange', icon('info.circle', 13), h('span', 'No teacher is connected, so only the student\'s own correct attempts are learned and no new exercises are written. Connect Claude Code, Codex or any API in Settings for the full loop.')));
}

function gymBankCard(state, api, ui, t) {
  // The server sends only the exercise count; the rest is known when the gym's traces are the ones loaded (or there are none).
  const b = t.gymBank || {}, exercises = b.exercises ?? t.gymTaskCount ?? 0, loaded = t.selectedDataset === 'code-gym', local = ui.local;
  const list = loaded ? (t.traces || []).filter((x) => x.source?.endsWith(':verified')) : null;
  const verified = b.verified ?? list?.length ?? (exercises ? null : 0), own = b.own ?? list?.filter((x) => x.source.startsWith('self')).length ?? (exercises ? null : 0);
  local.hfID ??= 'google-research-datasets/mbpp'; local.hfLimit ??= 200;
  return card({ fill: true },
    stepHead(2, 'Practice', 'Exercises with hidden tests, kept in the Brain'),
    h('div.tiles', metricTile('Exercises', String(exercises), b.solvedAlone != null || !exercises ? `${b.solvedAlone ?? 0} solved alone` : null),
      metricTile('Verified answers', String(verified ?? '—'), verified != null ? `${own} its own · ${verified - own} teacher's` : null), metricTile('Exam', String(b.exam ?? 36), 'never trained on')),
    h('span.grow'),
    h('div.row', { style: { gap: '6px', 'flex-wrap': 'nowrap' } },
      k.field(local.hfID, (v) => { local.hfID = v; ui.render(); }, { placeholder: 'Coding dataset with tests', key: 'codingID' }),
      k.field(local.hfLimit, (v) => { local.hfLimit = v; ui.render(); }, { number: true, width: 52, key: 'codingLimit' }),
      button('Import', { disabled: t.busy || !local.hfID.includes('/'), title: 'Rows with tests (MBPP, HumanEval and similar) become exercises. Each one is checked first: its solution must pass and an empty stub must fail. No teacher needed.',
        onclick: () => api.call('train.importCodingTasks', { id: local.hfID.trim(), limit: local.hfLimit }) })),
    h('div.row', { style: { 'flex-wrap': 'nowrap' } },
      button('Review in Brain', { symbol: 'eye', onclick: () => { k.setter(state, api, ui)('train.selectedDataset', 'code-gym'); api.call('train.refresh'); k.go(state, api, ui, 'brain'); } }),
      h('div.note.faint.clamp2', 'Teachers’ terms can limit training on their output. Check yours before publishing a model.')));
}

// Swift Charts stand-in: training loss as a monotone curve, held-out loss dashed with points.
function lossChart(train, val) {
  const W = 600, H = 150, R = 34, B = 16, all = [...train, ...val];
  const maxX = Math.max(1, ...all.map((p) => p.iter)), top = Math.max(1e-9, ...all.map((p) => p.loss));
  const raw = top / 3, mag = 10 ** Math.floor(Math.log10(raw)), step = [1, 2, 2.5, 5, 10].find((s) => s * mag >= raw) * mag, maxY = Math.ceil(top / step) * step;
  const x = (v) => (v / maxX) * (W - R), y = (v) => (H - B) - (v / maxY) * (H - B - 6);
  const curve = (pts) => {
    const p = pts.map((q) => [x(q.iter), y(q.loss)]);
    if (p.length < 2) return '';
    const d = p.slice(1).map((q, i) => (q[1] - p[i][1]) / (q[0] - p[i][0] || 1));
    const m = p.map((_, i) => (i === 0 ? d[0] : i === p.length - 1 ? d[i - 1] : d[i - 1] * d[i] <= 0 ? 0 : 2 / (1 / d[i - 1] + 1 / d[i])));
    return `M${p[0]}` + p.slice(1).map((q, i) => { const dx = (q[0] - p[i][0]) / 3; return ` C${p[i][0] + dx},${p[i][1] + m[i] * dx} ${q[0] - dx},${q[1] - m[i + 1] * dx} ${q}`; }).join('');
  };
  const ticks = (n) => Array.from({ length: n + 1 }, (_, i) => i);
  const axis = { 'font-size': 10, fill: 'var(--secondary)' };
  return h('svg.loss', { viewBox: `0 0 ${W} ${H}`, width: '100%', height: H, role: 'img', 'aria-label': 'Training loss chart' },
    ticks(Math.round(maxY / step)).map((i) => [h('line', { x1: 0, x2: W - R, y1: y(i * step), y2: y(i * step), stroke: 'var(--line)' }), h('text', { x: W - R + 5, y: y(i * step) + 3, ...axis }, String(+(i * step).toPrecision(3)))]),
    ticks(4).map((i) => h('text', { x: x(maxX * i / 4), y: H - 2, 'text-anchor': i === 0 ? 'start' : 'middle', ...axis }, String(Math.round(maxX * i / 4)))),
    h('path', { d: curve(train), fill: 'none', stroke: 'var(--accent)', 'stroke-width': 2 }),
    h('path', { d: curve(val), fill: 'none', stroke: 'var(--orange)', 'stroke-width': 2, 'stroke-dasharray': '4 3' }),
    val.map((p) => h('circle', { cx: x(p.iter), cy: y(p.loss), r: 3, fill: 'var(--orange)' })));
}

function liveRunCard(t) {
  const loss = t.liveLoss || [], before = t.before?.score, after = t.after?.score, a = t.after ?? t.before, code = t.method === 'code' || !t.method;
  const executed = a?.executed ?? a?.items?.filter((i) => i.passed != null).length, working = a?.working ?? a?.items?.filter((i) => i.passed === true).length;
  const score = (name, v) => h('div.col.center', { style: { 'align-items': 'center', gap: '4px' } },
    v != null ? fidelityRing(v, 64) : h('div', { style: { width: '64px', height: '64px', 'border-radius': '50%', border: '7px solid var(--fill)', display: 'grid', 'place-items': 'center' } }, h('span.tertiary', '—')),
    h('span.secondary.small', name));
  const legend = (text, colour) => h('span.row.secondary.small', { style: { gap: '4px' } }, h('span.dot', { style: { background: colour, width: '7px', height: '7px' } }), text);
  return card({ highlighted: t.busy }, h('div', { style: { display: 'flex', gap: '18px', 'align-items': 'flex-start' } },
    h('div.stack.tight.grow', sectionTitle('Training loss'),
      !loss.length ? h('div.secondary.center', { style: { height: '150px', display: 'grid', 'place-items': 'center', 'font-size': '12px' } }, t.method === 'coach' ? 'Coaching changes the prompt, not the weights.' : 'Waiting for the first iterations…')
        : [lossChart(loss, t.liveVal || []), h('div.row', { style: { gap: '12px' } }, legend('Lessons', 'var(--accent)'), legend('Held out', 'var(--orange)'), h('span.grow'),
          t.peakGB != null && h('span.secondary.small', `Peak memory ${t.peakGB.toFixed(1)} GB`))]),
    h('div.stack', { style: { width: '230px', flex: 'none', 'align-items': 'center' } },
      sectionTitle(code ? 'Exam pass rate' : 'Teacher score'),
      h('div.row', { style: { gap: '18px' } }, score('Before', before), h('span.tertiary', icon('arrow.right', 16)), score('After', after)),
      a && executed > 0 && h('div.note.tiny', code ? `${working} of ${executed} held-out problems solved` : `${working} of ${executed} programs really worked`),
      before != null && after != null && chip((after - before >= 0 ? '+' : '') + Math.round(after - before) + (code ? '%' : ' points'), after >= before ? 'arrow.up.right' : 'arrow.down.right', after >= before ? 'green' : 'red'))));
}

function gymRoundsTable(rounds) {
  const pct = (v) => (v == null ? '—' : Math.round(v) + '%');
  return h('div.stack', sectionTitle('Rounds'),
    h('div.scroll-x', h('table.rounds', { style: { width: 'auto' } },
      h('tr', ['Round', 'Attempts right', 'Solved itself', 'Teacher or reference', 'Unsolved', 'Verified set', 'Exam (fine-tune)', 'Exam (+ preference)', 'Hidden tests', ''].map((c) => h('th', c))),
      rounds.map((r) => h('tr', h('td', h('b', String(r.round))), h('td', `${pct(r.attemptPassRate ?? (r.attempts ? r.passedAttempts / r.attempts * 100 : 0))} of ${r.attempts}`), h('td', `${r.selfSolved} of ${r.tasks}`),
        h('td', String(r.teacherSolved)), h('td', String(r.unsolved)), h('td', `${r.examples} · ${r.pairs} pairs`), h('td', pct(r.examSFT)), h('td', pct(r.examPrefs)), h('td', pct(r.examTests)),
        h('td', chip(r.kept ? 'Kept' : 'Set aside', r.kept ? 'checkmark' : 'arrow.uturn.left', r.kept ? 'green' : null)))))),
    rounds.filter((r) => r.note).map((r) => h('div.note.tiny', `Round ${r.round}: ${r.note}`)));
}

export function runHistory(state, api, ui) {
  const runs = state.train?.runs || [];
  if (!runs.length) return null;
  return h('div.card.flush',
    h('div.history-head', h('b', { style: { 'font-size': '15px' } }, 'History'), h('span.secondary', { style: { 'font-size': '12px' } }, `${runs.length} run${runs.length === 1 ? '' : 's'}`)),
    runs.map((run) => runRow(state, api, ui, run)));
}

const scoreOf = (s) => s?.score;
const solved = (s) => ({ executed: s?.executed ?? s?.items?.filter((i) => i.passed != null).length ?? 0, working: s?.working ?? s?.items?.filter((i) => i.passed === true).length ?? 0 });
function runRow(state, api, ui, run) {
  const open = ui.local.openRun === run.id, gym = run.kind === 'gym', n = run.gym?.length ?? 0;
  const what = gym ? `Code Gym, ${n} round${n === 1 ? '' : 's'}` : `${run.kind === 'coach' ? 'Coached' : run.kind === 'campaign' ? 'Campaign' : 'Fine-tuned'} on ${run.dataset}`;
  const when = run.startedAt ? new Date(run.startedAt).toLocaleString(undefined, { month: 'short', day: 'numeric', year: 'numeric', hour: 'numeric', minute: '2-digit' }) : '';
  const b = scoreOf(run.baseline), a = scoreOf(run.after), status = run.status || '';
  return h('div',
    h('button.run-row', { 'aria-expanded': String(open), onclick: () => { ui.local.openRun = open ? null : run.id; ui.render(); } },
      h('span', { style: { color: 'var(--accent)', width: '22px', display: 'flex' } }, icon(run.kind === 'coach' ? 'text.bubble.fill' : gym ? 'chevron.left.forwardslash.chevron.right' : 'graduationcap.fill', 16)),
      h('div.col.grow', { style: { gap: '2px' } }, h('b.ellipsis', run.modelName), h('span.secondary.small.ellipsis', `${what} · ${when}`)),
      b != null && a != null && [h('b.rounded', gym ? `${Math.trunc(b)}% → ${Math.trunc(a)}%` : `${Math.trunc(b)} → ${Math.trunc(a)}`), chip((a - b >= 0 ? '+' : '') + Math.round(a - b), null, a >= b ? 'green' : 'red')],
      chip(status.charAt(0).toUpperCase() + status.slice(1), null, status === 'done' ? 'green' : status === 'running' ? 'accent' : 'orange'),
      h('span.chev.tertiary', { class: open && 'open' }, icon('chevron.right', 10))),
    open && runDetail(state, api, ui, run));
}

function runDetail(state, api, ui, run) {
  const after = run.after ?? run.baseline, loss = run.loss || [], s = solved(after), was = run.baseline && solved(run.baseline);
  const show = (path) => api.call('app.reveal', { path });
  const chat = () => api.call('chat.load', { path: run.fusedPath });
  return h('div.run-detail',
    run.error && h('div.red-text.selectable', { style: { 'font-size': '12px' } }, run.error),
    h('div.tiles',
      lossCount(run) ? metricTile('Loss', `${loss[0].loss.toFixed(3)} → ${loss.at(-1).loss.toFixed(3)}`, run.bestIter != null ? `best checkpoint at iteration ${run.bestIter}` : `${loss.at(-1).iter} iterations`) : null,
      s.executed > 0 && metricTile(run.kind === 'gym' ? 'Exam solved' : 'Code that ran', `${s.working} of ${s.executed}`, run.after && was ? `was ${was.working} of ${was.executed}` : null),
      run.peakMemoryGB != null && metricTile('Peak memory', `${run.peakMemoryGB.toFixed(1)} GB`),
      run.teacher && metricTile('Teacher', run.teacher)),
    run.gym?.length ? gymRoundsTable(run.gym) : null,
    run.tunedPrompt && [sectionTitle('Winning system prompt'), h('div.well.selectable.pre', { style: { 'font-size': '12px' } }, run.tunedPrompt),
      h('div.row', { style: { gap: '6px' } }, (run.promptHistory || []).map((r) => chip(`Round ${r.round}: ${Math.trunc(r.score)}`, null, r.prompt === run.tunedPrompt ? 'green' : null)))],
    after && [sectionTitle('Held-out tasks'), (after.items || []).map((item) => {
      const before = run.baseline?.items?.find((x) => x.traceID === item.traceID);
      return h('div.well.stack.tight',
        h('div.row', { style: { 'flex-wrap': 'nowrap' } }, chip(item.skill, null, 'accent'), h('b.ellipsis.grow', { style: { 'font-size': '12px' } }, item.prompt),
          before?.score != null && run.after ? h('span.secondary.small', `${Math.trunc(before.score)}/10 →`) : null,
          item.passed != null && chip(item.passed ? 'Works' : 'Fails', item.passed ? 'checkmark' : 'xmark', item.passed ? 'green' : 'red'),
          h('b', { style: { color: k.fidelity((item.score ?? 0) * 10), 'font-size': '12px' } }, `${Math.trunc(item.score ?? 0)}/10`)),
        h('div.note.clamp5.selectable', (item.answer || '').slice(0, 500)),
        item.notes && h('div.icon-line.note.tiny', icon('sparkles', 11), h('span', item.notes)));
    })],
    h('div.row',
      run.fusedPath && [button('Chat with Trained Model', { symbol: 'bubble.left.fill', tint: 'accent', onclick: chat }),
        button('Quantize It', { symbol: 'square.stack.3d.down.forward.fill', onclick: () => api.call('quantize.attach', { url: run.fusedPath }) }),
        button('Show in File Manager', { symbol: 'folder', onclick: () => show(run.fusedPath) })],
      run.adapterPath && !run.fusedPath && run.kind !== 'coach' ? button('Show Adapter', { symbol: 'folder', onclick: () => show(run.adapterPath) }) : null,
      run.tunedPrompt && button('Chat with This Prompt', { symbol: 'bubble.left.fill', tint: 'accent', onclick: () => { k.setter(state, api, ui)('chat.systemPrompt', run.tunedPrompt); api.call('chat.load', { path: run.modelPath }); } }),
      h('span.grow'),
      k.iconButton('trash', 'Delete this record', () => { api.call('app.deleteRun', { id: run.id }); api.call('train.refresh'); })));
}
