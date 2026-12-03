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

test('Instagram uses native request defaults for public and saved-session fetches only',async()=>{
  let received;
  const api={extractSocialInsights:async(url,options)=>{
    received={url,options};return insight({platform:'instagram',url});
  }};
  for(const useSession of [false,true]){
    const result=await runOperation('fetch',{...request,account:{...account,platform:'instagram',url:'https://instagram.com/example',useSession}},{api});
    assert.equal(result.count,127);
    assert.equal(received.url,'https://www.instagram.com/example');
    assert.equal(received.options.profileRotation,'off');
    assert.equal(received.options.insecure,false);
    assert.equal(received.options.mode,'auto');
    assert.equal(received.options.timeout,30000);
    assert.equal('profile' in received.options,false);
    assert.equal('session' in received.options,useSession);
    if(useSession){
      assert.equal(received.options.session,`cloutdock-${account.id}`);
      assert.equal(received.options.sessionDir,request.sessionDir);
    }
  }
  await runOperation('fetch',request,{api});
  assert.equal('profileRotation' in received.options,false);
  assert.equal('profile' in received.options,false);
  assert.equal(received.options.insecure,false);
  assert.equal(received.options.mode,'auto');
  assert.equal(received.options.timeout,30000);
});

test('Threads keeps public rounded followers with native request defaults and explicit sessions only',async()=>{
  const calls=[];
  const api={extractSocialInsights:async(url,options)=>{
    calls.push({url,options});
    // Reproduce the integration regression: the device profile exposes no
    // follower metric, while Fetchary-native supplies the public rounded count.
    return insight({platform:'threads',url,status:options.profileRotation==='off'?'available':'unavailable',
      metrics:{followers:options.profileRotation==='off'?1500:null},
      sources:{followers:{type:'vendor',field:'followerCount',approximate:true}}});
  }};
  for(const useSession of [false,true]){
    const result=await runOperation('fetch',{...request,account:{...account,platform:'threads',url:'https://threads.net/@example',useSession}},{api});
    assert.equal(result.count,1500);assert.equal(result.approximate,true);
    assert.equal(result.status,'available');assert.equal(result.source,'followerCount');
    const {url,options}=calls.at(-1);
    assert.equal(url,'https://www.threads.com/@example');
    assert.equal(options.profileRotation,'off');
    assert.equal(options.mode,'auto');assert.equal(options.insecure,false);
    assert.equal(options.timeout,30000);assert.equal(options.cacheTtlMs,0);
    assert.equal('session' in options,useSession);assert.equal('sessionDir' in options,useSession);
    if(useSession){assert.equal(options.session,`cloutdock-${account.id}`);assert.equal(options.sessionDir,request.sessionDir);}
  }
});

test('network and rate-limit errors produce null instead of a destructive zero',async()=>{
  for(const [error,status,reason]of [[new Error('secret-url?token=secret'),'extraction_error','network_or_parser_error'],[{status:429},'blocked','rate_limited'],[{status:401},'login_required','login_required'],[{phase:'launch'},'extraction_error','browser_unavailable']]) {
    const result=await runOperation('fetch',request,{api:{extractSocialInsights:async()=>{throw error;}}});
    assert.equal(result.count,null);assert.equal(result.status,status);assert.equal(result.reason,reason);
    assert.equal(JSON.stringify(result).includes('secret'),false);
  }
});

test('wrapped browser failures retain their actionable status without exposing request details',async()=>{
  const cases = [
    [{name:'FetcharyBrowserError',phase:'resource',message:'secret body'},'extraction_error','browser_capture_failed'],
    [{name:'FetcharyBrowserError',phase:'navigation',cause:{status:401,message:'secret cookie'}},'login_required','login_required'],
    [{name:'FetcharyBrowserError',phase:'resource',cause:{status:429,message:'secret URL'}},'blocked','rate_limited'],
    [{name:'FetcharyBrowserError',phase:'navigation',cause:{status:403}},'blocked','blocked'],
  ];
  for (const [error,status,reason] of cases) {
    const result=await runOperation('fetch',request,{api:{extractSocialInsights:async()=>{throw error;}}});
    assert.equal(result.count,null);assert.equal(result.status,status);assert.equal(result.reason,reason);
    assert.equal(JSON.stringify(result).includes('secret'),false);
  }
  const cyclic=new Error('secret');cyclic.cause=cyclic;
  const result=await runOperation('fetch',request,{api:{extractSocialInsights:async()=>{throw cyclic;}}});
  assert.equal(result.reason,'network_or_parser_error');
});

