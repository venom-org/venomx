#!/usr/bin/env python3
"""Headless daemon acceptance over real CLI, MCP, NDJSON and binary sockets."""
import json
import os
from pathlib import Path
import signal
import sys
import tempfile
import time

import vxtest
from vxtest import until, Wire

EXE = str(Path(sys.argv[1]).resolve())


with tempfile.TemporaryDirectory(prefix='vx-test-') as root:
    root=Path(root)
    # These cases test grants and namespaces, so isolation is on.
    vx=vxtest.Case(EXE,root,socket=root/'d.sock',isolation=True)
    path,cli=str(vx.socket),vx.cli
    d=vx.serve()
    clients=[]
    try:
        token=(root/'d.owner').read_text().strip()
        source=vx.events(token=None)[-1]['source']
        # Two independent ordinary clients share one daemon and resource tree.
        one=Wire(path,token); two=Wire(path); clients += [one,two]
        assert one.call('session.create',{'name':'work'})['ok']=={'session':'s0','name':'work'}
        assert two.call('session.get',{'session':'s0'})['ok']['workspaces']==[]
        assert cli('session','create','--name=bad\nname',code=2)['error']['code']=='invalid_params.name'
        assert cli('pane','send','--pane=absent','--text=x',token=None,code=4)['error']['code']=='denied.write'
        assert cli('workspace','get','--workspace=absent',code=3)['error']['code']=='not_found.workspace'
        checkpoint=vx.events(token=None)[-1]; cursor=f"{checkpoint['source']}:{checkpoint['seq']}"
        # Failed exec consumes IDs but cannot publish a pane/workspace or event.
        before_principals=cli('grant','list')['principals']
        assert cli('workspace','create','--session=s0','--argv=["/no/such/executable"]',code=6)['error']['code']=='unavailable.spawn'
        assert cli('session','get','--session=s0')['workspaces']==[]
        assert cli('pane','list')['panes']==[]
        assert cli('grant','list')['principals']==before_principals
        assert [e['type'] for e in vx.events(f'--after={cursor}',token=None)]==['stream.checkpoint']
        assert cli('workspace','create','--session=s0','--argv=[]',code=2)['error']['code']=='invalid_params.argv'
        assert cli('workspace','create','--session=s0','--argv=["/bin/sh"]','--rows=0',code=2)['error']['code']=='invalid_params.size'
        # Main shell stays alive and continues collecting output with no clients.
        live=Wire(path); clients.append(live)
        live.send({'id':17,'verb':'events','params':{'types':['workspace.*']}})
        snapshot=live.read()['item']
        assert snapshot['type']=='state.snapshot' and snapshot['data']['entities']==[]
        assert live.read()['item']['type']=='stream.checkpoint'
        created=cli('workspace','create','--session=s0','--argv=["/bin/sh"]')
        announced=live.read()['item']
        assert announced['type']=='workspace.created' and announced['data']['workspace']==created['workspace']
        current=[e for item in vx.events('--types=["workspace.*"]',token=None) if item['type']=='state.snapshot' for e in item['data']['entities']]
        assert len(current)==1 and json.loads(current[0]['content'])==announced['data']
        pane=created['pane']; workspace=created['workspace']; pid=created['pid']
        # The delegation step precedes argv syntax, so the
        # rejected empty argv above consumed p1.
        assert pane=='p2' and workspace=='w1'
        script_file=root/'not-a-script'
        script_file.write_text("echo must-not-run\n")
        script_file.chmod(0o700)
        assert cli('pane','split',f'--pane={pane}','--axis=cols',f'--argv={json.dumps([str(script_file)])}',code=6)['error']['code']=='unavailable.spawn'
        assert cli('pane','remove',f'--pane={pane}',code=5)['error']['code']=='conflict.pane_running'
        assert cli('workspace','remove',f'--workspace={workspace}',code=5)['error']['code']=='conflict.not_empty'
        assert cli('session','remove','--session=s0',code=5)['error']['code']=='conflict.not_empty'
        binary=Wire(path,token,binary=True); watcher=Wire(path,binary=True); clients += [binary,watcher]
        attached,_=binary.attach(pane); watch,_=watcher.attach(pane)
        assert attached['input'] and not watch['input'] and attached['source']==source
        # CONTROL uses the same socket as pane bytes.
        binary.frame(0x10,0,{'id':91,'verb':'session.get','params':{'session':'s0'}})
        while True:
            kind,_,payload=binary.recv()
            if kind==0x10:
                assert json.loads(payload)['ok']['session']=='s0'; break
        binary.frame(0x106,1,b"printf 'FROM-BINARY\\n'\n")
        until(lambda:'FROM-BINARY' in cli('pane','capture',f'--pane={pane}')['text'])
        for c in clients: c.close()
        clients=[]
        cli('pane','send',f'--pane={pane}',"--text=sleep .1; printf 'DETACHED-OUTPUT\\n'\n")
        capture=until(lambda:(v if 'DETACHED-OUTPUT' in v['text'] else None) if (v:=cli('pane','capture',f'--pane={pane}')) else None)
        assert not capture['exited']
        assert os.path.exists(f'/proc/{pid}')
        reattached=Wire(path,binary=True); clients.append(reattached)
        _,prefix=reattached.attach(pane)
        assert b'DETACHED-OUTPUT' in prefix
        cli('pane','send',f'--pane={pane}',"--text=printf '\\033]2;shared title\\007'\n")
        until(lambda:cli('pane','list')['panes'][0]['title']=='shared title')
        # The sampled foreground process, its event and
        # title_current; OSC 133 C's cmdline.
        def fg(): return next(x for x in cli('pane','list')['panes'] if x['pane']==pane)
        assert fg()['process']=='sh' and fg()['title_current'] is True, fg()
        mark=vx.events(token=None)[-1]; after=f"{mark['source']}:{mark['seq']}"
        cli('pane','send',f'--pane={pane}',"--text=sleep 1.5\n")  # silent: only the timer sees it
        until(lambda:fg().get('process')=='sleep')
        assert fg()['title_current'] is False
        until(lambda:fg().get('process')=='sh')
        cli('pane','send',f'--pane={pane}',"""--text=python3 -c 'import sys,time; sys.stdout.write("\\033]2;PY\\007"); sys.stdout.flush(); time.sleep(1.5)'\n""")
        until(lambda:(v:=fg()).get('process')=='python3' and v['title']=='PY')
        assert fg()['title_current'] is True, fg()
        until(lambda:fg().get('process')=='sh')
        assert fg()['title_current'] is False
        mine=[e for e in vx.events(f'--after={after}',token=None) if e['data'].get('pane')==pane and e['type'] in ('pane.process_changed','pane.title_changed')]
        seen=[(e['type'][5:],e['data'].get('process',e['data'].get('title'))) for e in mine]
        assert seen==[('process_changed','sleep'),('process_changed','sh'),('process_changed','python3'),('title_changed','PY'),('process_changed','sh')], seen
        # OSC 133's cmdline is observation.zig's.
        # A small negotiated frame must reject full capture without truncation.
        small=Wire(path,maximum=4096); clients.append(small)
        large=cli('pane','split',f'--pane={pane}','--axis=cols','--cols=200','--rows=30','--argv=["/bin/sh","-c","exit 0"]')['pane']
        until(lambda:cli('pane','capture',f'--pane={large}')['exited'])
        assert small.call('pane.capture',{'pane':large})['error']['code']=='unsupported.result_size'
        cli('pane','remove',f'--pane={large}')
        # Nested split topology and exited-only removal, including exit 127.
        p2=cli('pane','split',f'--pane={pane}','--axis=cols','--argv=["/bin/sh","-c","printf \'exit-127\'; exit 127"]')['pane']
        p3=cli('pane','split',f'--pane={pane}','--axis=rows','--argv=["/bin/sh","-c","kill -TERM $$"]')['pane']
        def exited(p):
            value=cli('pane','capture',f'--pane={p}')
            return value if value['exited'] else None
        assert until(lambda:exited(p2))['exit_code']==127
        signaled=until(lambda:exited(p3)); assert signaled['signal']=='SIGTERM' and 'exit_code' not in signaled,signaled
        nodes=cli('workspace','get',f'--workspace={workspace}')['nodes']
        assert nodes[0]['axis']=='cols' and nodes[1]['axis']=='rows' and len(nodes)==5,nodes
        cli('pane','remove',f'--pane={p3}'); cli('pane','remove',f'--pane={p2}')
        assert cli('workspace','get',f'--workspace={workspace}')['nodes']==[{'kind':'pane','pane':pane}]
        # Pane-scoped discovery does not require read on the parent session.
        issued=cli('grant','issue',f'--grants={json.dumps([{"right":"read","scope":"pane:"+pane}])}')
        scoped=Wire(path,issued['token']); clients.append(scoped)
        assert scoped.call('session.list')['ok']=={'sessions':[]}
        assert len(scoped.call('pane.list')['ok']['panes'])==1
        assert scoped.call('pane.list',{'session':'s0'})['error']['code']=='denied.read'
        assert scoped.call('workspace.get',{'workspace':workspace})['error']['code']=='denied.read'
        revoked=Wire(path,issued['token'],binary=True); clients.append(revoked); revoked.attach(pane)
        cli('grant','revoke',f"--principal={issued['principal']}")
        while True:
            kind,_,data=revoked.recv()
            if kind==3:
                assert json.loads(data)['code']=='denied.read';break
        # Wildcard workspace grants expose topology, never terminal contents.
        issued=cli('grant','issue','--grants=[{"right":"read","scope":"workspace:*"}]')
        only_workspaces=Wire(path,issued['token']); clients.append(only_workspaces)
        assert 'ok' in only_workspaces.call('workspace.get',{'workspace':workspace})
        assert only_workspaces.call('pane.capture',{'pane':pane})['error']['code']=='denied.read'
        # The child environment is spawn.py's.
        # OSC status/command events are ordered before authoritative pane exit.
        osc="\x1b]7501;state=blocked:kind=permission:app=build:msg=QXBwcm92ZT8=\x07\x1b]133;C\x07"
        program='import os; os.write(1,'+repr(osc.encode())+')'
        marker=vx.events(token=None)[-1]; cursor=f"{marker['source']}:{marker['seq']}"
        observed=cli('pane','split',f'--pane={pane}','--axis=rows',f'--argv={json.dumps([sys.executable,"-c",program])}')['pane']
        until(lambda:exited(observed))
        observed_events=[e for e in vx.events(f'--after={cursor}',token=None) if e['data'].get('pane')==observed]
        kinds=[e['type'] for e in observed_events]
        assert kinds.index('command.finished') < kinds.index('pane.exited'),kinds
        statuses=[e['data'] for e in observed_events if e['type']=='program.status_changed']
        assert statuses[0]['records'][0]['msg']=='Approve?' and statuses[-1]['reason']=='process_exit' and statuses[-1]['records']==[],statuses
        cli('pane','remove',f'--pane={observed}')
        # Attention from BEL and OSC 7501 is chrome_tests.zig's.
        cli('pane','send',f'--pane={pane}',"--text=exit\n"); until(lambda:exited(pane))
        # The last tiled pane leaves the session in place, with its last workspace.
        cli('pane','remove',f'--pane={pane}')
        kept=cli('session','list')['sessions']; assert len(kept)==1,kept
        cli('session','remove',f"--session={kept[0]['session']}",'--recursive=true')
        assert cli('session','list')=={'sessions':[]}
        # Empty container snapshots persist; numeric ID ordering exceeds 9.
        for n in range(12): cli('session','create','--on-empty=keep')
        assert [s['session'] for s in cli('session','list')['sessions']]==[f's{n}' for n in range(1,13)]
        entities=[e for item in vx.events('--types=["session.*"]',token=None) if item['type']=='state.snapshot' for e in item['data']['entities']]
        assert len(entities)==12
        # An unbounded producer cannot starve the reactor. Other
        # clients' ping/capture/send, a pane stream and kill keep answering.
        flood=cli('workspace','create','--session=s1','--argv=["/bin/sh","-c","yes FLOOD"]')
        other=cli('pane','split',f'--pane={flood["pane"]}','--axis=cols','--argv=["/bin/sh"]')
        until(lambda:'FLOOD' in cli('pane','capture',f'--pane={flood["pane"]}')['text'])
        time.sleep(.3)
        def quick(fn,limit=1.5):
            started=time.monotonic(); value=fn(); took=time.monotonic()-started
            assert took<limit,(took,value); return value
        for _ in range(3): quick(lambda:cli('ping'))
        prompt=Wire(path,token); clients.append(prompt)
        for n in range(5): assert 'ok' in quick(lambda:prompt.call('ping'),.5)
        quick(lambda:cli('pane','send',f'--pane={other["pane"]}','--text=echo SIDE-$((6*7))\n'))
        until(lambda:'SIDE-42' in quick(lambda:cli('pane','capture',f'--pane={other["pane"]}'))['text'])
        assert 'FLOOD' in quick(lambda:cli('pane','capture',f'--pane={flood["pane"]}'))['text']
        viewer=Wire(path,token,binary=True); clients.append(viewer)
        quick(lambda:viewer.attach(flood['pane']))
        assert quick(lambda:cli('pane','kill',f'--pane={flood["pane"]}','--remove=true'),2)['removed'] is True
        assert not Path(f'/proc/{flood["pid"]}').exists() or 'zombie' in Path(f'/proc/{flood["pid"]}/status').read_text().lower()
        quick(lambda:cli('pane','send',f'--pane={other["pane"]}','--text=exit\n')); until(lambda:exited(other['pane']))
        cli('pane','remove',f'--pane={other["pane"]}')
        viewer.close(); prompt.close(); clients.remove(viewer); clients.remove(prompt)
        # Bound shutdown despite a connected client that never reads.
        slow=Wire(path,binary=True); clients.append(slow)
        stubborn=cli('workspace','create','--session=s1', '--argv=["/bin/sh","-c","trap \'\' HUP; echo ready; while :; do sleep 1; done"]')
        until(lambda:'ready' in cli('pane','capture',f'--pane={stubborn["pane"]}')['text'])
        started=time.monotonic(); d.send_signal(signal.SIGINT); out,err=d.communicate(timeout=5)
        assert d.returncode==0 and out=='{}\n' and not err,(d.returncode,out,err)
        assert time.monotonic()-started<3.5
        assert not Path(path).exists() and not (root/'d.owner').exists()
        assert not Path(f'/proc/{stubborn["pid"]}').exists()
        for c in clients: c.close()
        clients=[]
        d=vx.serve()
        assert vx.events(token=None)[-1]['source']!=source
        # A fresh daemon starts empty even though the clean shutdown left a
        # checkpoint; restoring one at start is opt-in.
        assert cli('session','list')['sessions']==[]
        assert any(c['status']=='valid' for c in cli('recovery','list')['checkpoints'])
        d.send_signal(signal.SIGINT); d.communicate(timeout=5); assert d.returncode==0
        # With recovery.auto the checkpoint comes back on its own at start.
        (root/'cfg'/'venomx').mkdir(parents=True,exist_ok=True); (root/'cfg'/'venomx'/'config.json').write_text('{ "recovery": { "auto": true } }\n')
        d=vx.serve()
        until(lambda:[x['name'] for x in cli('session','list')['sessions']])
        print('ok headless daemon: real socket, topology, grants, rollback, detach, OSC and shutdown')
    finally:
        for c in clients: c.close()
        if d.poll() is None: d.terminate()
        out,err=d.communicate(timeout=5)
        assert d.returncode==0 and out=='{}\n',(d.returncode,out,err)
