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
  let target;
  return {
    root,
    call: async (action, params = {}, exe = 'codex') => {
      const context = { exe, env };
      if (!target && action !== 'list' && exe === 'codex' && process.env.TEST_CODEX && !params.target) {
        target = (await extensions({ action: 'list' }, context)).target;
      }
      const result = await extensions({ action, target, ...params }, context);
      if (action === 'list') target = result.target;
      return result;
    },
  };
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
    await writeFile(
      join(plugin, 'skills/greet/SKILL.md'),
      '---\nname: greet\ndescription: Say hello\n---\nHello',
    );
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
    const local = await call('list', { section: 'localMarket' });
    assert.equal(local.plugins[0].localMarket, true);
    await call('install', { ...target, localMarket: true });
    const listing = await call('list');
    assert.equal(listing.plugins[0].enabled, true);
    assert.ok(listing.skills.some((s) => s.name === 'demo:greet'));
    await call('toggle', { ...target, enabled: false });
    assert.equal((await call('list')).plugins[0].enabled, false);
    await call('toggle', { ...target, enabled: true });
    await writeFile(
      join(plugin, '.codex-plugin/plugin.json'),
      JSON.stringify({ name: 'demo', version: '1.1.0', description: 'Updated' }),
    );
    await call('update', target);
    assert.equal((await call('list')).plugins[0].localVersion, '1.1.0');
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
  await assert.rejects(call('importSkill', { files: { ...files, '../escape': 'x' } }), {
    code: 'bad-request',
  });
  await assert.rejects(call('importSkill', { files: { ...files, '.env': 'token=x' } }), {
    code: 'bad-request',
  });
  const result = await call('importSkill', { files, cwd: root, scope: 'project' });
  assert.equal(result.path, join(root, '.agents/skills/local/SKILL.md'));
  await assert.rejects(call('importSkill', { files, cwd: root, scope: 'project' }), {
    code: 'codex-conflict',
  });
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
    call('importSkill', {
      cwd: root,
      target: 'other',
      scope: 'project',
      files: { 'SKILL.md': 'name: wrong' },
    }),
    { code: 'codex-target-changed' },
  );
});

test('public GitHub skills preview stays pinned to HEAD and rejects links', async () => {
  const { githubSkills } = await import('../agent-host/lib/agents/codex-github.js');
  const sha = 'a'.repeat(40);
  const get = async (url) => {
    if (url.endsWith('/commits/HEAD')) return { sha };
    if (url.endsWith('/git/trees/' + sha + '?recursive=1'))
      return {
        tree: [
          { type: 'blob', mode: '100644', path: 'skills/.curated/demo/SKILL.md', size: 4 },
          { type: 'blob', mode: '100644', path: 'skills/.curated/demo2/SKILL.md', size: 4 },
          { type: 'blob', mode: '120000', path: 'skills/.curated/demo2/link', size: 4 },
          { type: 'blob', mode: '100644', path: 'private/SKILL.md', size: 4 },
        ],
      };
    assert.equal(
      url,
      'https://raw.githubusercontent.com/openai/skills/' + sha + '/skills/.curated/demo/SKILL.md',
    );
    return 'Demo';
  };
  const list = await githubSkills({ repo: 'openai/skills' }, get);
  assert.deepEqual(list.paths, ['skills/.curated/demo', 'skills/.curated/demo2']);
  const item = await githubSkills({ repo: 'openai/skills', folder: list.paths[0], revision: sha }, get);
  assert.deepEqual(item.files, { 'SKILL.md': 'Demo' });
  await assert.rejects(githubSkills({ repo: 'https://user:pass@example.org/root' }, get));
  for (const folder of ['private', list.paths[1]])
    await assert.rejects(githubSkills({ repo: 'openai/skills', folder, revision: sha }, get), {
      code: 'bad-request',
    });
  await assert.rejects(githubSkills({ repo: 'openai/skills', folder: list.paths[0], revision: 'old' }, get), {
    code: 'source-changed',
  });
});

test('skill assets are retained as bytes, nested private files are rejected', async (t) => {
  const { root } = await fixture(t);
  const { importPackage } = await import('../agent-host/lib/agents/codex-import.js');
  const files = {
    'SKILL.md': '---\nname: sample\ndescription: Test\n---\nTest',
    'assets/logo.png': { base64: 'iVBORw0KGgo=' },
  };
  const result = await importPackage({ action: 'importSkill', files }, { HOME: root });
  const { readFile } = await import('node:fs/promises');
  assert.equal((await readFile(join(result.path, '../assets/logo.png'))).toString('base64'), 'iVBORw0KGgo=');
  await assert.rejects(
    importPackage({ action: 'importSkill', files: { ...files, 'scripts/.env': 'TOKEN=a' } }, { HOME: root }),
    { code: 'bad-request' },
  );
});

