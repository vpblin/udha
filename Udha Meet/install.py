"""Install the paired Meet relay without replacing Udha or changing Chrome preferences."""
import json, os, plistlib, secrets, shutil, subprocess, sys, tempfile, time, urllib.request
from pathlib import Path

here=Path(__file__).resolve().parent
home=Path.home()
projects=home/'Library/Application Support/Udha Meet'
ext=projects/'extension'
support=home/'Library/Application Support'
root=support/'Udha Meet'
app=home/'Applications/Udha Meet.app'
plist=home/'Library/LaunchAgents/local.udha.meet.recorder.plist'
domain='gui/'+str(os.getuid())
label='local.udha.meet.recorder'
helper=projects/'bridge.py'

def check(condition,why):
    if not condition:raise RuntimeError(why)

def put(path,data):
    with tempfile.NamedTemporaryFile(dir=path.parent,delete=False) as f:
        f.write(data)
        f.flush()
        os.fsync(f.fileno())
    os.replace(f.name,path)

def plan():
    spec=dict(Label=label, RunAtLoad=True, KeepAlive=True)
    if plist.exists():
        previous=plistlib.loads(plist.read_bytes())
        check(previous['Label']==label and previous['ProgramArguments'][-1]==str(helper),'Unexpected helper setup')
    spec['ProgramArguments']=['/usr/bin/python3','-B',str(helper)]
    manifest=json.loads((here/'manifest.json').read_bytes())
    check(manifest['name']=='Udha Meet' and manifest['content_scripts'][0]['matches']==['https://meet.google.com/*'] and
          'http://127.0.0.1:8771/*' in manifest['host_permissions'],'Check which extension is installed')
    key=secrets.token_hex(32)
    files={
        root/'key':key.encode(),helper:(here/'bridge.py').read_bytes(),
        ext/'background.js':(here/'background.js').read_text().replace('__PAIR__',key).encode(),
        ext/'content.js':(here/'content.js').read_bytes(),
        ext/'manifest.json':(here/'manifest.json').read_bytes(),
        projects/'daemon.py':(here/'daemon.py').read_bytes(),
        plist:plistlib.dumps(spec)
    }
    for p in [root,app,*files]:
        check(p.resolve()==p and home in p.parents,'Unexpected symlink '+str(p))
    return files

def control(action):
    arg=[domain+'/'+label] if action=='bootout' else [domain,str(plist)]
    subprocess.run(['/bin/launchctl',action]+arg,check=True,timeout=30)

def probe():
    # Test the paired endpoint without generating a recording.
    client=urllib.request.build_opener(urllib.request.ProxyHandler({}))
    headers={'Content-Type':'application/json','Origin':'chrome-extension://'+'a'*32,'X-Udha-Meet':(root/'key').read_text()}
    for i in range(25):
        try:
            with client.open('http://127.0.0.1:8771/health',timeout=1) as r:
                if json.load(r).get('udha')!=1:raise ValueError()
            msg={'session':secrets.token_hex(16),'type':'stop','t':int(time.time()*1000)}
            req=urllib.request.Request('http://127.0.0.1:8771/udha',json.dumps(msg).encode(),headers)
            with client.open(req,timeout=2) as r:
                if json.load(r).get('ok'):return
        except (OSError,ValueError):pass
        time.sleep(.5)
    raise RuntimeError('Local relay did not pass verification.')

def install(files):
    for folder in (root,ext,app.parent,plist.parent):folder.mkdir(parents=True,exist_ok=True,mode=0o700)
    check(not (root/'active.json').exists() or time.time()-(root/'active.json').stat().st_mtime>20,'Finish your call first.')
    backup=Path(tempfile.mkdtemp(prefix='before-',dir=root))
    print('Backup:',backup)
    before={p:p.read_bytes() if p.exists() else None for p in files}
    manifest={}
    for i,(p,old) in enumerate(before.items()):
        if old is not None:put(backup/str(i),old)
        manifest[str(p)]=str(i) if old is not None else None
    put(backup/'originals.json',json.dumps(manifest,indent=2).encode())
    change_app=not app.exists()
    if not change_app:
        check((app/'Contents/MacOS/UdhaMeet').read_bytes()==(here/app.name/'Contents/MacOS/UdhaMeet').read_bytes(),'A different Udha Meet build is installed. Existing app preserved.')
    running=started=False
    written=[]
    try:
        if change_app:
            subprocess.run(['/usr/bin/ditto',str(here/app.name),str(app)],check=True)
        subprocess.run(['/usr/bin/codesign','--verify','--strict',str(app)],check=True)
        if before[plist] is not None:
            control('bootout')
            running=True
        for p,data in files.items():
            check(before[p]==(p.read_bytes() if p.exists() else None),'File changed during setup: '+str(p))
            put(p,data)
            written.append(p)
            check(p.read_bytes()==data,'Verification failed: '+str(p))
        control('bootstrap')
        started=True
        probe()
    except BaseException:
        if started:
            try:control('bootout')
            except subprocess.SubprocessError:pass
        for p in reversed(written):
            if p.read_bytes()==files[p]:
                if before[p] is None:p.unlink()
                else:put(p,before[p])
        if change_app and app.exists():shutil.move(str(app),str(backup/app.name))
        if running:control('bootstrap')
        raise

def main():
    files=plan()
    subprocess.run(['/usr/bin/codesign','--verify','--strict',str(here/app.name)],check=True)
    if '--check' in sys.argv:
        print('Preflight passed. Planned changes:',[p.name for p in files])
        return
    check(subprocess.run(['/usr/bin/pgrep','-x','Udha.AIDesktop'],stdout=subprocess.DEVNULL).returncode==1,
          'Please quit Udha with Command-Q and run this file again.')
    install(files)
    print('Relay and pairing passed. Approve the Udha Meet audio prompts. In Chrome load or reload Udha Meet from ~/Library/Application Support/Udha Meet/extension, then refresh open Meet tabs.')
    subprocess.run(['/usr/bin/open',str(app),'--args','--setup'],check=True)
    subprocess.run(['/usr/bin/open','-a','Google Chrome','chrome://extensions/'],check=False)
if __name__=='__main__':
    os.umask(0o077)
    try:main()
    except Exception as e:
        print('Setup incomplete.',e)
        sys.exit(1)
