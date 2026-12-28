import os,subprocess,tempfile,json,sys
from pathlib import Path
import bridge,io
import daemon
def http(relay,m,key='x'):
    body=json.dumps(m).encode()
    req=(f"POST /udha HTTP/1.0\r\nHost: 127.0.0.1:8771\r\nOrigin: chrome-extension://{'a'*32}\r\nX-Udha-Meet: {key}\r\nContent-Length: {len(body)}\r\n\r\n").encode()+body
    class Wire:
        result=b''
        def makefile(self,*args):return io.BytesIO(req)
        def settimeout(self,t):pass
        def sendall(self,data):self.result+=data
    wire=Wire()
    handler=bridge.make_handler(daemon.H,relay,'x')
    handler(wire,('127.0.0.1',1),None)
    return int(wire.result.split()[1]),json.loads(wire.result.split(b'\r\n\r\n',1)[1])

base=Path(__file__).resolve().parent
os.chdir(base)
exe=base/'Udha Meet.app/Contents/MacOS/UdhaMeet'
def test(log,exe=exe):
    assert [e['type'] for e in log]==['pulse','pulse','pulse','stop'],log
    assert [e['mic'] for e in log[:-1]]==[True,True,False]
    assert log[0]['t']==1700000004000
    headers={'Host':'127.0.0.1:8771','Origin':'chrome-extension://'+'a'*32,'X-Udha-Meet':'x'}
    assert bridge.authorized(headers,'x') and not bridge.authorized(headers,'y')
    assert not bridge.authorized({**headers,'Origin':'https://meet.google.com'},'x')
    with tempfile.TemporaryDirectory() as path:
        root=Path(path)
        started=[]
        relay=bridge.Relay(root,lambda:started.append(1))
        from unittest.mock import patch
        assert http(relay,log[0],'bad')[0]==403 and not started
        for m in log[:-1]:
            with patch('bridge.time.time',return_value=m['t']/1000):
                assert http(relay,m)[1]['ok']
        assert started==[1]
        assert not relay.event(dict(log[2],session='0'*32),log[2]['t']/1000)['ok']
        try:relay.event(log[0],log[0]['t']/1000+60)
        except ValueError:pass
        else:raise AssertionError('stale event')
        import types,datetime
        manual=[]
        legacy=types.SimpleNamespace(MEETINGS=root/'udha',parse_iso=daemon.parse_iso,LOCK=daemon.LOCK,save_session=manual.append)
        meta=root/'udha/live/meeting.json'
        meta.parent.mkdir(parents=True)
        active=bridge.read(relay.live)
        bridge.share_with_manual_udha(legacy,active,root/active['id'],active['start']+60)
        assert not manual
        bridge.write(meta,{"createdAt":datetime.datetime.fromtimestamp(active['start'],datetime.timezone.utc).isoformat()})
        bridge.share_with_manual_udha(legacy,active,root/active['id'],active['start']+60)
        assert len(manual)==1 and len(manual[0]['utterances'])==2
        subprocess.run([str(exe),'--fixture',path],check=True)
        with patch('bridge.time.time',return_value=log[-1]['t']/1000):
            assert http(relay,log[-1])[0]==200
        assert not relay.live.exists()
        assert relay.event(log[2],log[-1]['t']/1000)['state']=='stopped'
        out=next((root/'library').iterdir())
        rows=list(map(json.loads,(out/'transcript.jsonl').read_text().splitlines()))
        assert {r['speaker']:r['text'] for r in rows}=={'Me':'Hello','Sample guest':'Welcome'}
        for track in ['mic','system']:
            p=max((out/'audio').glob(track+'.*'),key=lambda f:f.stat().st_size)
            assert p.stat().st_size>1500
            subprocess.run(['/usr/bin/afinfo',str(p)],stdout=subprocess.DEVNULL,check=True)
        print('Browser fixture, mute, captions, lost heartbeat, second tab, stop and audio files passed')
if __name__=='__main__':test(json.loads(subprocess.check_output([sys.argv[1]])))
