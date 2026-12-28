import json,os,plistlib,shutil,tempfile,unittest
from pathlib import Path
from unittest.mock import patch
import install as i

class Install(unittest.TestCase):
    def setUp(self):
        tmp=tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        home=Path(tmp.name).resolve()
        base=home/'source'
        ext=base/'extension'
        ext.mkdir(parents=True)
        for name in ['manifest.json','content.js','background.js']:
            shutil.copyfile(i.here/name,ext/name)
        (base/'daemon.py').touch()
        cfg=home/'config.json'
        self.cfg=cfg
        cfg.write_text(json.dumps({'newSession':{'directory':str(home/'Work')},'sessions':[1]}))
        plist=home/'agent.plist'
        plist.write_bytes(plistlib.dumps({'Label':i.label,'ProgramArguments':['python3',str(base/'relay.py')]}))
        sub=patch.multiple(i,home=home,projects=base,ext=ext,root=home/'data',app=home/'Udha Meet.app',plist=plist,helper=base/'relay.py')
        sub.start()
        self.addCleanup(sub.stop)
    def test_install(self):
        files=i.plan()
        with patch.object(i,'control') as control,patch.object(i,'probe'):
            i.install(files)
            self.assertEqual([c.args[0] for c in control.call_args_list],['bootout','bootstrap'])
            self.assertEqual(json.loads(self.cfg.read_text()),{'newSession':{'directory':str(i.home/'Work')},'sessions':[1]})
            self.assertTrue((i.root/'key').read_text() in (i.ext/'background.js').read_text())
            self.assertNotIn(self.cfg,i.plan())
    def test_fresh(self):
        i.plist.unlink()
        with patch.object(i,'control') as control,patch.object(i,'probe'):
            i.install(i.plan())
            control.assert_called_once_with('bootstrap')
            self.assertEqual(len((i.root/'key').read_text()),64)
            self.assertEqual((i.projects/'daemon.py').read_bytes(),(i.here/'daemon.py').read_bytes())
    def test_rollback(self):
        files=i.plan()
        before={p:p.read_bytes() if p.exists() else None for p in files}
        with patch.object(i,'control'),patch.object(i,'probe',side_effect=RuntimeError('fixture failed')):
            with self.assertRaises(RuntimeError):i.install(files)
        self.assertEqual(before,{p:p.read_bytes() if p.exists() else None for p in files})
        self.assertFalse(i.app.exists())
unittest.main()
