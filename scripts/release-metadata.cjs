'use strict';

const {spawnSync} = require('node:child_process');
const {randomUUID} = require('node:crypto');
const fs = require('node:fs/promises');
const path = require('node:path');

const stableVersion = /^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)$/;
const sourcePaths = ['package.json', 'package-lock.json', 'Resources/Info.plist', 'docs/changelog.md'];

function versionOf(value) {
  if (typeof value !== 'string' || !stableVersion.test(value)) throw new Error('package.json must have a stable X.Y.Z version.');
  return value;
}

function stampBundleVersion(plist, version) {
  versionOf(version);
  if (typeof plist !== 'string' || !/<plist\b[^>]*>[\s\S]*<dict>[\s\S]*<\/dict>[\s\S]*<\/plist>/.test(plist)) {
    throw new Error('Info.plist must be an XML property list.');
  }
  for (const key of ['CFBundleShortVersionString', 'CFBundleVersion']) {
    const keys = new RegExp(`<key>\\s*${key}\\s*<\\/key>`, 'g');
    const values = new RegExp(`(<key>\\s*${key}\\s*<\\/key>\\s*<string>)[^<]*(<\\/string>)`, 'g');
    if ([...plist.matchAll(keys)].length !== 1 || [...plist.matchAll(values)].length !== 1) {
      throw new Error(`Info.plist must contain exactly one string value for ${key}.`);
    }
    plist = plist.replace(values, (_match, opening, closing) => opening + version + closing);
  }
  return plist;
}

async function sourceFile(root, relative) {
  const file = path.join(root, relative);
  const info = await fs.lstat(file);
  if (!info.isFile() || info.isSymbolicLink() || await fs.realpath(path.dirname(file)) !== path.dirname(file)) {
    throw new Error(`Release metadata must be a regular file without symbolic links: ${relative}`);
  }
  return {path: relative, before: await fs.readFile(file, 'utf8'), mode: info.mode & 0o777};
}

function parseJSON(source) {
  try { return JSON.parse(source.before); }
  catch (error) { throw new Error(`Invalid release metadata JSON: ${source.path}`, {cause: error}); }
}

function sameVersionOrder(left, right) {
  const a = left.split('.').map(BigInt), b = right.split('.').map(BigInt);
  const index = a.findIndex((part, at) => part !== b[at]);
  return index < 0 ? 0 : a[index] < b[index] ? -1 : 1;
}

function gitRunner(command, args, options) {
  return spawnSync(command, args, {...options, encoding: 'utf8', shell: false, maxBuffer: 1024 * 1024});
}

function commitNotes(root, previousVersion, run) {
  if (!previousVersion) return [];
  const options = {cwd: root, timeout: 10_000};
  const tagged = run('git', ['rev-parse', '--verify', `refs/tags/v${previousVersion}^{commit}`], options);
  const sha = String(tagged.stdout || '').trim();
  if (tagged.status !== 0 || !/^(?:[a-f0-9]{40}|[a-f0-9]{64})$/.test(sha)) return [];
  const ancestor = run('git', ['merge-base', '--is-ancestor', sha, 'HEAD'], options);
  if (ancestor.status !== 0) return [];
  const history = run('git', ['log', '--format=%s', '--no-merges', `${sha}..HEAD`], options);
  if (history.status !== 0) throw new Error('Could not read release commit subjects.');
  return [...new Set(String(history.stdout || '').split(/\r?\n/)
    .map(subject => subject.replace(/[\x00-\x1f\x7f]/g, ' ').trim())
    .filter(subject => subject && !/^publish v\d+\.\d+\.\d+$/i.test(subject)))];
}

function syncChangelog(before, version, root, run) {
  const headings = [...before.matchAll(/^#[ \t]+([^\r\n]+?)[ \t]*\r?$/gm)].map(match => ({
    index: match.index, end: match.index + match[0].length, raw: match[0], title: match[1].trim(),
  }));
  if (!headings.length && before.trim()) throw new Error('The changelog must start with a version or Unreleased section.');
  for (const heading of headings) {
    heading.version = heading.title.replace(/^v/, '');
    if (!stableVersion.test(heading.version) && !/^Unreleased$/i.test(heading.title)) {
      throw new Error(`Unrecognized changelog heading: ${heading.title}`);
    }
  }
  const first = headings[0];
  if (headings.slice(1).some(heading => heading.version === version)) throw new Error(`The changelog already contains historical version ${version}.`);
  const released = headings.filter(heading => stableVersion.test(heading.version));
  if (released.some(heading => sameVersionOrder(version, heading.version) < 0)) throw new Error('Refusing to lower the release version below changelog history.');
  const sectionBody = first ? before.slice(first.end, headings[1]?.index ?? before.length).replace(/\r\n/g, '\n').trim() : '';
  if (first?.version === version && sectionBody) return {after: before, body: sectionBody};
  if (first && /^Unreleased$/i.test(first.title) && sectionBody) {
    return {after: before.slice(0, first.index) + `# ${version}${first.raw.endsWith('\r') ? '\r' : ''}` + before.slice(first.end), body: sectionBody};
  }
  const previous = released.find(heading => heading.version !== version)?.version;
  const subjects = commitNotes(root, previous, run);
  const body = subjects.length ? subjects.map(subject => `- ${subject}`).join('\n') : `- Release v${version}.`;
  const eol = before.includes('\r\n') ? '\r\n' : '\n';
  const section = `# ${version}${eol}${eol}${body.replace(/\n/g, eol)}${eol}${eol}`;
  if (first?.version === version) {
    return {after: before.slice(0, first.index) + section + before.slice(headings[1]?.index ?? before.length), body};
  }
  return {after: section + before, body};
}