test('LinkedIn HTTP 999 remains blocked through wrapped causes and nested timeouts',async()=>{
  const blocked={status:999,message:'secret LinkedIn response',cause:new Error('request timed out')};
  for(const error of [blocked,{name:'FetcharyFetchError',message:'secret URL',cause:blocked},
    {name:'FetcharyBrowserError',phase:'resource',cause:blocked}]){
    const result=await runOperation('fetch',{...request,account:{...account,platform:'linkedin',url:'https://www.linkedin.com/in/example'}},
      {api:{extractSocialInsights:async()=>{throw error;}}});
    assert.equal(result.count,null);assert.equal(result.status,'blocked');assert.equal(result.reason,'blocked');
    assert.equal(JSON.stringify(result).includes('secret'),false);
  }
});

test('pinned timer failures and transport timeout codes remain actionable through browser wrappers',async()=>{
  const timeouts=[
    ...['request timed out','DNS lookup timed out','browser capture timed out'].map(message=>new Error(message)),
    ...['ETIMEDOUT','ESOCKETTIMEDOUT','UND_ERR_CONNECT_TIMEOUT','UND_ERR_HEADERS_TIMEOUT','UND_ERR_BODY_TIMEOUT']
      .map(code=>Object.assign(new Error('secret transport details'),{code})),
  ];
  for(const timeout of timeouts){
    for(const error of [timeout,{name:'FetcharyBrowserError',phase:'resource',message:'secret URL',
      cause:{name:'FetcharyFetchError',cause:timeout}}]){
      const result=await runOperation('fetch',request,{api:{extractSocialInsights:async()=>{throw error;}}});
      assert.equal(result.count,null);assert.equal(result.status,'extraction_error');assert.equal(result.reason,'timeout');
      assert.equal(JSON.stringify(result).includes('secret'),false);
    }
  }
});

test('timeout detection preserves authentication, rate-limit, validation, launch and cancellation priorities',async()=>{
  const timeout=new Error('request timed out');
  for(const [error,status,reason]of [
    [{status:401,cause:timeout},'login_required','login_required'],
    [{status:403,cause:timeout},'blocked','blocked'],
    [{status:429,cause:timeout},'blocked','rate_limited'],
    [{name:'FetcharyValidationError',cause:timeout},'extraction_error','session_or_configuration_invalid'],
    [{name:'FetcharyBrowserError',phase:'launch',cause:timeout},'extraction_error','browser_unavailable'],
  ]){
    const result=await runOperation('fetch',request,{api:{extractSocialInsights:async()=>{throw error;}}});
    assert.equal(result.count,null);assert.equal(result.status,status);assert.equal(result.reason,reason);
  }
  const controller=new AbortController();
  const pending=runOperation('fetch',request,{signal:controller.signal,
    api:{extractSocialInsights:async()=>{await Promise.resolve();controller.abort(new BridgeError('cancelled','secret cancellation'));throw timeout;}}});
  const cancelled=await pending;
  assert.equal(cancelled.count,null);assert.equal(cancelled.reason,'cancelled');
  assert.equal(JSON.stringify(cancelled).includes('secret'),false);
});

