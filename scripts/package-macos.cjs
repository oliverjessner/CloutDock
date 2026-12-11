#!/usr/bin/env node
'use strict';

const crypto = require('node:crypto');
const fs = require('node:fs');
const path = require('node:path');
const { execFile } = require('node:child_process');
const { promisify } = require('node:util');

const execFileAsync = promisify(execFile);
const ARCHITECTURE = 'arm64';
const MANIFEST_NAME = 'manifest.json';

async function runCommand(command, args, { cwd }) {
  try {
    return await execFileAsync(command, args, {
      cwd, encoding: 'utf8', maxBuffer: 4 * 1024 * 1024, timeout: 15 * 60 * 1000,
      windowsHide: true,
    });
  } catch (error) {
    const detail = String(error.stderr || error.message).trim().slice(-4_000);
    throw new Error(`${path.basename(command)} failed: ${detail}`, { cause: error });
  }
}

function regularFile(filename) {
  try { return fs.lstatSync(filename).isFile(); }
  catch { return false; }
}

async function sha256File(filename) {
  const hash = crypto.createHash('sha256');
  for await (const chunk of fs.createReadStream(filename)) hash.update(chunk);
  return hash.digest('hex');
}

function readVersion(root) {
  const version = JSON.parse(fs.readFileSync(path.join(root, 'package.json'), 'utf8')).version;
  if (typeof version !== 'string' || !/^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$/.test(version)) {
    throw new Error('package.json needs a stable numeric X.Y.Z version.');
  }
  return version;
}

function packagedChromeExecutables(appPath) {
  const cache = path.join(appPath, 'Contents', 'Resources', 'engine', 'node_modules', 'fetchary', '.fetchary-browsers', 'chrome');
  if (!fs.existsSync(cache)) return [];
  return fs.readdirSync(cache, { withFileTypes: true })
    .filter(entry => entry.isDirectory() && entry.name.startsWith('mac_arm-'))
    .map(entry => path.join(cache, entry.name, 'chrome-mac-arm64', 'Google Chrome for Testing.app', 'Contents', 'MacOS', 'Google Chrome for Testing'))
    .filter(regularFile);
}

async function inspectBundle({ root, appPath, version, run }) {
  if (!fs.existsSync(appPath) || !fs.lstatSync(appPath).isDirectory()) {
    throw new Error(`The built app is missing: ${appPath}. Run npm run build:macos first.`);
  }
  const plist = path.join(appPath, 'Contents', 'Info.plist');
  const bundleVersion = String((await run('/usr/bin/plutil', ['-extract', 'CFBundleShortVersionString', 'raw', '-o', '-', plist], { cwd: root })).stdout).trim();
  if (bundleVersion !== version) {
    throw new Error(`The built app has version ${bundleVersion}; package.json has ${version}. Rebuild the app first.`);
  }
  const buildVersion = String((await run('/usr/bin/plutil', ['-extract', 'CFBundleVersion', 'raw', '-o', '-', plist], { cwd: root })).stdout).trim();
  if (buildVersion !== version) {
    throw new Error(`The built app has build version ${buildVersion}; package.json has ${version}. Rebuild the app first.`);
  }
  const executableName = String((await run('/usr/bin/plutil', ['-extract', 'CFBundleExecutable', 'raw', '-o', '-', plist], { cwd: root })).stdout).trim();
  if (executableName !== 'CloutDock') throw new Error('The bundle does not declare the CloutDock executable.');
  const executables = [
    path.join(appPath, 'Contents', 'MacOS', 'CloutDock'),
    path.join(appPath, 'Contents', 'MacOS', 'runtime', 'node'),
  ];
  const browsers = packagedChromeExecutables(appPath);
  if (!browsers.length) throw new Error('The packaged Apple Silicon browser is missing. Rebuild the app first.');
  executables.push(...browsers);
  for (const executable of executables) {
    if (!regularFile(executable)) throw new Error(`A bundled executable is missing: ${executable}`);
    const architectures = String((await run('/usr/bin/lipo', ['-archs', executable], { cwd: root })).stdout).trim().split(/\s+/);
    if (architectures.length !== 1 || architectures[0] !== ARCHITECTURE) {
      throw new Error(`Only arm64 release bundles are supported; ${executable} reports ${architectures.join(' ')}.`);
    }
  }
  // Verification preserves all existing signatures, including upstream Chrome.
  // A valid local ad-hoc signature does not establish notarization.
  await run('/usr/bin/codesign', ['--verify', '--deep', '--strict', appPath], { cwd: root });
}