async function planVersionSync(directory, {run = gitRunner} = {}) {
  const root = await fs.realpath(directory);
  const sources = await Promise.all(sourcePaths.map(relative => sourceFile(root, relative)));
  const [manifestSource, lockSource, plistSource, changelogSource] = sources;
  const manifest = parseJSON(manifestSource), lock = parseJSON(lockSource);
  if (manifest?.name !== 'cloutdock') throw new Error('package.json must name cloutdock.');
  const version = versionOf(manifest.version);
  if (lock?.lockfileVersion !== 3 || lock.name !== manifest.name || !lock.packages || Array.isArray(lock.packages)
      || lock.packages['']?.name !== manifest.name || !stableVersion.test(lock.version || '')
      || !stableVersion.test(lock.packages[''].version || '')) {
    throw new Error('package-lock.json must be a valid v3 CloutDock lockfile with root package identity.');
  }
  let lockAfter = lockSource.before;
  if (lock.version !== version || lock.packages[''].version !== version) {
    lock.version = version;
    lock.packages[''].version = version;
    const indentation = /\n([ \t]+)"/.exec(lockSource.before)?.[1];
    lockAfter = JSON.stringify(lock, null, indentation);
    if (lockSource.before.includes('\r\n')) lockAfter = lockAfter.replace(/\n/g, '\r\n');
    if (lockSource.before.endsWith('\n')) lockAfter += lockSource.before.endsWith('\r\n') ? '\r\n' : '\n';
  }
  const plistAfter = stampBundleVersion(plistSource.before, version);
  const changelog = syncChangelog(changelogSource.before, version, root, run);
  const replacements = new Map([['package-lock.json', lockAfter], ['Resources/Info.plist', plistAfter], ['docs/changelog.md', changelog.after]]);
  const changes = sources.filter(source => replacements.has(source.path) && replacements.get(source.path) !== source.before)
    .map(source => ({path: source.path, before: source.before, after: replacements.get(source.path)}));
  return {version, notes: `# ${version}\n\n${changelog.body}\n`, changes, sources};
}

async function applyVersionSync(directory, plan) {
  const root = await fs.realpath(directory);
  if (!Array.isArray(plan.sources) || plan.sources.length !== sourcePaths.length
      || sourcePaths.some(relative => plan.sources.filter(source => source.path === relative).length !== 1)) {
    throw new Error('Version synchronization needs the original release metadata snapshot.');
  }
  const unchanged = async () => {
    for (const source of plan.sources) {
      const current = await sourceFile(root, source.path);
      if (current.before !== source.before || current.mode !== source.mode) throw new Error(`Release metadata changed during preparation: ${source.path}`);
    }
  };
  await unchanged();
  if (!Array.isArray(plan.changes) || new Set(plan.changes.map(change => change.path)).size !== plan.changes.length
      || plan.changes.some(change => !sourcePaths.slice(1).includes(change.path) || typeof change.after !== 'string'
        || change.before !== plan.sources.find(source => source.path === change.path)?.before)) {
    throw new Error('Invalid version synchronization changes.');
  }
  const staged = [];
  try {
    for (const change of plan.changes) {
      const file = path.join(root, change.path);
      const temporary = path.join(path.dirname(file), `.${path.basename(file)}.release-sync-${randomUUID()}`);
      const mode = plan.sources.find(source => source.path === change.path).mode;
      const handle = await fs.open(temporary, 'wx', mode);
      staged.push({temporary, file});
      try { await handle.writeFile(change.after); await handle.chmod(mode); await handle.sync(); }
      finally { await handle.close(); }
    }
    await unchanged();
    for (const item of staged) await fs.rename(item.temporary, item.file);
    return plan.changes.map(change => change.path);
  } finally {
    await Promise.all(staged.map(item => fs.rm(item.temporary, {force: true})));
  }
}

module.exports = {planVersionSync, applyVersionSync, stampBundleVersion};