test('unrelated errors mentioning timeouts or unknown codes remain generic',async()=>{
  for(const error of [new Error('secret timeout page content'),new Error('request timed out: secret URL'),
    Object.assign(new Error('secret transport failure'),{code:'CUSTOM_TIMEOUT'})]){
    const result=await runOperation('fetch',request,{api:{extractSocialInsights:async()=>{throw error;}}});
    assert.equal(result.count,null);assert.equal(result.status,'extraction_error');assert.equal(result.reason,'network_or_parser_error');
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

test('LinkedIn signs in at the same-host login page without replacing the profile or session identity',async()=>{
  for(const [index,url]of ['https://www.linkedin.com/in/example','https://linkedin.com/company/example'].entries()){
    const storedAccount=Object.freeze({...account,id:`linkedin-${index}`,platform:'linkedin',url});
    const storedRequest=Object.freeze({...request,account:storedAccount});
    const snapshot=structuredClone(storedRequest);
    const events=[];let loginCall;let fetchCall;
    const signal=new AbortController().signal;
    const launchBrowser=()=>assert.fail('the injected API must not launch a browser');
    const api={
      login:async(target,options)=>{
        loginCall={target,options};
        // Model the verified upstream failure at the profile, before confirm.
        if(new URL(target).pathname!=='/login')throw {name:'FetcharyBrowserError',phase:'login',status:999};
        await options.confirm({signal});
      },
      extractSocialInsights:async(target,options)=>{
        fetchCall={target,options};return insight({platform:'linkedin',url:target});
      },
    };
    const completed=await runOperation('login',storedRequest,{api,signal,launchBrowser,emit:event=>events.push(event),readAction:async()=>({action:'confirm'})});
    const canonicalProfile=validateAccount(storedAccount).url;
    assert.equal(loginCall.target,'https://www.linkedin.com/login');
    assert.equal(new URL(loginCall.target).origin,new URL(canonicalProfile).origin);
    assert.equal(loginCall.options.session,`cloutdock-${storedAccount.id}`);
    assert.equal(loginCall.options.sessionDir,storedRequest.sessionDir);
    assert.equal(loginCall.options.insecure,false);assert.equal(loginCall.options.timeout,300000);
    assert.equal(loginCall.options.signal,signal);assert.equal(loginCall.options.launchBrowser,launchBrowser);
    assert.deepEqual(events,[{type:'login_ready'}]);
    assert.deepEqual(completed,{type:'login_complete',accountId:storedAccount.id});
    const fetched=await runOperation('fetch',{...storedRequest,account:{...storedAccount,useSession:true}},{api});
    assert.equal(fetched.count,127);assert.equal(fetchCall.target,canonicalProfile);
    assert.equal(fetchCall.options.session,loginCall.options.session);
    assert.equal(fetchCall.options.sessionDir,loginCall.options.sessionDir);
    assert.deepEqual(storedRequest,snapshot,'login must not rewrite persisted profile data');
  }
});

test('other platforms keep their canonical profile as the visible login target',async()=>{
  const profiles=[
    ['instagram','https://www.instagram.com/example'],['tiktok','https://www.tiktok.com/@example'],
    ['youtube','https://www.youtube.com/@example'],['x','https://x.com/example'],
    ['threads','https://www.threads.com/@example'],['twitch','https://www.twitch.tv/example'],
    ['github','https://github.com/example'],['telegram','https://t.me/example'],
  ];
  for(const [platform,url]of profiles){
    const loginAccount={...account,platform,url};let target;
    await runOperation('login',{...request,account:loginAccount},{
      api:{login:async(value,options)=>{target=value;await options.confirm({signal:new AbortController().signal});}},
      readAction:async()=>({action:'confirm'}),
    });
    assert.equal(target,validateAccount(loginAccount).url,platform);
  }
});

test('blocked login navigation gets a safe protocol code through a bounded error chain',async()=>{
  for(const status of [403,429,999]){
    const failure={name:'FetcharyBrowserError',phase:'login',status,message:'secret cookie and URL'};
    for(const error of [failure,{name:'Error',message:'secret wrapper',cause:failure}]){
      await assert.rejects(runOperation('login',request,{api:{login:async()=>{throw error;}}}),caught=>{
        assert.ok(caught instanceof BridgeError);
        assert.equal(caught.code,'login_blocked');
        assert.equal(errorMessage(caught),'Die Plattform hat das Anmeldefenster blockiert. Bitte später erneut versuchen.');
        assert.equal(JSON.stringify(caught).includes('secret'),false);
        assert.equal(errorMessage(caught).includes('secret'),false);
        assert.equal(caught.cause,undefined);
        return true;
      });
    }
  }
});

test('login error mapping preserves cancellation, deadlines and unrelated or unbounded causes',async()=>{
  const blocked={name:'FetcharyBrowserError',phase:'login',status:999};
  const cancelled=new BridgeError('cancelled','cancelled');cancelled.cause=blocked;
  const deadline=new BridgeError('deadline','deadline');deadline.cause=blocked;
  const cyclic={name:'Error'};cyclic.cause=cyclic;
  let deep=blocked;for(let index=0;index<5;index++)deep={name:'Error',cause:deep};
  for(const error of [cancelled,deadline,{name:'AbortError',cause:blocked},{name:'TimeoutError',cause:blocked},
    {...blocked,phase:'resource'},{...blocked,name:'Error'},{...blocked,status:500},{...blocked,status:'999'},cyclic,deep]){
    await assert.rejects(runOperation('login',request,{api:{login:async()=>{throw error;}}}),caught=>{
      assert.equal(caught,error);return true;
    });
  }
  const controller=new AbortController();let rejectLogin;
  const pending=runOperation('login',request,{signal:controller.signal,api:{login:()=>new Promise((resolve,reject)=>{rejectLogin=reject;})}});
  controller.abort(cancelled);rejectLogin(blocked);
  await assert.rejects(pending,error=>{assert.equal(error,cancelled);return true;});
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
