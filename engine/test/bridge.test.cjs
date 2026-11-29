'use strict';

const test=require('node:test');
const assert=require('node:assert/strict');
const {PassThrough}=require('node:stream');
const {BridgeError,validateAccount,validateRequest,normalizeInsight,runOperation,JsonLineInput,abortable,errorMessage}=require('../bridge.cjs');

const account={id:'123e4567-e89b-12d3-a456-426614174000',platform:'github',url:'https://github.com/example',useSession:false};
const request={account,sessionDir:'/private/example/sessions'};
const capturedAt=new Date('2026-11-29T12:00:00Z');
const insight=(changes={})=>({data:{platform:'github',kind:'profile',url:account.url,metrics:{followers:127},status:'available',sources:{followers:{type:'vendor',field:'profile.followers',approximate:false}},unavailable:{},...changes}});

test('HTTPS profile validation canonicalizes tracking links without passing tracking tokens onward',()=>{
  const normalized=validateAccount({...account,url:'https://github.com/example/?tab=followers&utm_source=test#test'});
  assert.equal(normalized.url,'https://github.com/example');
  assert.equal(normalized.useSession,false);
});

test('supported platform profile paths and subscriber channels are accepted',()=>{
  const valid=[
    ['instagram','https://www.instagram.com/example.name'],['tiktok','https://www.tiktok.com/@example'],
    ['linkedin','https://www.linkedin.com/in/example'],['linkedin','https://www.linkedin.com/company/example'],
    ['youtube','https://www.youtube.com/@example'],['youtube','https://www.youtube.com/channel/UC1234'],
    ['x','https://twitter.com/example'],['threads','https://www.threads.net/@example'],
    ['twitch','https://www.twitch.tv/example'],['github','https://github.com/example'],['telegram','https://t.me/s/example'],
  ];
  for(const [platform,url]of valid)assert.equal(validateAccount({...account,platform,url}).platform,platform);
  assert.equal(validateAccount({...account,platform:'threads',url:'https://threads.net/@example'}).url,'https://www.threads.com/@example');
  assert.equal(validateAccount({...account,platform:'telegram',url:'https://t.me/s/example'}).url,'https://t.me/example');
});

test('posts, repositories, service routes, private Telegram links, and mismatched domains are rejected',()=>{
  const invalid=[
    ['github','https://github.com/example/project'],['github','https://github.com/login'],
    ['instagram','https://www.instagram.com/p/AB123'],['instagram','https://www.instagram.com/accounts'],
    ['tiktok','https://www.tiktok.com/@example/video/1'],['youtube','https://www.youtube.com/watch?v=1'],
    ['linkedin','https://www.linkedin.com/posts/example'],['x','https://x.com/example/status/123'],
    ['twitch','https://www.twitch.tv/directory'],['telegram','https://t.me/c/123'],
    ['telegram','https://t.me/+abcdef'],['telegram','https://t.me/example/123'],
    ['github','https://github.com.attacker.example/example'],['github','https://127.0.0.1/example'],
  ];
  for(const [platform,url]of invalid)assert.throws(()=>validateAccount({...account,platform,url}),BridgeError,`${platform} ${url}`);
});

test('credentials, URL ports, insecure schemes, encoded slash, and malformed IDs cannot reach Fetchary',()=>{
  for(const url of ['http://github.com/example','https://user:secret@github.com/example','https://github.com:443/example','https://github.com/example%2fproject','https://github.com\\@attacker.example/example','file:///private/secrets']) {
    assert.throws(()=>validateAccount({...account,url}),BridgeError);
  }
  assert.throws(()=>validateAccount({...account,id:'../../session'}),BridgeError);
  assert.throws(()=>validateAccount({...account,useSession:'false'}),BridgeError);
  assert.throws(()=>validateRequest({...request,sessionDir:'relative/path'}),BridgeError);
  assert.throws(()=>validateAccount({...account,platform:'__proto__'}),BridgeError);
});

