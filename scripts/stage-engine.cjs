'use strict';

const fs = require('node:fs');
const path = require('node:path');

function exists(filename) {
  try { fs.lstatSync(filename); return true; }
  catch (error) { if (error.code === 'ENOENT') return false; throw error; }
}

function readJSON(filename) { return JSON.parse(fs.readFileSync(filename, 'utf8')); }

function assertSourceLayout(directory) {
  const root = path.resolve(directory);
  for (const obsolete of ['engine/package.json', 'engine/package-lock.json', 'engine/node_modules']) {
    if (exists(path.join(root, obsolete))) {
      throw new Error(`Obsolete ${obsolete} shadows the root package. Move it out of engine/ and run npm ci in the project root.`);
    }
  }
  const manifest = readJSON(path.join(root, 'package.json'));
  const lock = readJSON(path.join(root, 'package-lock.json'));
  if (manifest.name !== 'cloutdock' || !/^\d+\.\d+\.\d+$/.test(manifest.dependencies?.fetchary ?? '')
      || lock.name !== manifest.name || lock.version !== manifest.version
      || lock.packages?.['']?.name !== manifest.name || lock.packages?.['']?.version !== manifest.version
      || lock.packages?.['']?.dependencies?.fetchary !== manifest.dependencies.fetchary
      || lock.packages?.['node_modules/fetchary']?.version !== manifest.dependencies.fetchary) {
    throw new Error('The root package.json and package-lock.json must agree on the app and exact Fetchary version. Run npm install in the project root.');
  }
  if (!fs.statSync(path.join(root, 'engine', 'worker.cjs')).isFile()) throw new Error('The engine worker is missing.');
  return { root, manifest, lock };
}

function inside(parent, child) {
  const relative = path.relative(parent, child);
  return relative === '' || !path.isAbsolute(relative) && relative !== '..' && !relative.startsWith(`..${path.sep}`);
}

function stageEngine({ root: directory, destination: target }) {
  const { root, manifest } = assertSourceLayout(directory);
  const destination = path.resolve(target);
  const sourceEngine = path.join(root, 'engine');
  const modules = path.join(root, 'node_modules');
  if (inside(destination, root) || inside(sourceEngine, destination) || inside(modules, destination)) {
    throw new Error('Engine staging must not overwrite the project, engine source or installed dependencies.');
  }
  if (exists(destination) && (fs.lstatSync(destination).isSymbolicLink() || !fs.statSync(destination).isDirectory()
      || fs.readdirSync(destination).length !== 0)) throw new Error('The engine staging directory must be empty.');
  const installed = readJSON(path.join(modules, 'fetchary', 'package.json'));
  if (installed.version !== manifest.dependencies.fetchary) throw new Error('Installed Fetchary does not match package.json. Run npm ci in the project root.');
  fs.mkdirSync(destination, { recursive: true });
  for (const filename of ['package.json', 'package-lock.json']) fs.copyFileSync(path.join(root, filename), path.join(destination, filename));
  for (const entry of fs.readdirSync(sourceEngine, { withFileTypes: true })) {
    if (entry.isFile() && entry.name.endsWith('.cjs')) fs.copyFileSync(path.join(sourceEngine, entry.name), path.join(destination, entry.name));
  }
  if (exists(path.join(sourceEngine, 'lib'))) fs.cpSync(path.join(sourceEngine, 'lib'), path.join(destination, 'lib'), { recursive: true, errorOnExist: true, force: false, verbatimSymlinks: true });
  fs.cpSync(modules, path.join(destination, 'node_modules'), { recursive: true, errorOnExist: true, force: false, verbatimSymlinks: true });
  return { destination, version: manifest.version, fetcharyVersion: installed.version };
}

if (require.main === module) {
  try {
    const args = process.argv.slice(2);
    if (args.length === 2 && args[0] === '--check-root') assertSourceLayout(args[1]);
    else if (args.length === 2) stageEngine({ root: args[0], destination: args[1] });
    else throw new Error('Usage: node scripts/stage-engine.cjs --check-root PROJECT | PROJECT DESTINATION');
  } catch (error) { process.stderr.write(`${error.message}\n`); process.exitCode = 1; }
}

module.exports = { assertSourceLayout, stageEngine };
