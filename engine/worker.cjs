#!/usr/bin/env node
'use strict';

const path = require('node:path');
const {BridgeError,JsonLineInput,abortable,runOperation,errorMessage} = require('./bridge.cjs');
const {guardMetaTelemetry} = require('./meta-browser.cjs');
const {createLinkedInSessionFetch} = require('./linkedin-session-fetch.cjs');

// A separate worker process owns each extraction and browser lifetime. The fixed
// Fetchary commit exposes launchBrowser injection but no public dispose method.
// Its launcher only resolves the matching package-local Chrome executable.
function makeBrowserOwner({
  launch = settings => {
    const runtime=path.join(path.dirname(require.resolve('fetchary')),'capture','browser-runtime.js');
    return require(runtime).launchBrowser(settings);
  },
  emit = () => {},
  closeTimeout = 4000,
  killGroup = pid => process.kill(process.platform === 'win32' ? pid : -pid, 'SIGKILL'),
} = {}) {
  const browsers = new Set();
  let closing = false;
  async function closeOne(browser) {
    let timer;
    try {
      await Promise.race([
        Promise.resolve().then(()=>browser.close()).catch(()=>{}),
        new Promise(resolve=>{timer=setTimeout(resolve,closeTimeout);}),
      ]);
    } finally {
      clearTimeout(timer);
      // Graceful close is preferred; kill only a still-alive browser we launched.
      const child=browser.process?.();
      if(child && child.exitCode===null && child.signalCode===null) {
        // Puppeteer launches Chrome in its own process group on macOS. Killing
        // only the browser parent can strand its renderer and utility children.
        try{killGroup(child.pid);}catch{try{child.kill('SIGKILL');}catch{}}
      }
      browsers.delete(browser);
    }
  }
  return {
    async launchBrowser(settings) {
      if(closing)throw new BridgeError('cancelled','Vorgang beendet.');
      const browser=await launch(settings);
      browsers.add(browser);
      const pid=browser.process?.()?.pid;
      if(Number.isSafeInteger(pid) && pid>0)emit({type:'browser_pid',pid});
      if(closing || settings.signal?.aborted){await closeOne(browser);throw new BridgeError('cancelled','Vorgang beendet.');}
      // Track ownership before adapting the browser so an unexpected wrapper
      // failure still reaches the worker's browser cleanup. Visible login is
      // unchanged; extraction omits only optional /ajax/bz analytics uploads
      // on the exact Instagram/Threads hosts verified by live diagnostics.
      if(settings.headless === true)guardMetaTelemetry(browser);
      return browser;
    },
    async close(){closing=true;await Promise.allSettled([...browsers].map(closeOne));},
  };
}

function sanitizeEnvironment(environment = process.env) {
  // The app bundles its own Node, Fetchary and package-local Chrome. Never let
  // a shell's Puppeteer settings point this worker at another executable/cache.
  for(const key of Object.keys(environment)) {
    if(key.startsWith('PUPPETEER_') || ['NODE_OPTIONS','NODE_PATH','NODE_EXTRA_CA_CERTS','NODE_TLS_REJECT_UNAUTHORIZED'].includes(key)) delete environment[key];
  }
}

async function main({durationOverride} = {}) {
  sanitizeEnvironment();
  const operation=process.argv[2];
  const input=new JsonLineInput(process.stdin,{maxMessages:operation==='login'?2:1});
  const controller=new AbortController();
  const abort=()=>controller.abort(new BridgeError('cancelled','Vorgang abgebrochen.'));
  process.on('SIGTERM',abort);process.on('SIGINT',abort);
  const duration=durationOverride ?? (operation==='login'?305_000:65_000);
  const timer=setTimeout(()=>controller.abort(new BridgeError('deadline','Der Vorgang hat zu lange gedauert.')),duration);
  const emit=value=>process.stdout.write(`${JSON.stringify(value)}\n`);
  const owner=makeBrowserOwner({emit});
  try {
    if(!['fetch','login','logout'].includes(operation)) throw new BridgeError('invalid_operation','Der angeforderte Vorgang ist unbekannt.');
    if(Number(process.versions.node.split('.')[0])<26) throw new BridgeError('runtime_version','Fetchary benötigt Node.js 26 oder neuer. Bitte die App mit dieser Version erstellen.');
    const request=await abortable(input.read(),controller.signal);
    let api;
    try{api=require('fetchary');}catch{throw new BridgeError('engine_unavailable','Fetchary ist nicht vollständig installiert. Bitte die App erneut erstellen.');}
    const result=await runOperation(operation,request,{
      api,signal:controller.signal,emit,readAction:()=>input.read(),launchBrowser:settings=>owner.launchBrowser(settings),
      createSessionFetch:createLinkedInSessionFetch,
    });
    await owner.close();
    emit(result);
  }catch(error){
    await owner.close();
    emit({type:'error',message:errorMessage(error),code:error instanceof BridgeError?error.code:'operation_failed'});
    process.exitCode=1;
  }finally{
    clearTimeout(timer);input.close();controller.abort();
    process.removeListener('SIGTERM',abort);process.removeListener('SIGINT',abort);
    // Fetchary can retain HTTP pools; no open process or timer is needed between
    // refreshes. Let the flushed NDJSON response reach the native host first.
    await new Promise(resolve=>process.stdout.write('',resolve));
  }
}

if(require.main===module) main().then(()=>process.exit(process.exitCode??0),()=>{process.stderr.write('CloutDock worker failed.\n');process.exit(1);});
module.exports={makeBrowserOwner,sanitizeEnvironment,main};