test('a real zero survives normalization as an available exact count',()=>{
  const normalized=normalizeInsight(account,insight({metrics:{followers:0}}),capturedAt);
  assert.equal(normalized.count,0);assert.equal(normalized.reason,null);assert.equal(normalized.approximate,false);
  assert.equal(normalized.fetchedAt,'2026-11-29T12:00:00.000Z');
});

test('a missing count never becomes zero and does not inherit legacy compatibility values',()=>{
  const data=insight({metrics:{followers:null,stars:999},status:'unavailable',unavailable:{followers:'not_exposed'}});
  data.followers=999;
  const normalized=normalizeInsight(account,data,capturedAt);
  assert.equal(normalized.count,null);assert.equal(normalized.reason,'not_exposed');assert.equal(normalized.approximate,null);
});

test('YouTube and Telegram read subscribers and retain their meaning',()=>{
  for(const platform of ['youtube','telegram']) {
    const normalized=normalizeInsight({...account,platform},insight({platform,kind:'channel',metrics:{followers:111,subscribers:25100},sources:{subscribers:{field:'channel.subscribers',approximate:true}}}));
    assert.equal(normalized.metric,'subscribers');assert.equal(normalized.count,25100);assert.equal(normalized.approximate,true);
  }
});

test('unknown precision is not advertised as exact',()=>{
  assert.equal(normalizeInsight(account,insight({sources:{followers:{field:'legacy',approximate:null}}})).approximate,null);
  assert.equal(normalizeInsight(account,insight({sources:{}})).approximate,null);
});

test('guarded public fallback count is retained with login-required status',()=>{
  const normalized=normalizeInsight({...account,platform:'linkedin'},insight({platform:'linkedin',status:'login_required',sources:{followers:{field:'rawHTTP:followerCountFromRaw',approximate:null}}}));
  assert.equal(normalized.count,127);assert.equal(normalized.status,'login_required');assert.equal(normalized.reason,'login_required');
});

test('unknown entities at access walls retain their actionable status without a count',()=>{
  for (const status of ['login_required','blocked','unsupported','extraction_error']) {
    const normalized=normalizeInsight(account,insight({platform:null,kind:'unknown',metrics:{followers:null},status}));
    assert.equal(normalized.count,null);assert.equal(normalized.status,status);assert.equal(normalized.reason,status);
  }
});

test('wrong platform, repository metrics, negative counts, and fractional counts are unusable',()=>{
  for(const data of [insight({platform:'instagram'}),insight({kind:'repository',metrics:{followers:127,stars:2000}}),insight({metrics:{followers:-1}}),insight({metrics:{followers:2.4}}),insight({metrics:{followers:Number.MAX_SAFE_INTEGER+1}})]) {
    assert.equal(normalizeInsight(account,data).count,null);
  }
  assert.equal(normalizeInsight(account,{}).status,'extraction_error');
});

test('blocked or identity-mismatched results cannot smuggle a count into totals',()=>{
  assert.equal(normalizeInsight(account,insight({status:'blocked'})).count,null);
  assert.equal(normalizeInsight(account,insight({unavailable:{followers:'identity_mismatch'}})).count,null);
});

test('fetch operation uses verified TLS, bounded auto extraction and explicit sessions only',async()=>{
  let received;
  const api={extractSocialInsights:async(url,options)=>{received={url,options};return insight();}};
  const result=await runOperation('fetch',request,{api,now:()=>capturedAt});
  assert.equal(result.count,127);assert.equal(received.options.insecure,false);assert.equal(received.options.timeout,30000);
  assert.equal(received.options.mode,'auto');assert.equal(received.options.consent,'reject');assert.equal(received.options.cacheTtlMs,0);
  assert.equal('session' in received.options,false);assert.equal('sessionDir' in received.options,false);
  await runOperation('fetch',{...request,account:{...account,useSession:true}},{api});
  assert.equal(received.options.session,`cloutdock-${account.id}`);assert.equal(received.options.sessionDir,request.sessionDir);
});

