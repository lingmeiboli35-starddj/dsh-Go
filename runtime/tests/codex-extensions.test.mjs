import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtemp, mkdir, writeFile, rm } from 'node:fs/promises';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { createAgentCommands } from '../agent-host/lib/agents/commands.js';

test('extension commands work without a live key', async () => {
  const commands = createAgentCommands({ codexExtensions: ({ action }) => action });
  assert.equal(await commands['codex-extensions']({ action: 'list' }), 'list');
});

async function fixture(t) {
  const root = await mkdtemp(join(tmpdir(), 'dsh-ext-'));
  t.after(() => rm(root, { recursive: true, force: true }));
  const env = { PATH: process.env.PATH, HOME: root, CODEX_HOME: join(root, 'codex') };
  await mkdir(env.CODEX_HOME);
  const { extensions } = await import('../agent-host/lib/agents/codex-extensions.js');
  return { root, call: (action, params = {}, exe = 'codex') => extensions({ action, ...params }, { exe, env }) };
}

test('no arbitrary RPC or shell fallback', async (t) => {
  const { call } = await fixture(t);
  await assert.rejects(call('config/value/write'), { code: 'bad-request' });
  await assert.rejects(call('list', {}, 'missing-dsh-test-bin'), { code: 'codex-missing' });
});

test(
  'real isolated Codex discovers, installs, disables, enables and removes a local plugin',
  { skip: !process.env.TEST_CODEX },
  async (t) => {
    const { root, call } = await fixture(t);
    const market = join(root, 'market');
    const plugin = join(market, 'plugins', 'demo');
    await mkdir(join(market, '.agents/plugins'), { recursive: true });
    await mkdir(join(plugin, '.codex-plugin'), { recursive: true });
    await mkdir(join(plugin, 'skills/greet'), { recursive: true });
    await writeFile(join(plugin, 'skills/greet/SKILL.md'), '---\nname: greet\ndescription: Say hello\n---\nHello');
    await writeFile(
      join(plugin, '.codex-plugin/plugin.json'),
      JSON.stringify({ name: 'demo', version: '1.0.0', description: 'Demo' }),
    );
    await writeFile(
      join(market, '.agents/plugins/marketplace.json'),
      JSON.stringify({
        name: 'test-store',
        plugins: [
          {
            name: 'demo',
            source: { source: 'local', path: './plugins/demo' },
            policy: { installation: 'AVAILABLE', authentication: 'ON_INSTALL' },
          },
        ],
      }),
    );
    await call('addSource', { source: market });
    const target = { plugin: 'demo@test-store' };
    assert.equal((await call('list')).plugins[0].installed, false);
    await call('install', target);
    const listing = await call('list');
    assert.equal(listing.plugins[0].enabled, true);
    assert.ok(listing.skills.some((s) => s.name === 'demo:greet'));
    await call('toggle', { ...target, enabled: false });
    assert.equal((await call('list')).plugins[0].enabled, false);
    await call('toggle', { ...target, enabled: true });
    await call('uninstall', target);
    assert.equal((await call('list')).plugins[0].installed, false);
    await call('removeSource', { name: 'test-store' });
    assert.equal((await call('list')).plugins.length, 0);
  },
);

test('imports reject traversal, credentials and collisions; project stays isolated', async (t) => {
  const { root } = await fixture(t);
  const { importPackage } = await import('../agent-host/lib/agents/codex-import.js');
  const call = (action, input) => importPackage({ ...input, action }, { HOME: root });
  const files = { 'SKILL.md': '---\nname: local\ndescription: Example\n---\nDo it' };
  await assert.rejects(call('importSkill', { files: { ...files, '../escape': 'x' } }), { code: 'bad-request' });
  await assert.rejects(call('importSkill', { files: { ...files, '.env': 'token=x' } }), { code: 'bad-request' });
  const result = await call('importSkill', { files, cwd: root, scope: 'project' });
  assert.equal(result.path, join(root, '.agents/skills/local/SKILL.md'));
  await assert.rejects(call('importSkill', { files, cwd: root, scope: 'project' }), { code: 'codex-conflict' });
});

test(
  'a composed plugin is discovered by Codex and never overwrites the original',
  { skip: !process.env.TEST_CODEX },
  async (t) => {
    const { call } = await fixture(t);
    const input = {
      name: 'my-tool',
      description: 'Tools',
      files: { 'skills/test/SKILL.md': '---\nname: test\ndescription: Say hi\n---\nHello' },
    };
    await call('compose', input);
    const p = (await call('list')).plugins.find((p) => p.name === 'my-tool');
    assert.ok(p);
    await call('install', { plugin: p.id });
    assert.ok((await call('list')).skills.some((s) => s.name === 'my-tool:test'));
    await assert.rejects(call('compose', input), { code: 'codex-conflict' });
  },
);

test('failed registration permits a clean retry without overwriting an existing plugin', async (t) => {
  const { root } = await fixture(t);
  const { importPackage } = await import('../agent-host/lib/agents/codex-import.js');
  const input = {
    name: 'tools',
    action: 'compose',
    files: { 'skills/test/SKILL.md': '---\nname: test\ndescription: test\n---\nHi' },
  };
  await assert.rejects(
    importPackage(input, { HOME: root }, async () => {
      throw Error('failed');
    }),
    /failed/,
  );
  assert.equal((await importPackage(input, { HOME: root }, async () => ({}))).plugin, 'tools@local-tools');
});

test('stale project handles cannot modify another project', async (t) => {
  const { call, root } = await fixture(t);
  await assert.rejects(
    call('importSkill', { cwd: root, target: 'other', scope: 'project', files: { 'SKILL.md': 'name: wrong' } }),
    { code: 'codex-target-changed' },
  );
});