async function existingPackage({ releaseDirectory, manifestPath, expected }) {
  if (!fs.existsSync(releaseDirectory)) return null;
  if (!fs.lstatSync(releaseDirectory).isDirectory()) throw new Error(`The release output is not a directory: ${releaseDirectory}`);
  if (!regularFile(manifestPath)) throw new Error(`Existing release is incomplete; inspect ${releaseDirectory}.`);
  let manifest;
  try { manifest = JSON.parse(fs.readFileSync(manifestPath, 'utf8')); }
  catch (error) { throw new Error(`Existing release manifest is invalid: ${manifestPath}`, { cause: error }); }
  for (const field of ['version', 'tag', 'architecture', 'asset', 'sourceCommit']) {
    if (manifest[field] !== expected[field]) {
      throw new Error(`Existing release ${field} does not match; inspect ${releaseDirectory}. Nothing was overwritten.`);
    }
  }
  if (!/^[a-f0-9]{64}$/.test(manifest.sha256 ?? '')) throw new Error(`Existing release checksum is invalid: ${manifestPath}`);
  const assetPath = path.join(releaseDirectory, expected.asset);
  const checksumPath = path.join(releaseDirectory, 'SHA256SUMS');
  if (!regularFile(assetPath) || !regularFile(checksumPath)) throw new Error(`Existing release is incomplete; inspect ${releaseDirectory}.`);
  const hash = await sha256File(assetPath);
  const sums = fs.readFileSync(checksumPath, 'utf8');
  if (hash !== manifest.sha256 || sums !== `${hash}  ${expected.asset}\n`) {
    throw new Error(`Existing release checksums do not match; inspect ${releaseDirectory}. Nothing was overwritten.`);
  }
  return { version: manifest.version, architecture: ARCHITECTURE, assetPath, sha256: hash, manifestPath };
}

/** Package an existing, verified .app. This function never builds or launches it. */
async function buildPackage({
  root = path.resolve(__dirname, '..'), run = runCommand,
  platform = process.platform, architecture = process.arch, dryRun = false,
} = {}) {
  root = path.resolve(root);
  if (platform !== 'darwin' || architecture !== ARCHITECTURE) {
    throw new Error('The macOS release package must be created on an Apple Silicon Mac.');
  }
  const version = readVersion(root);
  const appPath = path.join(root, 'dist', 'CloutDock.app');
  const releasesDirectory = path.join(root, 'dist', 'releases');
  const releaseDirectory = path.join(releasesDirectory, `v${version}`);
  const asset = `CloutDock-${version}-${ARCHITECTURE}.dmg`;
  const assetPath = path.join(releaseDirectory, asset);
  const manifestPath = path.join(releaseDirectory, MANIFEST_NAME);
  await inspectBundle({ root, appPath, version, run });
  const sourceCommit = String((await run('/usr/bin/git', ['rev-parse', 'HEAD'], { cwd: root })).stdout).trim();
  if (!/^(?:[a-f0-9]{40}|[a-f0-9]{64})$/.test(sourceCommit)) throw new Error('Cannot determine the release source commit.');
  const metadata = { version, tag: `v${version}`, architecture: ARCHITECTURE, asset, sourceCommit };
  if (dryRun) return { version, architecture: ARCHITECTURE, assetPath, sha256: null, manifestPath, dryRun: true, sourceCommit };
  const existing = await existingPackage({ releaseDirectory, manifestPath, expected: metadata });
  if (existing) return existing;

  fs.mkdirSync(releasesDirectory, { recursive: true });
  const stage = fs.mkdtempSync(path.join(releasesDirectory, `.cloutdock-package-v${version}-`));
  const contents = path.join(stage, 'contents');
  const stagedAsset = path.join(stage, asset);
  try {
    fs.mkdirSync(contents);
    await run('/usr/bin/ditto', [appPath, path.join(contents, 'CloutDock.app')], { cwd: root });
    fs.symlinkSync('/Applications', path.join(contents, 'Applications'));
    await run('/usr/bin/hdiutil', ['create', '-volname', 'CloutDock', '-srcfolder', contents, '-format', 'UDZO', '-fs', 'HFS+', '-o', stagedAsset], { cwd: root });
    if (!regularFile(stagedAsset) || fs.statSync(stagedAsset).size === 0) throw new Error('hdiutil did not produce a disk image.');
    await run('/usr/bin/hdiutil', ['verify', stagedAsset], { cwd: root });
    const sha256 = await sha256File(stagedAsset);
    const manifest = { ...metadata, sha256 };
    fs.writeFileSync(path.join(stage, 'SHA256SUMS'), `${sha256}  ${asset}\n`, { flag: 'wx' });
    fs.writeFileSync(path.join(stage, MANIFEST_NAME), `${JSON.stringify(manifest, null, 2)}\n`, { flag: 'wx' });
    fs.rmSync(contents, { recursive: true });

    // Reserve a new output directory exclusively. Fully prepared files are
    // linked without replacing existing paths; the manifest is the final marker.
    fs.mkdirSync(releaseDirectory);
    for (const filename of [asset, 'SHA256SUMS', MANIFEST_NAME]) {
      fs.linkSync(path.join(stage, filename), path.join(releaseDirectory, filename));
    }
    fs.rmSync(stage, { recursive: true });
    return { version, architecture: ARCHITECTURE, assetPath, sha256, manifestPath };
  } catch (error) {
    throw new Error(`Packaging failed. Files remain for inspection at ${stage}. ${error.message}`, { cause: error });
  }
}

async function main(args = process.argv.slice(2)) {
  if (args.length === 1 && args[0] === '--help') {
    process.stdout.write('Usage: node scripts/package-macos.cjs [--dry-run]\n');
    return;
  }
  if (args.some(argument => argument !== '--dry-run') || args.length > 1) throw new Error('Usage: node scripts/package-macos.cjs [--dry-run]');
  const result = await buildPackage({ dryRun: args.includes('--dry-run') });
  process.stdout.write(`${JSON.stringify(result, null, 2)}\n`);
}

if (require.main === module) main().catch(error => { process.stderr.write(`${error.message}\n`); process.exitCode = 1; });
module.exports = { buildPackage, sha256File };
