// Cold-start hints only. Never authorize a write or a chat mention from these rows.
import { lstat, readdir, readFile } from 'node:fs/promises';
import { join, isAbsolute } from 'node:path';

async function directory(path) {
  try {
    return (await lstat(path)).isDirectory();
  } catch {
    return false;
  }
}
async function skillNames(base, scope) {
  if (!(await directory(base))) return [];
  const rows = [];
  for (const entry of (await readdir(base, { withFileTypes: true }).catch(() => [])).slice(0, 512)) {
    if (!entry.isDirectory() || !/^[\w.-]+$/.test(entry.name) || entry.name.startsWith('.')) continue;
    const path = join(base, entry.name, 'SKILL.md');
    rows.push({ name: entry.name, path, scope, snapshot: true });
  }
  const result = [];
  for (let i = 0; i < rows.length; i += 12) {
    const part = await Promise.all(
      rows
        .slice(i, i + 12)
        .map(async (row) => ((await lstat(row.path).catch(() => null))?.isFile() ? row : null)),
    );
    result.push(...part.filter(Boolean));
  }
  return result;
}
async function configuredPlugins(root) {
  const file = join(root, 'config.toml');
  const stat = await lstat(file).catch(() => null);
  if (!stat?.isFile() || stat.size > 1024 * 1024) return [];
  const text = await readFile(file, 'utf8').catch(() => '');
  // Only the canonical section headers written by Codex. Never expose config values.
  const plugins = [];
  for (const match of text.matchAll(/^\s*\[plugins\.["']([\w.-]+)@([\w.-]+)["']\]\s*(?:#.*)?$/gm)) {
    const [, name, market] = match;
    plugins.push({ id: name + '@' + market, name, market, installed: true, snapshot: true });
  }
  return plugins;
}
export async function localSnapshot(env, cwd) {
  const home = env.HOME || env.USERPROFILE;
  if (!home || !isAbsolute(home)) return { skills: [], plugins: [] };
  const root = env.CODEX_HOME || join(home, '.codex');
  const [plugins, ...lists] = await Promise.all([
    configuredPlugins(root),
    skillNames(join(home, '.agents', 'skills'), 'user'),
    skillNames(join(root, 'skills'), 'user'),
    skillNames(join(root, 'skills', '.system'), 'system'),
    ...(cwd && cwd !== home ? [skillNames(join(cwd, '.agents', 'skills'), 'repo')] : []),
  ]);
  return { plugins, skills: lists.flat() };
}
