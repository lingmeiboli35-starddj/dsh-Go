import { realpath, stat } from 'node:fs/promises';
import { createHmac, randomBytes } from 'node:crypto';
import { join, parse } from 'node:path';
import { localSnapshot } from './codex-snapshot.js';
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

// A short-lived stdio session. Listing RPCs share one startup, writes get their own session.
async function withServer({ exe, env }, fn, { listing = false } = {}) {
  if (!exe) throw new AgentError('codex-missing', 'Codex executable not found');
  // Avoid opening the bridge installation tree as a workspace on phones.
  // The project is sent explicitly in cwds. Bound Rust worker fan-out under PRoot.
  const phone = Boolean(env.DSH_GO_RUNTIME_ROOT);
  const child = spawn(exe, ['app-server'], {
    cwd: phone && env.HOME ? env.HOME : undefined,
    env: phone ? { TOKIO_WORKER_THREADS: '2', RAYON_NUM_THREADS: '2', ...env } : env,
    windowsHide: true,
    stdio: ['pipe', 'pipe', 'ignore'],
  });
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
    const requestId = ++id;
    // The default list also waits on the account's installed plugins (up to
    // 60s in Codex). Keep local reads and startup on their own short budget.
    const online = method === 'plugin/list' && !params.marketplaceKinds;
    const budget = online ? 68000 : 15000;
    let timeout;
    return new Promise((resolve, reject) => {
      pending.set(requestId, { resolve, reject, method });
      if (listing)
        timeout = setTimeout(() => {
          pending.delete(requestId);
          reject(new AgentError('codex-timeout', 'Codex · ' + method + ' · ' + budget / 1000 + ' s'));
        }, budget);
      child.stdin.write(JSON.stringify({ method, params, id: requestId }) + '\n');
    }).finally(() => clearTimeout(timeout));
  }
  const deadline = 75000;
  const timer = listing
    ? undefined
    : setTimeout(() => {
        const methods = [...new Set([...pending.values()].map((task) => task.method))].join(', ');
        stop(
          new AgentError(
            'codex-timeout',
            'Codex · ' + (methods || 'startup') + ' · ' + deadline / 1000 + ' s',
          ),
        );
      }, deadline);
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

const readers = new Map();
function catalogResult(catalog) {
  const markets = catalog.marketplaces ?? [];
  return {
    plugins: markets.flatMap((m) =>
      m.plugins.map((p) => ({ ...p, market: m.name, localMarket: Boolean(m.path) })),
    ),
    sources: markets.map((m) => m.name),
    errors: (catalog.marketplaceLoadErrors ?? []).map((e) => e.message),
  };
}

// Omit screenshots, icon blobs and item detail fields from list frames.
function summary(row) {
  const {
    id,
    name,
    installed,
    enabled,
    market,
    description,
    version,
    localVersion,
    authPolicy,
    installPolicy,
    availability,
    disabledReason,
    keywords,
    scope,
    path,
    pluginId,
  } = row;
  const meta = row.interface;
  return {
    id,
    name,
    installed,
    enabled,
    market,
    description,
    version,
    localVersion,
    authPolicy,
    installPolicy,
    availability,
    disabledReason,
    keywords,
    scope,
    path,
    pluginId,
    localMarket: row.localMarket,
    source: row.source?.path ? { path: row.source.path } : undefined,
    interface: meta
      ? {
          displayName: meta.displayName,
          category: meta.category,
          shortDescription: meta.shortDescription,
          developerName: meta.developerName,
        }
      : undefined,
  };
}

