"""Private, loopback-only relay for one joined tab."""
import json, os, re, secrets, subprocess, threading, time, tempfile
from pathlib import Path
from http.server import ThreadingHTTPServer

ROOT=Path.home()/'Library/Application Support/Udha Meet'
APP=Path.home()/'Applications/Udha Meet.app'
lock=threading.Lock()
def write(path,obj):
    with tempfile.NamedTemporaryFile(dir=path.parent,delete=False,mode='w') as f:
        json.dump(obj,f,ensure_ascii=False)
    os.replace(f.name,path)
def read(path):
    try:return json.loads(path.read_bytes())
    except (ValueError,FileNotFoundError):return {}
def launch():
    subprocess.run(['/usr/bin/open','-g',str(APP)],check=True,timeout=5)

def share_with_manual_udha(daemon, a, p, now):
    # Pass the existing name matcher captions only for a concurrent Udha recording.
    for path in daemon.MEETINGS.glob("*/meeting.json"):
        try:
            meta=read(path)
            start=daemon.parse_iso(meta['createdAt'])
            end=daemon.parse_iso(meta['endedAt']) if meta.get('endedAt') else now*1000
            if min(now*1000,end)-max(start,a['start']*1000)<20000:continue
            if not meta.get('endedAt') and start<a['start']*1000-3600000:continue
            rows=read(p/'captions.json')
            if rows:
                with daemon.LOCK:
                    daemon.save_session(dict(id=a['id'],started_at=a['start']*1000,
                                             stopped_at=now*1000,utterances=rows))
            break
        except (KeyError,ValueError,OSError,TypeError):
            continue

class Relay:
    def __init__(self,root,start=launch,legacy=None):
        self.legacy=legacy
        self.root,self.launch=root,start
        self.live=root/'active.json'
        self.last_launch=0
    def event(self,m,now):
        sid=m['session']
        if not re.fullmatch('[a-f0-9]{32}',sid) or abs(m['t']/1000-now)>12:
            raise ValueError()
        p=self.root/sid
        a=read(self.live)
        same=a.get('id')==sid
        if m['type']=='stop':
            if same:
                if self.legacy:share_with_manual_udha(self.legacy,a,p,now)
                write(p/'ended.json',{'at':now})
                self.live.unlink(missing_ok=True)
            return {'ok':True}
        if m['type']!='pulse':raise ValueError()
        if (p/'ended.json').exists():return {'ok':True,'state':'stopped'}
        if same and a['time']<now-12:
            write(p/'ended.json',{'at':now})
            self.live.unlink(missing_ok=True)
            return {'ok':True,'state':'expired'}
        if not same:
            if a.get('time',0)>now-12:return {'ok':False,'state':'another call is active'}
            p.mkdir(mode=0o700,exist_ok=True)
            a=dict(id=sid,start=now,title=str(m.get('title',''))[:150] or 'Google Meet')
        items=m.get('items',[])
        if len(items)>400:raise ValueError()
        if items:
            rows=read(p/'captions.json')
            changed=False
            for b in items:
                if not (0<len(b['text'])<=20000 and 0<len(b['name'])<=250 and
                        a['start']-20<=b['start']/1000<=b['end']/1000<=now+12):continue
                k=str(b['id'])[:96]
                value={field:b[field] for field in ('text','name','start','end')}
                if rows.get(k)!=value:
                    rows[k]=value
                    changed=True
            if changed:write(p/'captions.json',rows)
        a.update(time=now,mic=m.get('mic') is True)
        write(self.live,a)
        ack=read(p/'status.json')
        if now-ack.get('time',0)>6 and now-self.last_launch>10:
            self.last_launch=now
            self.launch()
        return {'ok':True,'state':ack.get('state') if now-ack.get('time',0)<6 else 'waiting for recorder'}

def authorized(headers,key):
    return (headers.get('Host')=='127.0.0.1:8771' and
            re.fullmatch('chrome-extension://[a-p]{32}',headers.get('Origin','')) is not None and
            secrets.compare_digest(headers.get('X-Udha-Meet',''),key))
def main():
    import daemon
    os.umask(0o077)
    key=(ROOT/'key').read_text().strip()
    if len(key)!=64:raise ValueError('missing pairing')
    relay=Relay(ROOT,legacy=daemon)
    Handler=make_handler(daemon.H,relay,key)
    threading.Thread(target=daemon.worker,daemon=True).start()
    ThreadingHTTPServer(('127.0.0.1',8771),Handler).serve_forever()

def make_handler(parent,relay,key):
    class Handler(parent):
        def setup(self):
            super().setup()
            self.connection.settimeout(8)
        def do_GET(self):
            if self.path=='/health':return self.reply(200,{'ready':True,'udha':1})
            return self.reply(404,{})
        def do_POST(self):
            if self.path!='/udha':
                return self.reply(404,{})
            try:
                if not authorized(self.headers,key):return self.reply(403,{})
                n=int(self.headers['Content-Length'])
                if not 0<n<=512000:raise ValueError()
                m=json.loads(self.rfile.read(n))
                with lock:answer=relay.event(m,time.time())
            except Exception:
                return self.reply(400,{'ok':False})
            self.reply(200,answer)
    return Handler
if __name__=='__main__':main()
