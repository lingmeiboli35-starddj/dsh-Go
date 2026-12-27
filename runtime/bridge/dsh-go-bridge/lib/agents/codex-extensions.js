import { realpath, stat } from 'node:fs/promises';
import { createHmac, randomBytes } from 'node:crypto';
import { parse } from 'node:path';
import { spawn } from 'node:child_process';
import { createInterface } from 'node:readline';
import { isAbsolute } from 'node:path';
import { AgentError } from './errors.js';

import { githubSkills, officialCatalog } from './codex-github.js';
import { importPackage, skillFile } from './codex-import.js';

const actions = new Set([
  'githubSkills',
  'officialCatalog',
  'update',
  'importSkill',
  'compose',
  'readSkill',
  'deleteSkill',
  'list',
  'details',
  'install',
  'uninstall',
  'toggle',
  'skill',
  'addSource',
  'removeSource',
  'refreshSource',
]);
const bad = () => new AgentError('bad-request', 'Invalid Codex extension operation');
const locks = new Map();
const sessionKey = randomBytes(32);
async function projectId(cwd, { exe, env }) {
  const root = cwd ? await realpath(cwd) : null;
  const dir = root ? await stat(root) : null;
  if (root && (root === parse(root).root || !dir.isDirectory())) throw bad();
  return createHmac('sha256', sessionKey)
    .update(JSON.stringify([root, dir?.dev, dir?.ino, exe, env.CODEX_HOME, env.HOME, env.USERPROFILE]))
    .digest('hex');
}

// One bounded stdio server per operation. Never expose raw RPC or launch a conversation.
async function withServer({ exe, env }, fn) {
  if (!exe) throw new AgentError('codex-missing', 'Codex executable not found');
  const child = spawn(exe, ['app-server'], { env, windowsHide: true, stdio: ['pipe', 'pipe', 'ignore'] });
  const lines = createInterface({ input: child.stdout });
  const pending = new Map();
  let failed,
    id = 0;
  function stop(error) {
    failed ??= error;
    for (const task of pending.values()) task.reject(failed);
    pending.clear();
  }
  child.once('error', () => stop(new AgentError('codex-missing', 'Could not launch Codex')));
  child.stdin.on('error', () => stop(new AgentError('codex-closed', 'Codex input closed')));
  child.once('close', () => stop(new AgentError('codex-closed', 'Codex exited before replying')));
  lines.on('line', (line) => {
    let frame;
    try {
      frame = JSON.parse(line);
    } catch {
      return;
    }
    if (frame?.method) {
      if (frame.id != null) stop(new AgentError('approval-required', 'Complete approval in Codex'));
      return;
    }
    const task = pending.get(frame?.id);
    if (!task) return;
    pending.delete(frame.id);
    if (frame.error) {
      const unsupported = frame.error.code === -32601;
      task.reject(
        new AgentError(
          unsupported ? 'codex-unsupported' : 'codex-failed',
          unsupported
            ? 'Upgrade Codex to use this operation'
            : task.method + ' failed in Codex (' + frame.error.code + ')',
        ),
      );
    } else task.resolve(frame.result);
  });
  function rpc(method, params) {
    if (failed) return Promise.reject(failed);
    return new Promise((resolve, reject) => {
      pending.set(++id, { resolve, reject, method });
      child.stdin.write(JSON.stringify({ method, params, id }) + '\n');
    });
  }
  const timer = setTimeout(
    () => stop(new AgentError('codex-timeout', 'Refresh to check the result before retrying')),
    75000,
  );
  try {
    const info = await rpc('initialize', { clientInfo: { name: 'dsh-go', version: '1' } });
    child.stdin.write('{"method":"initialized"}\n');
    return await fn(rpc, info);
  } finally {
    clearTimeout(timer);
    lines.close();
    child.stdin.end();
    child.kill();
  }
}