async function readSection(input, context, target, cwds) {
  const { section, refresh } = input;
  if (section === 'snapshot') return { target, section, ...(await localSnapshot(context.env, input.cwd)) };
  if (!['skills', 'installed', 'localMarket', 'market'].includes(section)) throw bad();
  // A login can change while the previous catalog is still in flight.
  // Compare only file metadata, never load the credentials into the bridge.
  const { CODEX_HOME, HOME, USERPROFILE } = context.env;
  const home = CODEX_HOME || ((HOME || USERPROFILE) && join(HOME || USERPROFILE, '.codex'));
  const auth = home && (await stat(join(home, 'auth.json')).catch(() => null));
  const login = auth && [auth.ino, auth.ctimeMs, auth.mtimeMs].join(':');
  let pool = readers.get(target);
  if (!pool || pool.login !== login) {
    const ready = Promise.withResolvers(),
      done = Promise.withResolvers();
    pool = { login, ready: ready.promise, done, requests: new Map(), active: 0 };
    readers.set(target, pool);
    const instance = pool;
    withServer(
      context,
      async (rpc, info) => {
        ready.resolve({ rpc, info });
        return done.promise;
      },
      { listing: true },
    )
      .catch((error) => ready.reject(error))
      .finally(() => {
        if (readers.get(target) === instance) readers.delete(target);
      });
  }
  clearTimeout(pool.idle);
  pool.active++;
  try {
    const { rpc, info } = await pool.ready;
    const key = section === 'market' ? section : section + (refresh ? '!' : '');
    if (!pool.requests.has(key)) {
      const get = async () => {
        const header = { section, target, version: info.userAgent?.split(' ')[0] };
        if (section === 'skills') {
          const result = await rpc('skills/list', { cwds, forceReload: refresh === true });
          return { ...header, skills: result.data.flatMap((d) => d.skills).map(summary) };
        }
        const catalog =
          section === 'installed'
            ? await rpc('plugin/installed', { cwds })
            : await rpc('plugin/list', {
                cwds,
                ...(section === 'localMarket'
                  ? { marketplaceKinds: ['local'] }
                  : { forceRefetch: refresh === true }),
              });
        const result = catalogResult(catalog);
        return { ...header, ...result, plugins: result.plugins.map(summary) };
      };
      // Coalesce only in-flight calls. A completed request must not hide
      // a new login or an explicit retry while another section is pending.
      pool.requests.set(
        key,
        get().finally(() => pool.requests.delete(key)),
      );
    }
    return await pool.requests.get(key);
  } finally {
    if (--pool.active === 0)
      pool.idle = setTimeout(() => {
        if (readers.get(target) === pool) readers.delete(target);
        pool.done.resolve();
      }, 150);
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
  if (action === 'list' && input.section) return readSection(input, context, target, cwds);
  if (action !== 'list') readers.delete(target);
  if (action === 'importSkill') {
    if (!context.exe) throw new AgentError('codex-missing', 'Codex executable not found');
    return importPackage(input, context.env);
  }
  return withServer(context, async (rpc, info) => {
    if (['skill', 'readSkill', 'deleteSkill'].includes(action)) {
      const { data } = await rpc('skills/list', { cwds, forceReload: true });
      const skill = data.flatMap((d) => d.skills).find((s) => s.path === input.path);
      if (!skill) throw bad();
      if (action !== 'skill') {
        let version;
        if (skill.pluginId && input.bundle) {
          const local = await rpc('plugin/installed', { cwds }).catch(() => null);
          if (local)
            version = catalogResult(local).plugins.find((p) => p.id === skill.pluginId)?.localVersion;
        }
        return skillFile(input, skill, context.env, version);
      }
      if (skill.scope === 'system' || typeof enabled !== 'boolean') throw bad();
      return rpc('skills/config/write', { path: skill.path, enabled });
    }
    if (action === 'compose') return importPackage(input, context.env, rpc);
    if (action === 'addSource') {
      return rpc('marketplace/add', { source });
    }
    const catalog = ['toggle', 'uninstall'].includes(action)
      ? await rpc('plugin/installed', { cwds })
      : await rpc('plugin/list', {
          cwds,
          forceRefetch: input.refresh === true,
          ...(input.localMarket === true || ['removeSource', 'refreshSource'].includes(action)
            ? { marketplaceKinds: ['local'] }
            : {}),
        });
    const markets = catalog.marketplaces;
    const result = catalogResult(catalog);
    const plugins = result.plugins;
    if (action === 'list') {
      const { data } = await rpc('skills/list', { cwds, forceReload: true });
      return {
        target,
        version: info.userAgent.split(' ')[0],
        ...result,
        skills: data.flatMap((d) => d.skills),
      };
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
  // A slow catalog or GitHub download cannot consume the mutation queue.
  if (['list', 'officialCatalog', 'githubSkills', 'readSkill', 'details'].includes(input.action))
    return run(input, context);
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
