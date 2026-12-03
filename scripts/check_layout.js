'use strict';
// Browser layout check using Chrome DevTools device emulation. The CLI window
// has a minimum width, so metrics must be overridden before checking phones.
// Run after render_preview.js. This does not substitute for WeChat device QA.
const fs=require('node:fs');
const path=require('node:path');
const {spawn}=require('node:child_process');
const {pathToFileURL}=require('node:url');
const ROOT=path.resolve(__dirname,'..');
const OUT=path.join(ROOT,'docs');
const chrome=process.argv[2]||'C:/Program Files/Google/Chrome/Application/chrome.exe';
if(!fs.existsSync(chrome))throw new Error('Pass the Chrome executable as the first argument.');
const os=require('node:os');
const profile=fs.mkdtempSync(path.join(os.tmpdir(),'mahjong-layout-'));
const log=fs.openSync(path.join(OUT,'chrome-device-check.log'),'w');
const browser=spawn(chrome,[
  '--headless=new','--disable-gpu','--hide-scrollbars','--no-first-run',
  '--no-default-browser-check','--disable-extensions','--disable-background-networking',
  '--allow-file-access-from-files','--remote-debugging-port=0',
  '--user-data-dir='+profile,'about:blank'
],{stdio:['ignore',log,log]});
const closed=new Promise(resolve=>browser.once('close',resolve));
let browserError;
browser.on('error',error=>{browserError=error;});
const delay=ms=>new Promise(resolve=>setTimeout(resolve,ms));
async function endpoint(){
  const portFile=path.join(profile,'DevToolsActivePort');
  for(let i=0;i<100;i++){
    if(browserError)throw browserError;
    if(fs.existsSync(portFile)){
      const lines=fs.readFileSync(portFile,'utf8').trim().split(/\r?\n/);
      if(lines.length>=2)return `ws://127.0.0.1:${lines[0]}${lines[1]}`;
    }
    await delay(100);
  }
  throw new Error('Chrome did not expose a local debugging endpoint');
}
async function run(){
  const ws=new WebSocket(await endpoint());
  await new Promise((resolve,reject)=>{ws.addEventListener('open',resolve,{once:true});ws.addEventListener('error',reject,{once:true});});
  let serial=0;
  const pending=new Map(), events=new Map();
  ws.addEventListener('message',event=>{
    const message=JSON.parse(event.data);
    if(message.id){
      const waiter=pending.get(message.id);if(!waiter)return;pending.delete(message.id);
      clearTimeout(waiter.timer);
      if(message.error)waiter.reject(new Error(JSON.stringify(message.error)));else waiter.resolve(message.result);
    }else{
      const key=message.sessionId+':'+message.method;
      const handler=events.get(key);if(handler){events.delete(key);handler(message.params);}
    }
  });
  function call(method,params={},sessionId){
    return new Promise((resolve,reject)=>{
      const id=++serial;
      const timer=setTimeout(()=>{pending.delete(id);reject(new Error('CDP timeout '+method));},15000);
      pending.set(id,{resolve,reject,timer});ws.send(JSON.stringify({id,method,params,sessionId}));
    });
  }
  const reports=[];
  try{
    const {targetId}=await call('Target.createTarget',{url:'about:blank'});
    const {sessionId}=await call('Target.attachToTarget',{targetId,flatten:true});
    await call('Page.enable',{},sessionId);
    for(const scenario of ['ting','luxury','dragons','advice']){
      for(const width of [320,375]){
        const base=`preview-${scenario}-${width}`;
        await call('Emulation.setDeviceMetricsOverride',{width,height:900,deviceScaleFactor:2,mobile:true,screenWidth:width,screenHeight:900},sessionId);
        const loaded=new Promise((resolve,reject)=>{
          const key=sessionId+':Page.loadEventFired';
          const timer=setTimeout(()=>{events.delete(key);reject(new Error('Load timeout '+base));},15000);
          events.set(key,()=>{clearTimeout(timer);resolve();});
        });
        await call('Page.navigate',{url:pathToFileURL(path.join(OUT,base+'.html')).href},sessionId);
        await loaded;
        const result=await call('Runtime.evaluate',{
          expression:`Promise.all([...document.images].map(i=>i.decode().catch(()=>{}))).then(()=>({imageErrors:[...document.images].filter(i=>!i.complete||!i.naturalWidth).length,horizontalOverflow:document.documentElement.scrollWidth>innerWidth,width:innerWidth,pageWidth:document.documentElement.scrollWidth,images:document.images.length}))`,
          awaitPromise:true,returnByValue:true
        },sessionId);
        const report=result.result.value;
        if(!report||report.imageErrors||report.horizontalOverflow||report.width!==width)throw new Error(base+': '+JSON.stringify(report||result));
        const {cssContentSize}=await call('Page.getLayoutMetrics',{},sessionId);
        const shot=await call('Page.captureScreenshot',{
          format:'png',captureBeyondViewport:true,
          clip:{x:0,y:0,width,height:Math.min(cssContentSize.height,6500),scale:1}
        },sessionId);
        fs.writeFileSync(path.join(OUT,base+'.png'),Buffer.from(shot.data,'base64'));
        reports.push({scenario,...report});
        console.log('PASS '+base+' '+report.images+' images, no horizontal overflow');
      }
    }
    fs.writeFileSync(path.join(OUT,'layout-report.json'),JSON.stringify(reports,null,2));
  }finally{
    await call('Browser.close').catch(()=>{});
    ws.close();
  }
}
run().catch(error=>{console.error(error);process.exitCode=1;browser.kill();}).finally(async()=>{
  await closed;
  fs.closeSync(log);
  const resolved=path.resolve(profile);
  if(path.dirname(resolved)!==path.resolve(os.tmpdir()) || !path.basename(resolved).startsWith('mahjong-layout-')) {
    throw new Error('Refusing to remove an unexpected temporary directory: '+resolved);
  }
  fs.rmSync(resolved,{recursive:true,force:true,maxRetries:4,retryDelay:200});
});
