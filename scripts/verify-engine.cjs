'use strict';

// Build-time assertion that Chrome lives INSIDE the installed engine. A caller's
// Puppeteer cache or executable must never make a supposedly portable app pass.
const fs = require('node:fs');
const path = require('node:path');
const { createRequire } = require('node:module');

try {
  if (process.argv.length !== 3) throw new Error('Expected the engine directory.');
  const enginePath = path.resolve(process.argv[2]);
  const engineRequire = createRequire(path.join(enginePath, 'package.json'));
  const fetcharyPath = path.dirname(path.dirname(engineRequire.resolve('fetchary')));
  const fetcharyRequire = createRequire(path.join(fetcharyPath, 'package.json'));
  const { Browser, detectBrowserPlatform, computeExecutablePath } = fetcharyRequire('@puppeteer/browsers');
  const { PUPPETEER_REVISIONS } = fetcharyRequire('puppeteer-core/internal/revisions.js');
  const platform = detectBrowserPlatform();
  if (!platform) throw new Error('Chrome is not available for this platform.');
  const cacheDir = path.join(fetcharyPath, '.fetchary-browsers');
  const executable = computeExecutablePath({ browser: Browser.CHROME,
    buildId: PUPPETEER_REVISIONS.chrome, platform, cacheDir });
  fs.accessSync(executable, fs.constants.X_OK);
  const relative = path.relative(fs.realpathSync(cacheDir), fs.realpathSync(executable));
  if (relative.startsWith('..') || path.isAbsolute(relative)) {
    throw new Error('Chrome resolves outside the package-local browser directory.');
  }
  for (const method of ['extractSocialInsights', 'login', 'logout']) {
    if (typeof engineRequire('fetchary')[method] !== 'function') {
      throw new Error(`Fetchary API is missing: ${method}`);
    }
  }
  if (typeof fetcharyRequire('./src/capture/browser-runtime.js').launchBrowser !== 'function') {
    throw new Error('The pinned Fetchary browser launcher has changed.');
  }
  if (typeof fetcharyRequire('./src/capture/http.js').readResource !== 'function'
      || typeof fetcharyRequire('./src/auth/sessions.js').readSession !== 'function') {
    throw new Error('The pinned Fetchary LinkedIn session transport has changed.');
  }
  process.stdout.write('Fetchary-API und mitgelieferter Browser geprüft.\n');
} catch (error) {
  process.stderr.write(`Die Engine ist nicht vollständig portabel: ${error.message}\n`);
  process.exitCode = 1;
}