test('GitHub source cannot include credentials', async (t) => {
  const { call } = await fixture(t);
  await assert.rejects(
    call('addSource', { source: 'https://user:secret@github.com/acme/example' }, 'missing-dsh-test-bin'),
    { code: 'bad-request' },
  );
});

test(
  'local skill round trips with native discovery and removal',
  { skip: !process.env.TEST_CODEX },
  async (t) => {
    const { call } = await fixture(t);
    const files = { 'SKILL.md': '---\nname: sample\ndescription: A sample\n---\nExample' };
    const { path } = await call('importSkill', { scope: 'user', files });
    assert.ok((await call('list')).skills.some((s) => s.path === path));
    assert.equal((await call('readSkill', { path })).text, files['SKILL.md']);
    await call('skill', { path, enabled: false });
    assert.equal((await call('list')).skills.find((s) => s.path === path).enabled, false);
    await call('skill', { path, enabled: true });
    await call('deleteSkill', { path, confirmed: true });
    assert.equal(
      (await call('list')).skills.some((s) => s.path === path),
      false,
    );
  },
);

test(
  'user-level operations cannot replay a handle from a different host profile',
  { skip: !process.env.TEST_CODEX },
  async (t) => {
    const first = await fixture(t);
    const second = await fixture(t);
    const a = await first.call('list');
    const b = await second.call('list');
    assert.ok(a.target && b.target && a.target !== b.target);
    await assert.rejects(
      second.call('importSkill', {
        target: a.target,
        scope: 'user',
        files: { 'SKILL.md': '---\nname: stale\ndescription: Test\n---\nHi' },
      }),
      { code: 'codex-target-changed' },
    );
  },
);

test('copy preserves permitted skill files, licenses and origin, refuses links', async (t) => {
  const { root } = await fixture(t);
  const { skillFile } = await import('../agent-host/lib/agents/codex-import.js');
  const { symlink } = await import('node:fs/promises');
  const skill = { path: join(root, 'SKILL.md'), name: 'demo:hi', pluginId: 'demo@market', scope: 'user' };
  await writeFile(skill.path, 'hello');
  await mkdir(join(root, 'scripts'));
  await writeFile(join(root, 'scripts', 'hello.py'), 'print(1)');
  await writeFile(join(root, 'LICENSE'), 'test');
  await writeFile(join(root, 'unrelated.txt'), 'outside');
  const copy = () => skillFile({ action: 'readSkill', bundle: true }, skill, { HOME: root }, '1.0.0');
  const { files } = await copy();
  assert.equal(files['scripts/hello.py'], 'print(1)');
  assert.equal(files.LICENSE, 'test');
  assert.equal(files['unrelated.txt'], undefined);
  const source = JSON.parse(files['.dsh-origin.json']);
  assert.equal(source.version, '1.0.0');
  assert.equal(source.plugin, 'demo@market');
  assert.equal(source.sha256['SKILL.md'].length, 64);
  await symlink(join(root, 'unrelated.txt'), join(root, 'scripts', 'link'));
  await assert.rejects(copy(), { code: 'bad-request' });
});

test('official catalog uses pinned public metadata only and never grants an install', async () => {
  const { officialCatalog } = await import('../agent-host/lib/agents/codex-github.js');
  const sha = 'a'.repeat(40);
  const get = async (url) => {
    if (url === 'https://api.github.com/repos/openai/plugins/commits/HEAD') return { sha };
    if (url.endsWith(sha + '/.agents/plugins/marketplace.json'))
      return JSON.stringify({
        name: 'openai-curated',
        plugins: [{ name: 'docs', category: 'Tools', policy: { installation: 'AVAILABLE' } }],
      });
    assert.equal(
      url,
      'https://raw.githubusercontent.com/openai/plugins/' + sha + '/plugins/docs/.codex-plugin/plugin.json',
    );
    return JSON.stringify({ name: 'docs', description: 'Demo', interface: { displayName: 'Example' } });
  };
  const [p] = (await officialCatalog({}, get)).plugins;
  assert.equal(p.installPolicy, 'NOT_AVAILABLE');
  assert.equal(p.preview, true);
  assert.equal((await officialCatalog({ name: p.name, revision: sha }, get)).description, 'Demo');
  await assert.rejects(officialCatalog({ name: '../etc', revision: sha }, get), { code: 'bad-request' });
});

