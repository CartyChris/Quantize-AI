// Puts llama.cpp's official Vulkan binaries (GPU on NVIDIA, AMD and Intel; CPU when there is no Vulkan driver) for this OS into desktop/llama-bin, which the packaged app ships.
// Pinned release and checksums: the build llama.cpp's v1.2.0 names in nightly-tag.txt.
const fs = require('fs');
const path = require('path');
const crypto = require('crypto');
const { execFileSync } = require('child_process');

const tag = 'b13368';
const win = process.platform === 'win32';
if (process.arch !== 'x64' || !(win || process.platform === 'linux')) throw new Error('Only x64 Linux and Windows are packaged.');
const [name, sha] = win
  ? [`llama-${tag}-bin-win-vulkan-x64.zip`, '77549767d85ad0fa04d8c5823394baad7b24ee032e2f444b065c65d51e125a07']
  : [`llama-${tag}-bin-ubuntu-vulkan-x64.tar.gz`, 'cf3808175fe69d93f2b5283a9585638603cb61a7b4e6bb7e03fc2f8994ebddd5'];
const licenceSHA = '94f29bbed6a22c35b992c5c6ebf0e7c92f13b836b90f36f461c9cf2f0f1d010d';

async function download(url, want) {
  const r = await fetch(url);
  if (!r.ok) throw new Error(`${url}: HTTP ${r.status}`);
  const data = Buffer.from(await r.arrayBuffer());
  const got = crypto.createHash('sha256').update(data).digest('hex');
  if (got !== want) throw new Error(`${url}: checksum ${got}, expected ${want}`);
  return data;
}

(async () => {
  const out = path.join(__dirname, 'llama-bin');
  const archive = path.join(__dirname, name);
  fs.rmSync(out, { recursive: true, force: true });
  fs.mkdirSync(out);
  fs.writeFileSync(archive, await download(`https://github.com/ggml-org/llama.cpp/releases/download/${tag}/${name}`, sha));
  // Windows' own tar reads zip; the Linux archive has one top folder to strip.
  if (win) execFileSync(path.join(process.env.SystemRoot, 'System32', 'tar.exe'), ['-xf', archive, '-C', out]);
  else execFileSync('tar', ['-xzf', archive, '-C', out, '--strip-components=1']);
  fs.rmSync(archive);
  // The Windows zip leaves the MIT licence out.
  fs.writeFileSync(path.join(out, 'LICENSE'), await download(`https://raw.githubusercontent.com/ggml-org/llama.cpp/${tag}/LICENSE`, licenceSHA));
  console.log(`llama.cpp ${tag} in ${out}`);
})().catch((e) => { console.error(e.message); process.exit(1); });
