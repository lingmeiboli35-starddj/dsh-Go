import { AgentError } from './errors.js';

const invalid = () => new AgentError('bad-request', 'Use a public owner/repository and a supported skill folder');
async function download(url) {
  const response = await fetch(url, { redirect: 'error', signal: AbortSignal.timeout(20000) });
  if (!response.ok) throw new AgentError('github-unavailable', 'GitHub HTTP ' + response.status);
  if (url.startsWith('https://api.github.com/')) return response.json();
  const bytes = await response.arrayBuffer();
  if (/\.(png|jpg|jpeg|webp|gif|ico)$/i.test(url)) return { base64: Buffer.from(bytes).toString('base64') };
  return new TextDecoder('utf8', { fatal: true }).decode(bytes);
}

export async function githubSkills({ repo, folder, revision }, get = download) {
  if (typeof repo !== 'string' || !/^[-\w]+\/[\w-][.\w-]*$/.test(repo)) throw invalid();
  const base = 'https://api.github.com/repos/' + repo;
  const { sha } = await get(base + '/commits/HEAD');
  if (!/^[0-9a-f]{40}$/.test(sha) || (folder && revision !== sha))
    throw new AgentError('source-changed', 'Refresh the source');
  const { tree, truncated } = await get(base + '/git/trees/' + sha + '?recursive=1');
  if (truncated) throw invalid();
  const paths = tree
    .filter((f) => f.type === 'blob' && f.mode === '100644' && /(^|\/)SKILL\.md$/.test(f.path))
    .map((f) => f.path.slice(0, -9) || '.')
    .filter((p) => repo.toLowerCase() !== 'openai/skills' || p.startsWith('skills/.curated/'));
  if (!folder) return { paths, revision: sha };
  if (!paths.includes(folder)) throw invalid();
  const prefix = folder === '.' ? '' : folder + '/';
  const entries = tree.filter(
    (f) => f.type !== 'tree' && f.path.startsWith(prefix) && !f.path.startsWith('.github/'),
  );
  if (entries.length > 256 || entries.reduce((a, f) => a + f.size, 0) > 2 * 1024 * 1024) throw invalid();
  for (const f of entries)
    if (!['100644', '100755'].includes(f.mode) || f.path.split('/').some((p) => p === '..' || p === '.'))
      throw invalid();
  const files = {};
  for (let i = 0; i < entries.length; i += 6) {
    await Promise.all(
      entries.slice(i, i + 6).map(async (f) => {
        const url =
          'https://raw.githubusercontent.com/' +
          repo +
          '/' +
          sha +
          '/' +
          f.path.split('/').map(encodeURIComponent).join('/');
        files[f.path.slice(prefix.length)] = await get(url);
      }),
    );
  }
  return { files, revision: sha };
}
