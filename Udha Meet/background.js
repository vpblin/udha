// Installed with a random pairing key shared only with the local relay.
const key = "__PAIR__";
async function post(msg) {
  try {
    const response = await fetch("http://127.0.0.1:8771/udha", {
      method:"POST", redirect:"error", signal:AbortSignal.timeout(4500),
      headers:{"Content-Type":"application/json","X-Udha-Meet":key},
      body:JSON.stringify(msg)
    });
    return await response.json();
  } catch { return {ok:false}; }
}
async function relay(msg, sender) {
  if (sender.id!==chrome.runtime.id || sender.frameId!==0 ||
      !sender.url?.startsWith("https://meet.google.com/") ||
      !["pulse","stop"].includes(msg.type)) return {ok:false};
  const tab="call-"+sender.tab.id;
  if (msg.type==="pulse") await chrome.storage.local.set({[tab]:msg.session});
  else await chrome.storage.local.remove(tab);
  return post(msg);
}
chrome.runtime.onMessage.addListener((msg,sender,reply)=>{
  relay(msg,sender).then(reply,()=>reply({ok:false})); return true;
});
async function closeCall(id) {
  const tab="call-"+id;
  const session=(await chrome.storage.local.get(tab))[tab];
  if (!session) return;
  await chrome.storage.local.remove(tab);
  await post({type:"stop",session,t:Date.now()});
}
chrome.tabs.onRemoved.addListener(closeCall);
chrome.tabs.onUpdated.addListener((id,change)=>{
  if (change.url && !change.url.startsWith("https://meet.google.com/")) closeCall(id);
});
