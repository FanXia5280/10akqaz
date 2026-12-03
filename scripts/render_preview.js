'use strict';
// Browser-only layout preview of the actual WXML/WXSS. This does not replace
// WeChat's compiler or device checks. Run: node scripts/render_preview.js
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const {pathToFileURL} = require('node:url');
const ROOT=path.resolve(__dirname,'..');
const OUT=path.join(ROOT,'docs');
fs.mkdirSync(OUT,{recursive:true});
const algo=require('../utils/mahjong');
const read=file=>fs.readFileSync(path.join(ROOT,file),'utf8');
const source=read('pages/index/index.wxml');
const templateMap={};
function parse(text){
  const root={tag:'root',attrs:{},children:[]}, stack=[root];
  let pos=0;
  while(pos<text.length){
    if(text.startsWith('<!--',pos)){pos=text.indexOf('-->',pos)+3;continue;}
    if(text[pos]!=='<' || text.lastIndexOf('{{',pos)>text.lastIndexOf('}}',pos)){
      let end=pos;
      while((end=text.indexOf('<',end))>=0 && text.lastIndexOf('{{',end)>text.lastIndexOf('}}',end))end++;
      stack[stack.length-1].children.push({text:text.slice(pos,end<0?text.length:end)});
      pos=end<0?text.length:end;continue;
    }
    let end=pos+1, quote='';
    for(;end<text.length;end++){
      const c=text[end];
      if(quote){if(c===quote)quote='';}
      else if(c==='"'||c==="'")quote=c;
      else if(c==='>')break;
    }
    const tagText=text.slice(pos+1,end);pos=end+1;
    if(tagText.startsWith('/')){stack.pop();continue;}
    const name=tagText.match(/^[\w-]+/)[0], attrs={};
    const attributeText=tagText.slice(name.length);
    const rx=/([:\w-]+)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'))?/g;
    let match;
    while((match=rx.exec(attributeText)))attrs[match[1]]=match[2]??match[3]??'';
    const node={tag:name,attrs,children:[]};
    stack[stack.length-1].children.push(node);
    if(!tagText.endsWith('/'))stack.push(node);
    if(name==='template'&&attrs.name)templateMap[attrs.name]=node;
  }
  return root.children;
}
function evaluate(expression,ctx){
  return Function('scope','with(scope){return ('+expression+');}')(ctx);
}
function value(text,ctx){
  const exact=text.match(/^{{((?:(?!}})[\s\S])*)}}$/);
  if(exact)return evaluate(exact[1],ctx);
  return text.replace(/{{([\s\S]*?)}}/g,(_,e)=>String(evaluate(e,ctx)??''));
}
function escape(text){return String(text??'').replace(/&/g,'&amp;').replace(/</g,'&lt;').replace(/>/g,'&gt;').replace(/"/g,'&quot;');}
function renderChildren(nodes,ctx){
  let result='', chain=null;
  for(const node of nodes){
    if(node.text!==undefined){result+=escape(value(node.text,ctx));continue;}
    const a=node.attrs;
    if(a['wx:if']!==undefined){const pass=!!value(a['wx:if'],ctx);chain=pass;if(!pass)continue;}
    else if(a['wx:elif']!==undefined){if(chain)continue;const pass=!!value(a['wx:elif'],ctx);chain=pass;if(!pass)continue;}
    else if(a['wx:else']!==undefined){if(chain)continue;chain=true;}
    else chain=null;
    result+=render(node,ctx);
  }
  return result;
}
function render(node,ctx){
  const a=node.attrs;
  if(a['wx:for']!==undefined){
    const list=value(a['wx:for'],ctx)||[];
    const clone={...node,attrs:{...a}};delete clone.attrs['wx:for'];
    return list.map((item,i)=>render(clone,{...ctx,[a['wx:for-item']||'item']:item,[a['wx:for-index']||'index']:i})).join('');
  }
  if(node.tag==='template'){
    if(a.name)return '';
    const data=a.data?evaluate('({'+a.data.slice(2,-2)+'})',ctx):{};
    return renderChildren(templateMap[a.is].children,{...ctx,...data});
  }
  if(node.tag==='block')return renderChildren(node.children,ctx);
  if(node.tag==='mahjong-tile'){
    const code=value(a.code,ctx), size=a.size?value(a.size,ctx):'normal';
    const disabled=a.disabled?value(a.disabled,ctx):false;
    const image=pathToFileURL(path.join(ROOT,'assets/tiles',code+'.png')).href;
    return `<span class="tile-host"><span class="mahjong-tile tile--${escape(size)} ${disabled?'tile--disabled':''}"><span class="tile-back"></span><span class="tile-edge"></span><span class="tile-face"><img class="tile-image" src="${image}"><span class="tile-shine"></span></span></span></span>`;
  }
  const tag=node.tag==='text'?'span':'div';
  const attributes=['class','id'].filter(k=>a[k]!==undefined).map(k=>` ${k}="${escape(value(a[k],ctx))}"`).join('');
  return `<${tag}${attributes}>${renderChildren(node.children,ctx)}</${tag}>`;
}
const nodes=parse(source);
let definition;
const wx={createSelectorQuery(){const q={select:()=>q,boundingClientRect:()=>q,selectViewport:()=>q,scrollOffset:()=>q,exec:cb=>cb([null,null])};return q;},pageScrollTo(){},showToast(){}};
vm.runInNewContext(read('pages/index/index.js'),{Page:p=>definition=p,require:()=>algo,wx,console,setTimeout,clearTimeout});
function newPage(){
  const page={...definition,data:JSON.parse(JSON.stringify(definition.data))};
  page.setData=function(data,cb){for(const [k,v] of Object.entries(data)){if(k==='result.waits')this.data.result.waits=v;else this.data[k]=v;}if(cb)cb();};
  return page;
}
function css(text,width){return text.replace(/(-?\d*\.?\d+)rpx/g,(_,n)=>Number(n)*width/750+'px');}
async function run(){
  const baseHand=[0,1,2,3,4,5,6,7,8,26,26,9,27];
  const scenarios=[
    {name:'ting',hand:[4,5,6,20,21,22,27,27,28,29,31,32,33]},
    {name:'waiting',hand:baseHand},
    {name:'luxury',hand:[27,27,27,27,31,31,31,31,33,33,33,33,30],draw:30},
    {name:'dragons',hand:[31,31,31,32,32,32,33,33,33,0,1,2,27],draw:27},
    {name:'advice',hand:baseHand,draw:30},
    {name:'after-discard',hand:baseHand,draw:30,discard:9}
  ];
  for(const scenario of scenarios){
    const page=newPage();
    scenario.hand.forEach(code=>page.onPick({currentTarget:{dataset:{code}}}));
    if(scenario.draw!==undefined)page.onPick({currentTarget:{dataset:{code:scenario.draw}}});
    await new Promise(resolve=>setTimeout(resolve,35));
    if(scenario.discard!==undefined){
      page.onChooseDiscard({currentTarget:{dataset:{code:scenario.discard}}});
      page.onConfirmDiscard();
      await new Promise(resolve=>setTimeout(resolve,35));
    }
    if(!page.data.result)throw Error('Preview calculation failed '+scenario.name+': '+page.data.errorMessage);
    for(const width of [320,375]){
      const style=css(read('app.wxss').replace(/\bpage\s*\{/,'body {')+read('pages/index/index.wxss')+read('components/mahjong-tile/index.wxss').replace(/:host\s*\{/g,'.tile-host {'),width);
      const body=renderChildren(nodes,page.data);
      const html=`<!doctype html><html lang="zh-CN"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>扣点点浏览器布局预览</title><style>html,body{margin:0;width:${width}px;}*{box-sizing:border-box}.tile-image{object-fit:contain} ${style}</style></head><body>${body}<script>window.addEventListener('load',()=>{const errors=[...document.images].filter(i=>!i.complete||!i.naturalWidth).length;const overflow=document.documentElement.scrollWidth>innerWidth;const audit=document.createElement('pre');audit.id='preview-audit';audit.textContent=JSON.stringify({imageErrors:errors,horizontalOverflow:overflow,width:innerWidth,pageWidth:document.documentElement.scrollWidth,images:document.images.length});audit.style.display='none';document.body.append(audit);});</script></body></html>`;
      const target=path.join(OUT,`preview-${scenario.name}-${width}.html`);
      fs.writeFileSync(target,html);
      console.log(target);
    }
    page.onUnload();
  }
}
run().catch(error=>{console.error(error);process.exitCode=1;});