test('network and rate-limit errors produce null instead of a destructive zero',async()=>{
  for(const [error,status,reason]of [[new Error('secret-url?token=secret'),'extraction_error','network_or_parser_error'],[{status:429},'blocked','rate_limited'],[{status:401},'login_required','login_required'],[{phase:'launch'},'extraction_error','browser_unavailable']]) {
    const result=await runOperation('fetch',request,{api:{extractSocialInsights:async()=>{throw error;}}});
    assert.equal(result.count,null);assert.equal(result.status,status);assert.equal(result.reason,reason);
    assert.equal(JSON.stringify(result).includes('secret'),false);
  }
});

test('overall deadline ends a hung extraction without reporting fresh data',async()=>{
  const controller=new AbortController();
  const pending=runOperation('fetch',request,{api:{extractSocialInsights:()=>new Promise(()=>{})},signal:controller.signal});
  controller.abort(new BridgeError('deadline','timeout'));
  const result=await pending;
  assert.equal(result.count,null);assert.equal(result.reason,'timeout');
});

test('login only saves after explicit confirmation and sends no cookie values to the app',async()=>{
  const events=[];let saved=false;
  const api={login:async(url,options)=>{assert.equal(options.insecure,false);assert.equal(options.session,`cloutdock-${account.id}`);await options.confirm({signal:new AbortController().signal});saved=true;return {cookieCount:3,cookies:['secret']};}};
  const result=await runOperation('login',request,{api,emit:e=>events.push(e),readAction:async()=>({action:'confirm'})});
  assert.equal(saved,true);assert.deepEqual(events,[{type:'login_ready'}]);
  assert.deepEqual(result,{type:'login_complete',accountId:account.id});
});

test('cancelled login leaves existing sessions unchanged',async()=>{
  let saved=false;
  const api={login:async(url,options)=>{await options.confirm({signal:new AbortController().signal});saved=true;}};
  await assert.rejects(runOperation('login',request,{api,readAction:async()=>({action:'cancel'})}),{code:'cancelled'});
  assert.equal(saved,false);
});

test('aborting while waiting for login confirmation stops a hung input promise',async()=>{
  const controller=new AbortController();
  const api={login:async(url,options)=>options.confirm({signal:options.signal})};
  const pending=runOperation('login',request,{api,signal:controller.signal,readAction:()=>new Promise(()=>{})});
  controller.abort(new BridgeError('deadline','timeout'));
  await assert.rejects(pending,{code:'deadline'});
});

test('logout only targets the account-specific local session',async()=>{
  let selection;
  const result=await runOperation('logout',request,{api:{logout:async(name,options)=>{selection={name,options};}}});
  assert.equal(selection.name,`cloutdock-${account.id}`);assert.equal(selection.options.sessionDir,request.sessionDir);
  assert.deepEqual(result,{type:'logout_complete',accountId:account.id});
});

test('NDJSON reads split UTF-8 chunks and queues confirmation until requested',async()=>{
  const stream=new PassThrough();const input=new JsonLineInput(stream);
  const first=input.read();const bytes=Buffer.from('{"text":"Grüße"}\n{"action":"confirm"}\n');
  stream.write(bytes.subarray(0,13));stream.write(bytes.subarray(13));
  assert.deepEqual(await first,{text:'Grüße'});assert.deepEqual(await input.read(),{action:'confirm'});
  input.close();stream.destroy();
});

test('NDJSON is bounded and rejects malformed requests instead of invoking a shell',async()=>{
  for(const [payload,options]of [['x\n',{}],['{"large":"xxxxxxxxxxxxxxx"}\n',{maxBytes:10}],['{}\n{}\n{}\n',{}]]) {
    const stream=new PassThrough();const input=new JsonLineInput(stream,options);stream.write(payload);
    await assert.rejects(input.read(),BridgeError);input.close();stream.destroy();
  }
});

