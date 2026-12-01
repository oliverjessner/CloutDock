'use strict';
// Explicit opt-in integration check: opens the bundled browser for lifecycle checks. No
// credentials are supplied. Confirming a public page saves an anonymous session,
// which is removed immediately; this does not establish authenticated login.
const fs=require('node:fs/promises');
const os=require('node:os');
const path=require('node:path');
const {spawn}=require('node:child_process');
const engine=path.resolve(__dirname,'..');
const node=process.env.CLOUTDOCK_TEST_NODE||process.execPath;
const account={id:'123e4567-e89b-12d3-a456-426614174000',platform:'github',url:'https://github.com/oliverjessner',useSession:false};
async function run(operation,sessionDir,action){
  const started=Date.now();
  const args=action==='deadline' ? ['-e',`process.argv[2]='login';require(${JSON.stringify(path.join(engine,'worker.cjs'))}).main({durationOverride:3000}).then(()=>process.exit(process.exitCode??0))`] : [path.join(engine,'worker.cjs'),operation];
  const child=spawn(node,args,{cwd:os.tmpdir(),env:{...process.env,PUPPETEER_EXECUTABLE_PATH:'/nonexistent-inherited-browser',PUPPETEER_CACHE_DIR:'/nonexistent-inherited-cache'},stdio:['pipe','pipe','pipe']});
  const events=[];let buffer='';let stderrBytes=0;let pid;
  const timer=setTimeout(()=>child.kill('SIGKILL'),35000);
  child.stdout.on('data',chunk=>{buffer+=chunk;let at;while((at=buffer.indexOf('\n'))>=0){const event=JSON.parse(buffer.slice(0,at));buffer=buffer.slice(at+1);events.push(event);if(event.type==='browser_pid')pid=event.pid;if(event.type==='login_ready'){
    if(action==='cancel')child.stdin.write('{"action":"cancel"}\n');
    if(action==='confirm')child.stdin.write('{"action":"confirm"}\n');
    if(action==='closeBrowser')process.kill(-pid,'SIGTERM');
    if(action==='terminate')child.kill('SIGTERM');
  }}});
  child.stderr.on('data',chunk=>{stderrBytes+=chunk.length;});
  child.stdin.on('error',()=>{});
  child.stdin.write(`${JSON.stringify({account,sessionDir})}\n`);
  const {code,signal}=await new Promise((resolve,reject)=>{child.once('error',reject);child.once('exit',(code,signal)=>resolve({code,signal}));});clearTimeout(timer);
  let browserAlive=false;try{process.kill(pid,0);browserAlive=true;}catch{}
  let browserGroupAlive=false;if(pid){try{process.kill(-pid,0);browserGroupAlive=true;}catch{}}
  const session=path.join(sessionDir,`cloutdock-${account.id}.json`);
  let savedSession=false;let mode=null;try{const stat=await fs.stat(session);savedSession=true;mode=(stat.mode&0o777).toString(8);}catch{}
  return {operation,action,elapsedMs:Date.now()-started,exitCode:code,signal,events,stderrBytes,savedSession,sessionMode:mode,browserAlive,browserGroupAlive};
}
(async()=>{
 const sessionDir=await fs.mkdtemp(path.join(os.tmpdir(),'cloutdock-login-live-'));await fs.chmod(sessionDir,0o700);
 try{
  const cases=[];
  for(const action of ['cancel','closeBrowser','terminate','deadline','confirm'])cases.push(await run('login',sessionDir,action));
  const saved=await fs.readFile(path.join(sessionDir,`cloutdock-${account.id}.json`));
  const retryCancel=await run('login',sessionDir,'cancel');
  retryCancel.previousSessionPreserved=saved.equals(await fs.readFile(path.join(sessionDir,`cloutdock-${account.id}.json`)));cases.push(retryCancel);
  cases.push(await run('logout',sessionDir,null));
  const allPassed=cases.slice(0,4).every(item=>!item.savedSession&&!item.browserAlive&&!item.browserGroupAlive)&&cases[4].savedSession&&cases[4].sessionMode==='600'&&!cases[4].browserAlive&&!cases[4].browserGroupAlive&&cases[5].previousSessionPreserved&&!cases[6].savedSession;
  process.stdout.write(`${JSON.stringify({testedAt:new Date().toISOString(),node:process.version,cwd:os.tmpdir(),authenticatedLogin:false,deadlineTestOverrideMs:3000,allPassed,cases},null,2)}\n`);
  if(!allPassed)process.exitCode=1;
 }finally{await fs.rm(sessionDir,{recursive:true,force:true});}
})().catch(error=>{process.stderr.write(`${error.message}\n`);process.exitCode=1;});
