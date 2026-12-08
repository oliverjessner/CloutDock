#!/usr/bin/env node
'use strict';

// npm's literal publish command can run the app's same-named lifecycle script
// even for --dry-run. Stop before packing or reaching the GitHub publisher.
console.error('CloutDock is a private macOS app. Use npm run publish for the app release, or npm run publish -- --dry-run to inspect its plan. Screenshots run automatically in the normal app release workflow.');
process.exitCode = 1;