test('stdin EOF cancels a pending confirmation instead of saving automatically',async()=>{
  const stream=new PassThrough();const input=new JsonLineInput(stream);const pending=input.read();stream.end();
  await assert.rejects(pending,{code:'cancelled'});input.close();
});

test('aborted operations and error displays never echo arbitrary upstream details',async()=>{
  const controller=new AbortController();controller.abort(new BridgeError('cancelled','cancelled'));
  assert.throws(()=>abortable(Promise.resolve(),controller.signal),{code:'cancelled'});
  assert.equal(errorMessage(new Error('password=secret')).includes('secret'),false);
});

test('browser ownership forwards launch guards and reports its own PID for host cleanup',async()=>{
  const {makeBrowserOwner}=require('../worker.cjs');
  const events=[];let received;let closed=0;
  const child={pid:12345,exitCode:null,signalCode:null,kill:()=>assert.fail('graceful close should suffice')};
  const browser={process:()=>child,close:async()=>{closed++;child.exitCode=0;}};
  const owner=makeBrowserOwner({launch:async settings=>{received=settings;return browser;},emit:event=>events.push(event)});
  const settings={headless:true,args:['--proxy-server=http://127.0.0.1:9'],signal:new AbortController().signal};
  assert.equal(await owner.launchBrowser(settings),browser);
  assert.equal(received,settings);assert.deepEqual(events,[{type:'browser_pid',pid:12345}]);
  await owner.close();assert.equal(closed,1);
  await assert.rejects(owner.launchBrowser(settings),{code:'cancelled'});
});

test('a hung Chrome close is bounded and kills the owned browser process group',async()=>{
  const {makeBrowserOwner}=require('../worker.cjs');
  const killed=[];
  const browser={process:()=>({pid:12346,exitCode:null,signalCode:null}),close:()=>new Promise(()=>{})};
  const owner=makeBrowserOwner({launch:async()=>browser,closeTimeout:5,killGroup:pid=>killed.push(pid)});
  await owner.launchBrowser({});await owner.close();
  assert.deepEqual(killed,[12346]);
});

test('a browser resolving after cancellation is immediately cleaned up',async()=>{
  const {makeBrowserOwner}=require('../worker.cjs');
  let resolveLaunch;let closed=false;
  const child={pid:12347,exitCode:null,signalCode:null};
  const browser={process:()=>child,close:async()=>{closed=true;child.exitCode=0;}};
  const owner=makeBrowserOwner({launch:()=>new Promise(resolve=>{resolveLaunch=resolve;})});
  const pending=owner.launchBrowser({});await owner.close();resolveLaunch(browser);
  await assert.rejects(pending,{code:'cancelled'});assert.equal(closed,true);
});

test('worker environment cannot redirect packaged Chromium or leak Node overrides to children',()=>{
  const {sanitizeEnvironment}=require('../worker.cjs');
  const environment={PUPPETEER_EXECUTABLE_PATH:'/unexpected/browser',PUPPETEER_CACHE_DIR:'/unexpected/cache',PUPPETEER_SKIP_DOWNLOAD:'1',NODE_PATH:'/unexpected/modules',NODE_OPTIONS:'--require unexpected',NODE_EXTRA_CA_CERTS:'/unexpected/ca',NODE_TLS_REJECT_UNAUTHORIZED:'0',PATH:'/usr/bin',HOME:'/Users/example'};
  sanitizeEnvironment(environment);
  assert.deepEqual(environment,{PATH:'/usr/bin',HOME:'/Users/example'});
});

test('the native app and worker share canonical profile URL fixtures',()=>{
  const fixtures=require('../../tests/fixtures/profile-urls.json');
  for(const fixture of fixtures){
    if(fixture.canonical===null)assert.throws(()=>validateAccount({...account,platform:fixture.platform,url:fixture.url}),BridgeError,fixture.url);
    else assert.equal(validateAccount({...account,platform:fixture.platform,url:fixture.url}).url,fixture.canonical,fixture.url);
  }
});
