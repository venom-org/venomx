#!/usr/bin/env python3
"""`venomx shell init` snippets in real zsh, bash and fish panes.

Each installed shell runs interactively in a venomx pane, loads its snippet
twice through the printed `eval` / `source` line, and runs a command. The
daemon must report the OSC 133 `cmdline` on `command.started` and the
real exit status on `command.finished`. Shells that are not installed are
skipped and named.
"""
import json
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import tempfile

import vxtest
from vxtest import until

EXE = str(Path(sys.argv[1]).resolve())
TIMEOUT = 10

SHELLS = {
    'zsh': (['zsh', '-f', '-i'], f'eval "$({EXE} shell init --shell=zsh)"'),
    'bash': (['bash', '--norc', '--noprofile', '-i'], f'eval "$({EXE} shell init --shell=bash)"'),
    'fish': (['fish', '--no-config', '-i'], f'{EXE} shell init --shell=fish | source'),
}


with tempfile.TemporaryDirectory(prefix='vx-shell-') as root:
    root = Path(root)
    c = vxtest.Case(EXE, root, socket=root / 'd.sock')
    env, cli = c.env, c.cli

    def events(after=None):
        if after is None:
            return c.events()
        return [e for e in c.events(f'--after={after}') if e['type'] not in ('stream.checkpoint', 'state.snapshot')]

    # Without --json the command prints only the script; outside a pane it does nothing.
    plain = subprocess.run([EXE, 'shell', 'init', '--shell=bash'], env=env, capture_output=True, text=True, timeout=TIMEOUT)
    assert plain.returncode == 0 and plain.stdout.startswith('# venomx shell integration for bash'), plain
    outside = subprocess.run(['bash', '--norc', '-c', plain.stdout + '\necho "[${PS0-}]"'], env=env, capture_output=True, text=True, timeout=TIMEOUT)
    assert outside.stdout.strip() == '[]', outside
    assert json.loads(subprocess.run([EXE, 'shell', 'init', '--shell=fish', '--json'], env=env, capture_output=True, text=True, timeout=TIMEOUT).stdout)['shell'] == 'fish'

    d = c.serve()
    try:
        sid = cli('session', 'create', '--on-empty=keep')['session']
        ran = []
        for shell, (argv, load) in SHELLS.items():
            if shutil.which(argv[0]) is None:
                print(f'skip {shell}: not installed')
                continue
            argv = [shutil.which(argv[0]), *argv[1:]]
            created = cli('workspace', 'create', f'--session={sid}', f'--argv={json.dumps(argv)}')
            pane = created['pane']
            mark = events()[-1]  # the checkpoint names the current position
            after = f"{mark['source']}:{mark['seq']}"
            for _ in range(2):  # a second load adds no second set of marks
                cli('pane', 'send', f'--pane={pane}', f'--text={load}\n')
            cli('pane', 'send', f'--pane={pane}', '--text=echo "hi there"; false\n')

            def finished():
                evs = [e for e in events(after) if e['data'].get('pane') == pane]
                done = [e for e in evs if e['type'] == 'command.finished']
                return evs if any(e.get('data', {}).get('exit_code') == 1 for e in done) else None
            evs = until(finished, f'{shell}: command.finished with status 1')
            started = [e['data'].get('cmdline') for e in evs if e['type'] == 'command.started']
            assert started[-1] == 'echo "hi there"; false', (shell, started)
            assert started.count('echo "hi there"; false') == 1, (shell, started)
            if shell == 'bash':
                # A line history leaves out has no cmdline, never the previous one.
                mark = events()[-1]
                after = f"{mark['source']}:{mark['seq']}"
                cli('pane', 'send', f'--pane={pane}', '--text=HISTCONTROL=ignorespace\n')
                cli('pane', 'send', f'--pane={pane}', '--text= echo hidden; true\n')
                evs = until(lambda: [e for e in events(after) if e['type'] == 'command.finished' and e['data'].get('pane') == pane and e['data'].get('exit_code') == 0][1:] and events(after), 'bash: hidden command finished')
                last = [e['data'] for e in evs if e['type'] == 'command.started' and e['data'].get('pane') == pane][-1]
                assert 'cmdline' not in last, last
            cli('pane', 'kill', f'--pane={pane}', '--remove=true')
            ran.append(shell)
        assert ran, 'no shell to test'
        print(f'ok shell init snippets report cmdline and status in {", ".join(ran)}')
    finally:
        if d.poll() is None:
            d.send_signal(signal.SIGINT)
        d.communicate(timeout=10)
