#!/usr/bin/env python3
"""grants.isolation, venomx's default (off), and turning it on.

With isolation off (the default) the user's own processes drive the daemon
with nothing set, like tmux: from a shell outside venomx with no token, and
from a pane with the token venomx gave it. They hold every right, config
and audit included; only `venomx.*` stays reserved. Turning isolation on
brings back the read-only default once the server restarts.

Only an isolating venomx marks itself as a process manager next to its
socket: with isolation off, other venom daemons treat its panes as the
user's terminal. Its own owner token stays refused inside its panes.
"""
import functools
import json
from pathlib import Path
import sys
import tempfile

import vxtest
from vxtest import until

EXE = str(Path(sys.argv[1]).resolve())
TIMEOUT = 10


with tempfile.TemporaryDirectory(prefix='vx-iso-') as root:
    root = Path(root)
    # A plain script's calls: no token unless one is given.
    c = vxtest.Case(EXE, root, socket=root / 'd.sock')
    path = str(c.socket)
    cli = functools.partial(c.cli, token=None)
    err = functools.partial(c.err, code=4, token=None)

    d = c.serve()
    try:

        def marked():
            return bool(list(root.glob(f'manager-{d.pid}-*')))

        def marker_check():
            return [c for c in cli('doctor')['checks'] if c['id'] == 'grants.manager_marker'][0]

        # Isolation off: no manager marker.
        assert not marked(), list(root.iterdir())
        assert 'not marked' in marker_check()['message'], marker_check()

        # Outside venomx, no token: the user's script just works.
        who = cli('whoami')
        assert who['principal'] == 'unknown' and {'right': 'write', 'scope': '*'} in who['grants'], who
        s0 = cli('session', 'create', '--name=main')['session']
        shell = cli('workspace', 'create', f'--session={s0}', '--argv=["/bin/sh"]')
        cli('notify', 'post', '--summary=deploy done')
        assert any(n['summary'] == 'deploy done' for n in cli('notify', 'list')['notifications'])
        # With ttl_ms, bind defaults to daemon: the segment outlives the call.
        cli('status', 'set', '--id=user.build', '--text=build ok', '--style=ok', '--ttl-ms=60000')
        seg = [s for s in cli('status', 'list')['segments'] if s['id'] == 'user.build']
        assert seg and seg[0]['bind'] == 'daemon', seg
        # Without ttl_ms it still ends with the connection.
        cli('status', 'set', '--id=user.flash', '--text=x')
        assert not [s for s in cli('status', 'list')['segments'] if s['id'] == 'user.flash']
        cli('pane', 'send', f'--pane={shell["pane"]}', '--text=echo HELLO-FROM-SCRIPT\r')
        until(lambda: 'HELLO-FROM-SCRIPT' in cli('pane', 'capture', f'--pane={shell["pane"]}')['text'])
        # Namespaces are names only, but venomx.* stays reserved.
        cli('status', 'set', '--id=venom.other', '--text=x', '--ttl-ms=60000')
        assert err('status', 'set', '--id=venomx.session', '--text=x', '--ttl-ms=60000')['code'] == 'denied.namespace'
        # Every right, the owner's included: config, reload, audit.
        cli('config', 'set', '--key=status.position', '--value=bottom')
        cli('config', 'reload')
        cli('audit')

        # In a pane the owner made: its own token, the same rights.
        script = ('import json,subprocess,sys\n'
                  f'S={path!r}\n'
                  'def r(*a):\n'
                  f'    p=subprocess.run([{EXE!r},*a,"--socket",S,"--json"],capture_output=True,text=True)\n'
                  '    return p.returncode\n'
                  f'codes=[r("notify","post","--summary=from pane"),r("pane","send","--pane={shell["pane"]}","--text=echo PANE-WROTE\\r"),'
                  'r("status","set","--id=venom.pane","--text=x","--ttl-ms=60000"),r("status","set","--id=venomx.x","--text=x","--ttl-ms=60000"),'
                  'r("config","set","--key=status.position","--value=top"),r("config","reload"),r("audit")]\n'
                  'print("CODES:"+json.dumps(codes,separators=(",",":")),flush=True)\n')
        pane = cli('workspace', 'create', f'--session={s0}', f'--argv={json.dumps([sys.executable, "-c", script])}', token='@owner')['pane']
        text = until(lambda: (v['text'] if 'CODES:' in (v := cli('pane', 'capture', f'--pane={pane}'))['text'] else None))
        codes = json.loads(text.split('CODES:')[1].split()[0])
        assert codes == [0, 0, 0, 4, 0, 0, 0], codes
        until(lambda: 'PANE-WROTE' in cli('pane', 'capture', f'--pane={shell["pane"]}')['text'])
        # venomx's own owner token stays refused in its panes.
        probe = (f'VENOMX_TOKEN=@owner {EXE} whoami --socket {path} --json; echo OWNER-RC=$?')
        refused = cli('workspace', 'create', f'--session={s0}', f'--argv={json.dumps(["/bin/sh", "-c", probe + "; sleep 30"])}')['pane']
        text = until(lambda: (v['text'] if 'OWNER-RC=' in (v := cli('pane', 'capture', f'--pane={refused}'))['text'] else None))
        assert 'OWNER-RC=4' in text and 'owner_context' in text, text

        # Turning isolation on waits for a restart: reload keeps the running mode.
        cli('config', 'set', '--key=grants.isolation', '--value=true', token='@owner')
        assert cli('config', 'reload', token='@owner')['restart_required']
        assert not marked()
        cli('notify', 'post', '--summary=still open')
        pending = [c for c in cli('doctor')['checks'] if c['id'] == 'grants.isolation_pending'][0]
        assert pending['status'] == 'warn', pending
        # After a restart unknown is read-only again.
        d.terminate()
        d.communicate(timeout=TIMEOUT)
        d = c.serve()
        until(marked)
        assert 'marked as a process manager' in marker_check()['message'] and 'not marked' not in marker_check()['message'], marker_check()
        assert err('notify', 'post', '--summary=again')['code'].startswith('denied.')
        assert err('status', 'set', '--id=user.build', '--text=x', '--ttl-ms=60000')['code'].startswith('denied.')
        assert err('config', 'set', '--key=status.position', '--value=top')['code'] == 'denied.admin'
        assert err('audit')['code'] == 'denied.admin'
        assert cli('whoami')['grants'] == [{'right': 'read', 'scope': '*'}]
        # And off again: also only after a restart.
        cli('config', 'set', '--key=grants.isolation', '--value=false', token='@owner')
        assert cli('config', 'reload', token='@owner')['restart_required']
        assert marked()
        assert err('notify', 'post', '--summary=not yet')['code'].startswith('denied.')
    finally:
        d.terminate()
        d.communicate(timeout=TIMEOUT)
print('isolation: ok')
