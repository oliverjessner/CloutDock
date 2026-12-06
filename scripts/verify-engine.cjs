'use strict';

// Build-time assertion that Chrome lives INSIDE the installed engine. A caller's
// Puppeteer cache or executable must never make a supposedly portable app pass.
const fs = require('node:fs');
const path = require('node:path');
const { createRequire } = require('node:module');

function inside(parent, child) {
  const relative = path.relative(parent, child);
  return relative === '' || !path.isAbsolute(relative) && relative !== '..' && !relative.startsWith(`..${path.sep}`);
}

try {
  if (process.argv.length !== 3) throw new Error('Expected the project root or packaged engine directory.');
  const enginePath = path.resolve(process.argv[2]);
  const engineRequire = createRequire(path.join(enginePath, 'package.json'));
  const resolved = fs.realpathSync(engineRequire.resolve('fetchary'));
  const packageRoot = fs.realpathSync(enginePath);
  const modulesRoot = fs.realpathSync(path.join(enginePath, 'node_modules'));
  const fetcharyPath = fs.realpathSync(path.join(enginePath, 'node_modules', 'fetchary'));
  if (!inside(packageRoot, modulesRoot) || !inside(modulesRoot, fetcharyPath) || !inside(fetcharyPath, resolved)) {
    throw new Error('Fetchary resolves outside the package-local dependency tree. Run npm ci in the project root.');
  }
  const manifest = JSON.parse(fs.readFileSync(path.join(enginePath, 'package.json'), 'utf8'));
  const installed = JSON.parse(fs.readFileSync(path.join(fetcharyPath, 'package.json'), 'utf8'));
  if (installed.version !== manifest.dependencies?.fetchary) throw new Error('Installed Fetchary does not match the root package version. Run npm ci in the project root.');
  const fetcharyRequire = createRequire(path.join(fetcharyPath, 'package.json'));
  const { Browser, detectBrowserPlatform, computeExecutablePath } = fetcharyRequire('@puppeteer/browsers');
  const { PUPPETEER_REVISIONS } = fetcharyRequire('puppeteer-core/internal/revisions.js');
  const platform = detectBrowserPlatform();
  if (!platform) throw new Error('Chrome is not available for this platform.');
  const cacheDir = path.join(fetcharyPath, '.fetchary-browsers');
  const realCache = fs.realpathSync(cacheDir);
  if (!inside(fetcharyPath, realCache)) throw new Error('Chrome cache resolves outside the installed Fetchary package.');
  const executable = computeExecutablePath({ browser: Browser.CHROME,
    buildId: PUPPETEER_REVISIONS.chrome, platform, cacheDir });
  fs.accessSync(executable, fs.constants.X_OK);
  if (!inside(realCache, fs.realpathSync(executable))) {
    throw new Error('Chrome resolves outside the package-local browser directory.');
  }
  for (const method of ['extractSocialInsights', 'extractPosts', 'extractVideos', 'login', 'logout']) {
    if (typeof engineRequire('fetchary')[method] !== 'function') {
      throw new Error(`Fetchary API is missing: ${method}`);
    }
  }
  if (typeof fetcharyRequire('./src/capture/browser-runtime.js').launchBrowser !== 'function') {
    throw new Error('The pinned Fetchary browser launcher has changed.');
  }
  process.stdout.write('Fetchary-API und mitgelieferter Browser geprüft.\n');
} catch (error) {
  process.stderr.write(`Die Engine ist nicht vollständig portabel: ${error.message}\n`);
  process.exitCode = 1;
}
