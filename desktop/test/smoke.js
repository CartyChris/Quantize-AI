// Drives a real qai-server over stdio with a throwaway home folder. Any stdout that is not protocol JSON fails.
// usage: node desktop/test/smoke.js [path/to/qai-server]   (or QAI_SERVER_BIN; QAI_SMOKE_GGUF to attach your own file)
const assert = require('assert'), fs = require('fs'), os = require('os'), path = require('path'), readline = require('readline');
const { spawn } = require('child_process');

const root = path.join(__dirname, '..', '..');
const exe = process.platform === 'win32' ? 'qai-server.exe' : 'qai-server';
const bin = process.argv[2] || process.env.QAI_SERVER_BIN || path.join(root, '.build-server', 'debug', exe);
const home = fs.mkdtempSync(path.join(os.tmpdir(), 'qai-smoke-'));

// The smallest GGUF the inspector accepts: a few llama keys and two tiny F32 tensors.
function tinyGGUF(file) {
  const u32 = (n) => { const b = Buffer.alloc(4); b.writeUInt32LE(n); return b; };
  const u64 = (n) => { const b = Buffer.alloc(8); b.writeBigUInt64LE(BigInt(n)); return b; };
  const str = (s) => Buffer.concat([u64(Buffer.byteLength(s)), Buffer.from(s)]);
  const kvS = (k, v) => Buffer.concat([str(k), u32(8), str(v)]);
  const kvN = (k, v) => Buffer.concat([str(k), u32(4), u32(v)]);
  const tensor = (name, offset) => Buffer.concat([str(name), u32(2), u64(8), u64(8), u32(0), u64(offset)]);
  const kv = [kvS('general.architecture', 'llama'), kvS('general.name', 'Tiny'), kvN('llama.block_count', 1),
    kvN('llama.context_length', 2048), kvN('llama.embedding_length', 8), kvN('llama.attention.head_count', 2)];
  const head = Buffer.concat([Buffer.from('GGUF'), u32(3), u64(2), u64(kv.length), ...kv, tensor('token_embd.weight', 0), tensor('blk.0.ffn_up.weight', 256)]);
  fs.writeFileSync(file, Buffer.concat([head, Buffer.alloc((32 - (head.length % 32)) % 32), Buffer.alloc(512)]));
  return file;
}

const env = { ...process.env, HOME: home, CFFIXED_USER_HOME: home, USERPROFILE: home, APPDATA: path.join(home, 'AppData', 'Roaming'),
  LOCALAPPDATA: path.join(home, 'AppData', 'Local'), XDG_DATA_HOME: path.join(home, '.local', 'share'), XDG_CONFIG_HOME: path.join(home, '.config'),
  QAI_RESOURCES: path.join(root, 'Resources') };
for (const d of [env.APPDATA, env.LOCALAPPDATA]) fs.mkdirSync(d, { recursive: true });
const child = spawn(bin, [], { env, stdio: ['pipe', 'pipe', 'inherit'] });
const state = {}, waiting = new Set(), replies = new Map(), confirms = [];
let bad = null, nextID = 0;

const check = () => { for (const w of waiting) if (bad || w.ready()) { waiting.delete(w); clearTimeout(w.timer); bad ? w.reject(bad) : w.resolve(); } };
readline.createInterface({ input: child.stdout }).on('line', (line) => {
  let msg;
  try { msg = JSON.parse(line); assert(msg.event || msg.id !== undefined); } catch { bad = new Error(`Non-protocol output on stdout: ${line.slice(0, 200)}`); return check(); }
  if (msg.event === 'state') Object.assign(state, msg.data);
  else if (msg.event === 'confirm') confirms.push(msg.data);
  else if (msg.id !== undefined) replies.set(msg.id, msg);
  check();
});
child.on('error', (e) => { bad = e; check(); });
child.on('exit', (code) => { if (code !== 0) { bad = new Error(`qai-server exited with ${code}`); check(); } });

const until = (what, ready) => new Promise((resolve, reject) => {
  const w = { ready, resolve, reject };
  w.timer = setTimeout(() => reject(new Error(`Timed out waiting for ${what}`)), 30000);
  waiting.add(w); check();
});
const send = (method, params) => { const id = ++nextID; child.stdin.write(JSON.stringify({ id, method, params }) + '\n'); return id; };
const call = async (method, params) => { const id = send(method, params); await until(method, () => replies.has(id)); return replies.get(id); };
const ok = async (method, params) => { const r = await call(method, params); assert(!r.error, `${method}: ${r.error}`); return r.result; };

async function main() {
  await ok('ready', {});
  await until('first state', () => state.app && state.quantize && state.chat);
  for (const key of ['aiStatus', 'profile', 'sceneOn', 'sceneKind'])
    assert(key in state.app, `app.${key} missing`);
  assert(state.app.profile.effectiveChip && state.app.profile.effectiveRAM > 0 && state.app.profile.modelBudgetGB > 0);
  assert.strictEqual(typeof state.app.aiStatus.ok, 'boolean');

  await ok('set', { path: 'chat.temperature', value: 0.25 });
  await until('the new temperature', () => state.chat.temperature === 0.25);
  await ok('set', { path: 'app.profile.reservedGB', value: 2 });
  await until('the nested setting', () => state.app.profile.reservedGB === 2);
  await ok('set', { path: 'app.scene', value: 'galaxy' });
  await until('the scene', () => state.app.sceneOn === true && state.app.sceneKind === 'galaxy');
  await ok('set', { path: 'app.activeProvider', value: 'openAICompatible' });
  await until('the provider title', () => state.app.activeKindTitle && state.app.activeKindSymbol);

  await ok('set', { path: 'lab.searchKind', value: 'tokens' });
  await ok('set', { path: 'lab.searchQuery', value: 'Paris' });
  await until('the search settings', () => state.lab.searchKind === 'tokens' && state.lab.searchQuery === 'Paris' && state.lab.searchKinds.length === 6 && /never weights/.test(state.lab.searchPrivacy));
  await ok('lab.search', {});                                     // no model open: must do nothing, not fail
  await ok('lab.stopSearch', {});

  const model = process.env.QAI_SMOKE_GGUF || tinyGGUF(path.join(home, 'tiny.gguf'));
  await ok('quantize.attach', { url: model });
  await until('the attached model', () => state.quantize.source && state.quantize.ladder.length > 0 && !state.quantize.isInspecting);

  // A confirmation is asked, answered "no", and nothing starts.
  await ok('set', { path: 'nvidia.host', value: 'nobody.invalid' });
  const train = send('nvidia.train', {});
  await until('a confirm event', () => confirms.length === 1);
  send('answer', { id: confirms[0].id, value: false });
  await until('the reply after answering', () => replies.has(train));
  assert(!state.nvidia.busy);

  assert((await call('no.such', {})).error, 'an unknown method must be an error');
  assert((await call('set', { path: 'app.hardware', value: 1 })).error, 'a read-only path must be an error');

  child.stdin.end();
  await new Promise((resolve) => (child.exitCode === null ? child.once('exit', resolve) : resolve()));
  if (bad) throw bad;
  assert.strictEqual(child.exitCode, 0);
  console.log('smoke: ok');
}

main().catch((e) => { console.error('smoke: FAILED:', e.message); process.exitCode = 1; child.kill(); })
  .finally(() => fs.rmSync(home, { recursive: true, force: true, maxRetries: 5 }));