test(
  'a stalled market does not block local data, skill discovery or installed plugins',
  { skip: process.platform === 'win32', timeout: 6000 },
  async (t) => {
    const { root } = await fixture(t);
    const { extensions } = await import('../agent-host/lib/agents/codex-extensions.js');
    const { readFile } = await import('node:fs/promises');
    const exe = join(root, 'slow-catalog');
    const env = { PATH: process.env.PATH, HOME: root, CODEX_HOME: join(root, 'codex') };
    await mkdir(join(root, '.agents/skills/demo'), { recursive: true });
    await writeFile(join(root, '.agents/skills/demo/SKILL.md'), '---\nname: demo\ndescription: Hello\n---');
    await writeFile(join(env.CODEX_HOME, 'config.toml'), '[plugins."ok@store"]\nenabled = true\n');
    await writeFile(
      exe,
      `#!/usr/bin/env node
const fs=require('node:fs');
fs.appendFileSync(process.env.HOME+'/launches','1');
require('node:readline').createInterface({input:process.stdin}).on('line',line=>{
 const {method,id}=JSON.parse(line);
 if(!id)return;
 const send=result=>console.log(JSON.stringify({id,result}));
 if(method==='initialize')send({userAgent:'codex/0.177.4'});
 if(method==='plugin/list')setTimeout(()=>send({marketplaces:[],marketplaceLoadErrors:[]}),1800);
 if(method==='plugin/installed')send({marketplaces:[{name:'store',plugins:[{id:'ok@store',name:'ok',installed:true}]}]});
 if(method==='skills/list')send({data:[{skills:[{name:'demo',enabled:true}]}]});
});`,
      { mode: 0o700 },
    );
    const request = (section) => extensions({ action: 'list', section }, { exe, env });
    const local = await request('snapshot');
    assert.equal(local.skills[0].name, 'demo');
    assert.equal(local.plugins[0].id, 'ok@store');
    await assert.rejects(readFile(join(root, 'launches')), { code: 'ENOENT' });
    let finished = false;
    const market = request('market').then(() => {
      finished = true;
    });
    const [skills, installed] = await Promise.all([request('skills'), request('installed')]);
    assert.equal(skills.skills[0].enabled, true);
    assert.equal(installed.plugins[0].name, 'ok');
    assert.equal(finished, false);
    assert.equal(await readFile(join(root, 'launches'), 'utf8'), '1');
    await writeFile(join(env.CODEX_HOME, 'auth.json'), '{}');
    await request('skills');
    assert.equal(await readFile(join(root, 'launches'), 'utf8'), '11');
    await market;
  },
);

test(
  'slow signed-in global catalog survives the old 15s cutoff and coalesces refreshes',
  {
    skip: process.platform === 'win32',
    timeout: 27000,
  },
  async (t) => {
    const { root } = await fixture(t);
    const { extensions } = await import('../agent-host/lib/agents/codex-extensions.js');
    const { readFile } = await import('node:fs/promises');
    const exe = join(root, 'global-catalog');
    const env = { PATH: process.env.PATH, HOME: root, CODEX_HOME: join(root, 'codex') };
    await writeFile(
      exe,
      `#!/usr/bin/env node
const fs = require('node:fs');
require('node:readline').createInterface({input:process.stdin}).on('line',line=>{
 const {method,id,params}=JSON.parse(line);
 if (!id) return;
 const send=result=>console.log(JSON.stringify({id,result}));
 if(method==='initialize')send({userAgent:'codex/0.177.4'});
 if(method==='account/read')send({account:{type:'chatgpt'}});
 if(method==='plugin/list') {
   if(params.marketplaceKinds) return send({marketplaces:[]});
   fs.appendFileSync(process.env.HOME+'/global','1');
   const name='openai-curated-remote';
   setTimeout(()=>send({marketplaces:[{name,plugins:[{id:'extra@'+name,name:'extra',availability:'AVAILABLE'}]}]}),16000);
 }
});`,
      { mode: 0o700 },
    );
    const list = (refresh) => extensions({ action: 'list', section: 'market', refresh }, { exe, env });
    const [first, second] = await Promise.all([list(false), list(true)]);
    assert.equal(first.plugins[0].id, 'extra@openai-curated-remote');
    assert.equal(first.plugins[0].localMarket, false);
    assert.deepEqual(first, second);
    assert.equal(await readFile(join(root, 'global'), 'utf8'), '1');
  },
);
