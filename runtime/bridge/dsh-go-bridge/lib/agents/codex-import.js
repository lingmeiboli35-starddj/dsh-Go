import { createHash } from 'node:crypto';
import { readdir, mkdir, lstat, mkdtemp, rename, rm, writeFile, readFile, realpath } from 'node:fs/promises';
import { join, dirname, isAbsolute, relative } from 'node:path';
import { AgentError } from './errors.js';

const invalid = () => new AgentError('bad-request', 'Invalid package path, content or manifest');
const conflict = () => new AgentError('codex-conflict', 'Choose a new name to preserve the original');
const valid = (name) => typeof name === 'string' && /^[a-z0-9][a-z0-9_-]{0,63}$/.test(name);
const stat = (path) =>
  lstat(path).catch((e) => {
    if (e.code !== 'ENOENT') throw e;
  });
const secret =
  /-----BEGIN [A-Z ]*PRIVATE KEY-----|(?:password|authorization|api[_-]?key|access[_-]?token|client[_-]?secret)["']?\s*[:=]\s*["']?(?!\$)[a-z0-9_./+-]{6,}/i;

async function directory(root, parts) {
  let p = await realpath(root);
  for (const part of parts) {
    p = join(p, part);
    if (!(await stat(p))) await mkdir(p);
    if (!(await lstat(p)).isDirectory()) throw invalid();
  }
  return p;
}

function checkedFiles(files) {
  if (!files || Array.isArray(files) || typeof files !== 'object') throw invalid();
  const entries = Object.entries(files);
  let length = 0;
  if (!entries.length || entries.length > 256) throw invalid();
  for (const entry of entries) {
    const [path, text] = entry;
    const graphic = /\.(png|jpg|jpeg|webp|gif|ico)$/i.test(path) && typeof text?.base64 === 'string';
    if (graphic) {
      const bytes = Buffer.from(text.base64, 'base64');
      if (bytes.toString('base64') !== text.base64) throw invalid();
      entry[1] = bytes;
    }
    if (
      path
        .split('/')
        .some(
          (p) =>
            !p ||
            p === '..' ||
            p === '.' ||
            /^(?:\.env|\.git|\.ssh|credentials|auth\.json)/i.test(p) ||
            /[\\:\x00-\x1f]|[ .]$|\.(pem|key|p12)$/i.test(p),
        ) ||
      (!graphic && (typeof text !== 'string' || text.includes('\0') || secret.test(text)))
    )
      throw invalid();
    length += Buffer.byteLength(entry[1]);
    if (length > 2 * 1024 * 1024) throw invalid();
  }
  return entries;
}

export async function importPackage(input, env, rpc) {
  const { files, scope, cwd } = input;
  const home = env.HOME || env.USERPROFILE;
  const skill = input.action === 'importSkill';
  const project = scope === 'project';
  if (!home || (project && (!cwd || !isAbsolute(cwd)))) throw invalid();
  const name = skill ? /^name:\s*["']?([\w-]+)["']?\s*$/m.exec(files?.['SKILL.md'] ?? '')?.[1] : input.name;
  if (!valid(name)) throw invalid();
  const payload = { ...files };
  if (!skill) {
    const path = '.codex-plugin/plugin.json';
    const manifest = JSON.parse(payload[path] || payload['plugin.json'] || '{}');
    if (
      !Object.keys(payload).some((f) => f.endsWith('/SKILL.md') || f === '.mcp.json') &&
      !payload[path] &&
      !payload['plugin.json']
    )
      throw invalid();
    payload[path] = JSON.stringify({
      ...manifest,
      name,
      version: manifest.version || '1.0.0',
      description: input.description || manifest.description || name,
    });
    if (payload['plugin.json']) payload['plugin.json'] = payload[path];
  }
  const entries = checkedFiles(payload);
  const parent = skill
    ? await directory(project ? cwd : home, ['.agents', 'skills'])
    : await directory(home, ['.dsh-go', 'codex-local', name]);
  const target = join(parent, skill ? name : 'plugins');
  if (await stat(target)) throw conflict();
  const stage = await mkdtemp(join(parent, '.import-'));
  let moved = false,
    indexFile;
  try {
    for (const [path, text] of entries) {
      const file = join(stage, path);
      await mkdir(dirname(file), { recursive: true });
      await writeFile(file, text, { flag: 'wx', mode: 0o600 });
    }
    await rename(stage, target);
    moved = true;
    if (skill) return { path: join(target, 'SKILL.md') };
    const index = await directory(parent, ['.agents', 'plugins']);
    const market = 'local-' + name;
    await writeFile(
      join(index, 'marketplace.json'),
      JSON.stringify({
        name: market,
        plugins: [
          {
            name,
            source: { source: 'local', path: './plugins' },
            policy: { installation: 'AVAILABLE', authentication: 'ON_INSTALL' },
          },
        ],
      }),
      { flag: 'wx' },
    );
    indexFile = join(index, 'marketplace.json');
    await rpc('marketplace/add', { source: parent });
    return { plugin: name + '@' + market };
  } catch (error) {
    if (indexFile) await rm(indexFile, { force: true });
    if (moved && !skill) await rename(target, stage);
    throw error;
  } finally {
    await rm(stage, { recursive: true, force: true });
  }
}

// Copy only portable skill resources. A discovered SKILL.md may live in a
// directory with unrelated project files, so never copy that directory wholesale.
async function skillBundle(skill, version) {
  const root = dirname(skill.path);
  const files = Object.create(null);
  const sha256 = Object.create(null);
  let count = 0,
    size = 0;
  async function collect(dir, prefix = '') {
    for (const entry of await readdir(dir, { withFileTypes: true })) {
      if (
        !prefix &&
        !/^(?:SKILL\.md|LICENSE(?:\.[\w-]+)?|NOTICE(?:\.txt)?|scripts|references|assets|agents)$/i.test(
          entry.name,
        )
      )
        continue;
      if (++count > 255) throw invalid();
      const path = join(dir, entry.name);
      const key = prefix + entry.name;
      const stat = await lstat(path);
      if (stat.isDirectory()) {
        if (prefix || ['scripts', 'references', 'assets', 'agents'].includes(entry.name))
          await collect(path, key + '/');
        continue;
      }
      if (!stat.isFile() || stat.nlink > 1 || (size += stat.size) > 2 * 1024 * 1024) throw invalid();
      const bytes = await readFile(path);
      sha256[key] = createHash('sha256').update(bytes).digest('hex');
      files[key] = /\.(?:png|jpg|jpeg|webp|gif|ico)$/i.test(key)
        ? { base64: bytes.toString('base64') }
        : new TextDecoder('utf-8', { fatal: true }).decode(bytes);
    }
  }
  await collect(root);
  files['.dsh-origin.json'] = JSON.stringify(
    { skill: skill.name, plugin: skill.pluginId, scope: skill.scope, version, sha256 },
    null,
    2,
  );
  checkedFiles(files);
  return { files };
}

export async function skillFile(input, skill, env, version) {
  const path = skill.path;
  const home = env.HOME || env.USERPROFILE;
  if (!path || typeof path !== 'string' || !path.endsWith('SKILL.md') || !(await lstat(path)).isFile())
    throw invalid();
  if (input.action === 'readSkill' && input.bundle === true) return skillBundle(skill, version);
  if ((await lstat(path)).size > 2 * 1024 * 1024) throw invalid();
  const text = await readFile(path, 'utf8');
  if (secret.test(text)) throw invalid();
  if (input.action === 'readSkill') return { text };
  const base = join(skill.scope === 'user' ? home : input.cwd || home, '.agents', 'skills');
  const key = relative(base, path).split(/[\\/]/);
  if (
    skill.pluginId ||
    skill.scope === 'system' ||
    key.length !== 2 ||
    !valid(key[0]) ||
    key[1] !== 'SKILL.md' ||
    (await realpath(path)) !== path
  )
    throw invalid();
  if (input.action === 'deleteSkill') {
    if (!input.confirmed) throw invalid();
    const archive = await mkdtemp(join(dirname(base), '.removed-'));
    await rename(dirname(path), join(archive, key[0]));
    return {};
  }
  throw invalid();
}