async function run(input, context) {
  const { action, cwd, enabled, name, source } = input;
  if (!actions.has(action) || (cwd != null && (typeof cwd !== 'string' || !isAbsolute(cwd)))) throw bad();
  if (action === 'addSource') {
    if (
      typeof source !== 'string' ||
      !(
        /^[\w.-]+\/[\w.-]+$/.test(source) ||
        isAbsolute(source) ||
        /^https:\/\/[\w.-]+\/[\w./-]+$/.test(source)
      )
    )
      throw bad();
  }
  const target = await projectId(cwd, context);
  if (action !== 'list' && target !== input.target)
    throw new AgentError('codex-target-changed', 'Refresh the active project');
  if (action === 'githubSkills') return githubSkills(input);
  if (action === 'officialCatalog') return officialCatalog(input);
  const cwds = cwd ? [cwd] : [];
  return withServer(context, async (rpc, info) => {
    if (action === 'importSkill' || action === 'compose') return importPackage(input, context.env, rpc);
    if (action === 'addSource') {
      return rpc('marketplace/add', { source });
    }
    const catalog = await rpc('plugin/list', { cwds, forceRefetch: input.refresh === true });
    const markets = catalog.marketplaces;
    const plugins = markets.flatMap((m) => m.plugins.map((p) => ({ ...p, market: m.name })));
    if (['list', 'skill', 'readSkill', 'deleteSkill'].includes(action)) {
      const { data } = await rpc('skills/list', { cwds, forceReload: true });
      const skills = data.flatMap((d) => d.skills);
      if (action === 'list')
        return {
          target,
          version: info.userAgent.split(' ')[0],
          plugins,
          skills,
          sources: markets.map((m) => m.name),
          errors: catalog.marketplaceLoadErrors.map((e) => e.message),
        };
      const skill = skills.find((s) => s.path === input.path);
      if (skill && action !== 'skill')
        return skillFile(
          input,
          skill,
          context.env,
          plugins.find((p) => p.id === skill.pluginId)?.localVersion,
        );
      if (!skill || skill.scope === 'system' || typeof enabled !== 'boolean') throw bad();
      return rpc('skills/config/write', { path: skill.path, enabled });
    }
    if (action === 'removeSource' || action === 'refreshSource') {
      if (!markets.some((m) => m.name === name && m.path)) throw bad();
      return rpc(action === 'removeSource' ? 'marketplace/remove' : 'marketplace/upgrade', {
        marketplaceName: name,
      });
    }
    const matches = plugins.filter((p) => p.id === input.plugin);
    if (matches.length !== 1) throw bad();
    const p = matches[0];
    const m = markets.find((m) => m.name === p.market);
    const selector = {
      pluginName: p.name,
      ...(m.path ? { marketplacePath: m.path } : { remoteMarketplaceName: m.name }),
    };
    if (action === 'details') return rpc('plugin/read', selector);
    if (action === 'install' || (action === 'update' && p.installed && p.enabled)) {
      if (p.installPolicy === 'NOT_AVAILABLE' || p.availability !== 'AVAILABLE') throw bad();
      return rpc('plugin/install', selector);
    }
    if (!p.installed) throw bad();
    if (action === 'uninstall') return rpc('plugin/uninstall', { pluginId: p.id });
    if (action === 'toggle' && typeof enabled === 'boolean' && /^[\w-]+@[\w-]+$/.test(p.id)) {
      return rpc('config/value/write', {
        keyPath: 'plugins.' + p.id + '.enabled',
        value: enabled,
        mergeStrategy: 'replace',
      });
    }
    throw bad();
  });
}

export async function extensions(input, context) {
  const key = context.env.CODEX_HOME || context.env.HOME || context.exe;
  const previous = locks.get(key);
  const next = (previous || Promise.resolve()).then(() => run(input, context));
  const tail = next.catch(() => {});
  locks.set(key, tail);
  try {
    return await next;
  } finally {
    if (locks.get(key) === tail) locks.delete(key);
  }
}
