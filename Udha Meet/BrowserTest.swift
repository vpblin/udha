import JavaScriptCore
import Foundation
let js=JSContext()!
js.exceptionHandler={_,err in print(err!.toString()!);exit(1)}
js.evaluateScript("""
class MutationObserver {observe(){}}
let onStop, counterFake=0, requestLog=[], inCall=false, muted=false, now=1700000000000, listener, poll, stored={}, cc=false;
Date.now=()=>now;
const chrome={runtime:{id:"a".repeat(32),onMessage:{addListener:fn=>listener=fn},sendMessage:m=>new Promise(resolve=>listener(m,{id:"a".repeat(32),url:"https://meet.google.com/abc",frameId:0,tab:{id:3}},resolve))},
 tabs:{onRemoved:{addListener:()=>{}},onUpdated:{addListener:()=>{}}},storage:{local:{set:async d=>Object.assign(stored,d),remove:async k=>delete stored[k],get:async k=>stored}}};
const AbortSignal={timeout:()=>null};
async function fetch(url,args){requestLog.push(JSON.parse(args.body));return {json:async()=>({ok:true,state:"connected"})};}
const setInterval=f=>poll=f, location={pathname:"/abc"};
const crypto={randomUUID:()=>String(++counterFake).padStart(32,'0')};
const sessionStorage={getItem:k=>stored[k],setItem:(k,v)=>stored[k]=v,removeItem:k=>delete stored[k]};
const area={children:[{innerText:"You\\nHello",children:[]},{innerText:"Sample guest\\nWelcome",children:[]}],querySelectorAll:()=>[]};
const document={title:"Test meeting",body:{appendChild:()=>{}},createElement:()=>({addEventListener:(k,f)=>onStop=f,remove:()=>{},style:{}}),
querySelector:s=>s.includes("Leave call")?inCall:s.includes("region")?(cc?area:null):s.includes("Turn on captions")?{click:()=>cc=true,getAttribute:()=>null}:{getAttribute:k=>String(muted),hasAttribute:()=>true}};
""")
for file in ["background.js","content.js"] {
    js.evaluateScript(try String(contentsOfFile:file,encoding:.utf8))
}
for step in ["","","inCall=true","","","muted=true","inCall=false","",""] {
    js.evaluateScript(step+";now+=1000;poll()")
}
print(js.evaluateScript("JSON.stringify(requestLog)")!.toString()!)

for step in ["inCall=true","","onStop({isTrusted:true})","","",""] {
    js.evaluateScript(step+";now+=1000;poll()")
}
precondition(js.evaluateScript("requestLog.map(x=>x.type).join(',')")!.toString()=="pulse,pulse,pulse,stop,pulse,stop")
