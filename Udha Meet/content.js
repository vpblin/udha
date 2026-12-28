(() => {
  let lastPath=location.pathname;
  let seen=0, missing=0, session=null, busy=false, counter=0, badge;
  const joined=()=>document.querySelector('button[aria-label*="Leave call" i],button[data-tooltip*="Leave call" i]');
  const microphone=()=> {
    const b=document.querySelector('button[data-is-muted][aria-label*="microphone" i],button[aria-label*="Turn off microphone" i]');
    return !!b && (b.getAttribute("data-is-muted")==="false" ||
      (!b.hasAttribute("data-is-muted") && /turn off microphone/i.test(b.getAttribute("aria-label"))));
  };
  function display(state) {
    if (!badge) {
      badge=document.createElement("button");
      badge.style.cssText="position:fixed;top:10px;right:14px;z-index:2147483647;padding:9px 15px;border-radius:18px;background:#8f1539;color:white;border:1px solid white;font:600 13px system-ui;cursor:pointer";
      badge.title="Udha Meet saves Chrome audio, mic when enabled, and visible captions locally. Click to stop.";
      badge.addEventListener("click",e=>{if(e.isTrusted)finish(true);});
      document.body.appendChild(badge);
    }
    badge.textContent="Udha · "+state+" · Stop";
  }
  const send=async msg=>{
    try{return await chrome.runtime.sendMessage({...msg,t:Date.now()});}
    catch{return null;}
  };
  function finish(manual) {
    if (manual) sessionStorage.setItem("udha-skip",location.pathname);
    else sessionStorage.removeItem("udha-skip");
    const id=session;
    session=null; seen=0; counter=0;
    sessionStorage.removeItem("udha-current");
    badge?.remove();badge=null;
    if(id)void send({type:"stop",session:id});
  }
  const region=()=>document.querySelector('[role="region"][aria-label*="Captions" i]');
  const known=new WeakMap();
  function captions(){
    const area=region();
    if (!area) {
      if (counter===1 || counter===10) {
        const b=document.querySelector('button[aria-label*="Turn on captions" i],button[aria-label*="Captions and translation" i][aria-pressed="false"]');
        if(b && b.getAttribute("aria-pressed")!=="true") {
          if(counter===1)b.click();
          else if(!document.activeElement?.isContentEditable && !/INPUT|TEXTAREA/.test(document.activeElement?.tagName||"")) {
            for(const type of ["keydown","keyup"])document.dispatchEvent(new KeyboardEvent(type,{key:"c",code:"KeyC",keyCode:67,bubbles:true}));
          }
        }
      }
      return [];
    }
    const lines=el=>(el.innerText||"").split("\n").map(x=>x.trim()).filter(Boolean);
    const blocks=new Set();
    for (const img of area.querySelectorAll("img")) {
      let el=img.parentElement;
      while(el && el!==area && lines(el).length<2)el=el.parentElement;
      if(el && el!==area)blocks.add(el);
    }
    if (!blocks.size) {
      let node=area;
      while(node.children.length===1 && lines(node.children[0]).length>=2)node=node.children[0];
      const kids=Array.from(node.children).filter(el=>lines(el).length>=2);
      for(const el of kids.length?kids:[node])blocks.add(el);
    }
    const items=[];
    for(const el of blocks){
      const [name,...rest]=lines(el),text=rest.join(" ");
      if(!name || !text)continue;
      let row=known.get(el);
      if(!row || row.name!==name || row.session!==session) {
        row={name,id:crypto.randomUUID(),start:Date.now(),session};known.set(el,row);
      }
      if(text!==row.text){row.text=text;row.end=Date.now();}
      items.push(row);
    }
    return items;
  }
  async function tick(){
    if(lastPath!==location.pathname){finish(false);lastPath=location.pathname;}
    if (!joined()){
      seen=0;
      if(++missing===3)finish(false);
      return;
    }
    missing=0;
    if(++seen<2 || busy || sessionStorage.getItem("udha-skip")===location.pathname)return;
    if(!session){
      const prev=JSON.parse(sessionStorage.getItem("udha-current")||"null");
      session=(prev?.path===location.pathname?prev.id:null)||crypto.randomUUID().replaceAll("-","");
      sessionStorage.setItem("udha-current",JSON.stringify({path:location.pathname,id:session}));
    }
    const id=session;
    busy=true;
    try {
      counter++;
      if(!badge)display("connecting");
      const items=captions();
      const r=await send({type:"pulse",session:id,title:document.title.slice(0,150),mic:microphone(),items});
      if(session!==id)return;
      if(r?.state==="expired"){finish(false);return;}
      if(r?.state==="stopped"){finish(true);return;}
      display((r?.state||"helper offline")+(items.length?"":" · check CC"));
    } finally {busy=false;}
  }
  // Mute changes should not have to wait for the next caption poll.
  const observer=new MutationObserver(records=>{
    if(!session || busy)return;
    if(records.some(r=>r.target.matches?.('button[aria-label*="microphone" i]')))void tick();
  });
  observer.observe(document.body,{subtree:true,attributes:true,attributeFilter:["data-is-muted","aria-label"]});
  setInterval(tick,1000);
})();
