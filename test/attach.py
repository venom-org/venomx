#!/usr/bin/env python3
"""End to end: two real `venomx attach` clients on PTYs, one session.

Each client's host-terminal output is replayed into a fresh venom-term Vt by
the vt-screen helper, so assertions read exactly what a user would see.
"""
import fcntl
import json
import os
from pathlib import Path
import re
import signal
import struct
import subprocess
import sys
import tempfile
import termios
import time

import vxtest
from vxtest import until

EXE = str(Path(sys.argv[1]).resolve())
SCREEN = str(Path(sys.argv[2]).resolve())
TIMEOUT = 10
COLS, ROWS = 100, 30
PREFIX = b'\x02'  # the leader of the recipe below, Ctrl-B
# The tests key by the leader recipe: ctrl+b, then venomx's actions in `main`.
LEADER_KEYS = json.dumps(json.loads((Path(__file__).resolve().parent.parent / 'docs' / 'example' / 'leader.json').read_text())['keys'])
PAGE_UP = b'\x1b[5~'


class Client:
    """One attach process whose stdin/stdout are a PTY of COLS x ROWS."""

    def __init__(self, args, env):
        master, slave = os.openpty()
        fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack('HHHH', ROWS, COLS, 0, 0))
        self.proc = subprocess.Popen([EXE, 'attach', *args], stdin=slave, stdout=slave,
                                     stderr=subprocess.PIPE, env=env, start_new_session=True)
        os.close(slave)
        os.set_blocking(master, False)
        self.master = master
        self.out = bytearray()

    def pump(self):
        while True:
            try:
                chunk = os.read(self.master, 65536)
            except BlockingIOError:
                return
            except OSError:  # EIO once the process has exited
                return
            if not chunk:
                return
            self.out += chunk

    def screen(self):
        self.pump()
        r = subprocess.run([SCREEN, str(COLS), str(ROWS)], input=bytes(self.out), capture_output=True, timeout=TIMEOUT)
        assert r.returncode == 0, r.stderr
        return r.stdout.decode()

    def shows(self, text, what=None):
        return until(lambda: text in self.screen(), what or f'screen showing {text!r}')

    def hides(self, text):
        return until(lambda: text not in self.screen(), f'screen hiding {text!r}')

    def type(self, data):
        os.write(self.master, data)

    def wait(self):
        try:
            code = self.proc.wait(timeout=TIMEOUT)
        finally:
            self.pump()
        return code, self.proc.stderr.read().decode()

    def kill(self):
        if self.proc.poll() is None:
            self.proc.kill()
            self.proc.wait(timeout=TIMEOUT)
        self.close()

    def close(self):
        if self.master >= 0:
            os.close(self.master)
            self.master = -1


with tempfile.TemporaryDirectory(prefix='vx-attach-') as root:
    root = Path(root)
    (root / 'cfg' / 'venomx').mkdir(parents=True)
    # Two screens on one workspace: mirror, not the default swap.
    (root / 'cfg' / 'venomx' / 'config.json').write_text('{ "keys": ' + LEADER_KEYS + ', "screens": { "same_workspace": "mirror" } }\n')
    # No colour, whatever the test runner asked for: frames are box lines,
    # the focused one heavy (thin frames are checked on a colour screen below).
    vx = vxtest.Case(EXE, root, socket=root / 'd.sock', PS1='$ ', ENV='', TERM='xterm-256color', SHELL='/bin/sh', NO_COLOR='1')
    path, env, cli = str(vx.socket), vx.env, vx.cli

    def attach(*args):
        # No VENOMX_TOKEN: screens default to the owner file.
        return Client([*args, '--socket', path], env)

    # The shared runtime validates flags before its terminal check.
    for args in (['--history=-1'], ['--history=nope'], ['--unknown=1']):
        assert cli('attach', *args, code=2)['error']['code'].startswith('invalid_params')
    assert cli('attach', '--session=s0', code=10)['error']['code'] == 'unsupported.terminal'
    # Selector constraints belong to the local handler, after terminal checks.
    # No selector is valid (the last-used session) and needs a daemon.
    for args in (['--session=s0', '--pane=p0'], ['--session=s0', '--raw=true']):
        invalid = attach(*args, '--json')
        code, err = invalid.wait()
        invalid.close()
        assert code == 2 and not err, (code, err)
        assert json.loads(invalid.out)['error']['code'] == 'invalid_params.selector', (args, invalid.out)
    assert not Path(path).exists()

    lonely_json = attach('--session=s0', '--json')
    code, err = lonely_json.wait()
    lonely_json.close()
    assert code == 6 and not err, (code, err)
    assert json.loads(lonely_json.out)['error']['code'] == 'unavailable'
    # No daemon: exit 6 without starting one.
    lonely = attach('--session', 's0')
    code, err = lonely.wait()
    lonely.close()
    assert code == 6 and 'no venomx server' in err, (code, err)
    # Agents and pipes get a clear refusal rather than a broken TUI.
    # Without --json, which every Case call adds: the refusal is plain text.
    r = subprocess.run([EXE, 'attach', '--session', 's0', '--socket', path], stdin=subprocess.DEVNULL, capture_output=True, text=True, env=env, timeout=TIMEOUT)
    assert r.returncode == 10 and 'terminal' in r.stderr, (r.returncode, r.stderr)

    d = vx.serve()
    clients = []
    try:
        missing = attach('--session', 's9')
        code, err = missing.wait()
        missing.close()
        assert code == 3 and 'no such session' in err, (code, err)

        missing_json = attach('--session=s9', '--json')
        code, err = missing_json.wait()
        missing_json.close()
        assert code == 3 and not err, (code, err)
        assert json.loads(missing_json.out)['error']['code'] == 'not_found.session'

        cli('session', 'create', '--name', 'work')
        created = cli('workspace', 'create', '--session=s0', '--argv=["/bin/sh"]')
        pane = created['pane']
        # History that the clients backfill after READY.
        cli('pane', 'send', f'--pane={pane}', '--text', 'i=0; while [ $i -lt 400 ]; do echo history-$i; i=$((i+1)); done; echo done-$i\n')
        until(lambda: 'done-400' in cli('pane', 'capture', f'--pane={pane}')['text'], 'history output')

        issued = cli('grant', 'issue', '--grants=[{"right":"read","scope":"pane:p999"}]')
        denied = Client(['--session=s0', '--json', '--socket', path],
                        dict(env, VENOMX_TOKEN=issued['token']))
        code, err = denied.wait()
        denied.close()
        assert code == 4 and not err, (code, err)
        assert json.loads(denied.out)['error']['code'] == 'denied.read'

        # A second screen starts on a workspace no other screen shows (a
        # new empty one here); going to workspace 1 shows the same one.
        def join(*args):
            c = attach(*args); clients.append(c)
            c.shows('opens a terminal')
            c.type(PREFIX + b'1')
            until(lambda: len(cli('session', 'get', '--session=s0')['workspaces']) == 1, 'the empty workspace goes')
            return c
        a = attach('--session', 's0'); clients.append(a)
        a.shows('done-400')
        b = join('--session', 's0')
        b.shows('done-400')
        # With default config the status line is the
        # top row, then a gap row, then the pane's frame. The session block
        # shows the session's name, not its ID.
        rows = a.screen().split('\n')
        # The taskbar lists the pane by its border title.
        assert rows[0].startswith('   work ◤  1 ◤  sh '), rows
        assert rows[2].strip().startswith('┏━ ○ sh '), rows
        assert any('done-400' in line for line in rows[ROWS - 6:]), rows
        # At the root map with nothing open there is no key line.
        assert not any('ctrl+b menu' in line for line in rows), rows
        assert not any(' work ◤' in line for line in rows[1:]), rows
        # `config set` moves it to the bottom on running clients, no restart.
        def status_row(c):
            return [i for i, line in enumerate(c.screen().split('\n')) if line.startswith('   work ◤  1 ◤')]
        cli('config', 'set', '--key=status.position', '--value=bottom')
        until(lambda: status_row(a) == [ROWS - 1] and status_row(b) == [ROWS - 1], 'status line on the last row')
        cli('config', 'set', '--key=status.position', '--value=top')
        until(lambda: status_row(a) == [0] and status_row(b) == [0], 'status line back at the top')
        print('ok status line on the top row by default; config set moves it live')
        # `layout.gaps` is hot: with no outer columns the frames reach the left edge, and a
        # value out of range is refused.
        assert cli('config', 'set', '--key=layout.gaps.outer.cols', '--value=17', code=2)['error']['code'].startswith('invalid_params')
        cli('config', 'set', '--key=layout.gaps.outer.cols', '--value=0')
        until(lambda: all(x.screen().split('\n')[2].startswith('┏━ ○ sh ') for x in (a, b)), 'frames at the left edge')
        cli('config', 'set', '--key=layout.gaps.outer.cols', '--value=2')
        until(lambda: all(x.screen().split('\n')[2].startswith('  ┏━ ○ sh ') for x in (a, b)), 'default gaps again')
        print('ok layout.gaps is hot and checked')
        # `g` in resize mode turns the gaps off on every screen, in the config, and on again.
        def frame_at(row, start):
            return all(x.screen().split('\n')[row].startswith(start) for x in (a, b))
        a.type(b'\x1br')
        a.type(b'g')
        until(lambda: frame_at(1, '━ ○ sh '), 'no gaps on either screen')
        # A lone pane is as wide as the screen, with no box around it.
        assert not any(ch in line for x in (a, b) for line in x.screen().split('\n') for ch in '┏┓┗┛┃'), a.screen()
        assert json.loads((root / 'cfg' / 'venomx' / 'config.json').read_text())['layout']['gaps']['enabled'] is False
        a.type(b'g')
        until(lambda: frame_at(2, '  ┏━ ○ sh '), 'the gaps back')
        a.type(b'\r')
        print('ok resize mode g turns the gaps off and on')
        # A command that sets no title shows by its
        # sampled process name in the pane's border, and the shell's name after it exits.
        def middle(c):
            return c.screen().split('\n')[2]
        # The sleep runs until the test interrupts it, so a slow sample or
        # screen replay can't miss it; each client is checked on its own.
        cli('pane', 'send', f'--pane={pane}', '--text', 'sleep 60\n')
        for c in (a, b):
            until(lambda: ' sleep ' in middle(c), 'sleep in the border')
        cli('pane', 'send', f'--pane={pane}', '--text', '\x03')
        for c in (a, b):
            until(lambda: ' sh ' in middle(c) and ' sleep ' not in middle(c), 'sh back in the border')
        print('ok the sampled foreground process names the pane in its border')
        # A segment and attention published with
        # verbs show on both clients; the connection-bound segment of the
        # CLI call is gone once its connection closes.
        cli('status', 'set', '--id=user.e2e', '--text=e2e segment', '--bind=daemon', '--style=ok')
        cli('status', 'set', '--id=user.gone', '--text=gone with conn')
        cli('pane', 'attention', f'--pane={pane}', '--level=warn', '--reason=look here')
        for c in (a, b):
            c.shows('● e2e segment')
            # The workspace with the pane is marked; the pane's mark is in its border.
            until(lambda: re.search(r'◤  1 ▲ ', c.screen().split('\n')[0]), 'workspace marked for attention')
            until(lambda: re.search(r'┏━ ▲ sh ', c.screen().split('\n')[2]), 'lone pane with its mark in its border')
            assert 'warn' not in ''.join(c.screen().split('\n')[1:]), c.screen()
            assert 'gone with conn' not in c.screen()
        cli('status', 'clear', '--id=user.e2e')
        cli('pane', 'attention', f'--pane={pane}', '--clear=true')
        a.hides('e2e segment'); b.hides('e2e segment'); a.hides('1 ▲'); b.hides('1 ▲')
        assert b'\x1b[?2004h' in a.out, 'host bracketed paste was not enabled'
        assert b'\x1b[?1003h' in a.out, 'host any-motion reports were not enabled'
        assert b'\x1b[>31u' in a.out, 'host Kitty keyboard reporting was not requested'

        # Typing in one client reaches the shared PTY and shows in both.
        a.type(b'echo typed-in-a\r')
        a.shows('┃typed-in-a'); b.shows('┃typed-in-a')

        # Scrolling is client-local: A moves back, B stays on the live screen.
        for _ in range(4):
            a.type(PREFIX + PAGE_UP)
        a.hides('typed-in-a')
        a.shows('history-285'); a.shows(' -96 ')
        screen_b = b.screen()
        assert 'typed-in-a' in screen_b and 'history-285' not in screen_b, screen_b
        # Mouse selection in B is local too and is copied through OSC 52.
        b.type(b'\x1b[<0;4;5M\x1b[<32;12;5M\x1b[<0;12;5m')
        until(lambda: (b.pump(), b'\x1b]52;c;' in b.out)[1], 'OSC 52 copy')
        a.pump()
        assert b'\x1b]52;c;' not in a.out

        # Killing one client affects neither the pane nor the other client.
        a.kill(); clients.remove(a)
        b.type(b'echo from-b\r')
        b.shows('┃from-b')
        assert 'from-b' in cli('pane', 'capture', f'--pane={pane}')['text']

        # Reattaching restores the screen from a fresh snapshot.
        a2 = join('--session', 's0')
        a2.shows('┃from-b'); a2.shows('typed-in-a')
        # Restored history is scrollable after backfill.
        a2.type(PREFIX + PAGE_UP)
        a2.hides('from-b')

        # Topology changes from any client appear in every client.
        cli('pane', 'split', f'--pane={pane}', '--axis=cols', '--argv=["/bin/sh"]')
        until(lambda: all(re.search('[│┃]', x.screen()) for x in (a2, b)), 'the split shows')
        # pane.list carries argv0, and a pane with no
        # OSC 2 title shows it on its title line.
        for p in cli('pane', 'list')['panes']:
            if p['pane'] == pane:
                assert p.get('argv0') == 'sh', p
        # The title line has no pane ID.
        until(lambda: all(re.search('[┏┌][━─] [○◆▲●✕] sh ', x.screen().split('\n')[2]) for x in (a2, b)), 'title line shows argv0')
        # A binding is a schema verb: split again from inside the client.
        b.type(PREFIX + b'-')
        until(lambda: len([n for n in cli('workspace', 'get', '--workspace=w0')['nodes'] if n['kind'] == 'pane']) == 3, 'binding split')
        b.shows('─'); a2.shows('─')
        # Removal of a focused pane falls back locally; a workspace closed under it too.
        cli('workspace', 'create', '--session=s0', '--name=logs', '--argv=["/bin/sh","-c","exit 3"]')
        b.shows('1  2 logs')
        # A client attaching later learns the name from the stream snapshot.
        a3 = attach('--session', 's0'); clients.append(a3)
        a3.shows('2 logs')
        # It started on logs, the workspace no other screen showed.
        a3.shows('exited 3')
        a3.type(PREFIX + b'1')
        b.type(PREFIX + b'2')
        b.shows('exited 3')
        # The last pane empties its workspace; a screen showing it stays there,
        # and leaving it removes it.
        cli('pane', 'remove', '--pane=p3')
        b.shows('opens a terminal')
        b.type(PREFIX + b'1')
        b.shows('from-b')
        until(lambda: len(cli('session', 'get', '--session=s0')['workspaces']) == 1, 'the empty workspace goes')

        # Detach exits cleanly and leaves the session running.
        a2.type(PREFIX + b'd')
        code, err = a2.wait()
        # A session detach says so after the terminal is restored.
        assert code == 0 and err == '[venomx: detached from s0 (work)]\n', (code, err)
        assert b'\x1b[<u' in a2.out, 'host Kitty flags were not popped'
        assert b'\x1b[?2004l' in a2.out, 'host bracketed paste was not disabled'
        assert b'\x1b[?1003l' in a2.out, 'host mouse tracking was not disabled'
        clients.remove(a2); a2.close()
        assert len(cli('pane', 'list')['panes']) == 3
        # Raw on a real PTY and a real SIGWINCH. Raw replay, filtering,
        # resume and host modes are attach_tests.zig's.
        raw_pane = cli('workspace', 'create', '--session=s0', '--cols=100', '--rows=30',
                       '--argv=["/bin/sh"]')['pane']
        cli('pane', 'send', f'--pane={raw_pane}', '--text=stty -echo; echo RAW-BEFORE\n')
        until(lambda: 'RAW-BEFORE' in cli('pane', 'capture', f'--pane={raw_pane}')['text'])
        restored = attach('--pane', raw_pane, '--raw=true'); clients.append(restored)
        restored.shows('RAW-BEFORE')
        # SIGWINCH makes the host diverge immediately. The client discards
        # raw bytes until an emulating snapshot is ready, then draws again.
        fcntl.ioctl(restored.master, termios.TIOCSWINSZ, struct.pack('HHHH', ROWS, 80, 0, 0))
        restored.proc.send_signal(signal.SIGWINCH)
        time.sleep(.2)
        restored.type(b'\x15echo FALLBACK-ALIVE\r')
        def fallback_screen():
            restored.pump()
            r = subprocess.run([SCREEN, '80', str(ROWS)], input=bytes(restored.out), capture_output=True, timeout=TIMEOUT)
            assert r.returncode == 0, r.stderr
            return r.stdout.decode()
        until(lambda: 'FALLBACK-ALIVE' in fallback_screen(), 'fallback rendering')
        restored.type(PREFIX + b'd')
        code, err = restored.wait()
        assert code == 0 and not err, (code, err)
        assert restored.out.endswith(b'\x1b[=0u'), 'raw fallback left host keyboard flags active'
        clients.remove(restored); restored.close()
        print('ok raw attach on a PTY falls back to emulation after SIGWINCH')
        print('ok two screens: shared input, local scroll/selection, kill/reattach restore, topology')
    finally:
        for c in clients:
            c.kill()
        if d.poll() is None:
            d.send_signal(signal.SIGINT)
        out, err = d.communicate(timeout=10)
        assert d.returncode == 0, (d.returncode, out, err)

# A restored archive pane shows its status in the
# client chrome (the status line), never inside its terminal cells.
with tempfile.TemporaryDirectory(prefix='vx-attach-archive-') as root:
    root = Path(root)
    (root / 'cfg' / 'venomx').mkdir(parents=True)
    (root / 'cfg' / 'venomx' / 'config.json').write_text('{ "keys": ' + LEADER_KEYS + ', "recovery": { "enabled": true, "auto": false, "interval_ms": 3600000, "terminal_text": "plain" } }\n')
    vx = vxtest.Case(EXE, root, socket=root / 'd.sock', PS1='$ ', ENV='', TERM='xterm-256color', SHELL='/bin/sh', NO_COLOR='1')
    path, env, cli = str(vx.socket), vx.env, vx.cli

    def attach(*args):
        return Client([*args, '--socket', path], env)

    vx.serve()
    try:
        cli('session', 'create', '--name', 'archive')
        pane = cli('workspace', 'create', '--session=s0', '--argv=["/bin/sh","-c","echo ARCHIVED-TEXT; exec sleep 60"]')['pane']
        until(lambda: 'ARCHIVED-TEXT' in cli('pane', 'capture', f'--pane={pane}')['text'], 'archived text')
    finally:
        vx.stop(signal.SIGINT)  # the clean shutdown writes the final checkpoint
    vx.serve()
    clients = []
    try:
        [final] = [c['checkpoint'] for c in cli('recovery', 'list')['checkpoints'] if c['status'] == 'valid']
        archive = cli('recovery', 'restore', f'--checkpoint={final}')['panes'][0]['current']
        marker = 'archive: exited, text plain'
        for args in (('--session', 's0'), ('--pane', archive)):
            c = attach(*args); clients.append(c)
            c.shows('ARCHIVED-TEXT'); c.shows(marker)
            rows = c.screen().split('\n')
            status = [i for i, line in enumerate(rows) if marker in line]
            # The status line is the top row by default.
            assert status == [0], (args, status, rows)
            assert not any('archive' in line for line in rows[1:]), (args, rows)
            c.type(PREFIX + b'd')
            code, err = c.wait()
            # Session attaches report the detach; pane attaches do not.
            assert code == 0 and err == ('[venomx: detached from s0 (archive)]\n' if args[0] == '--session' else ''), (code, err)
            clients.remove(c); c.close()
        print('ok restored archive status in the attach status line, outside pane cells')
    finally:
        for c in clients:
            c.kill()
        vx.stop(signal.SIGINT)

# The key grammar in a real client on a real PTY.
with tempfile.TemporaryDirectory(prefix='vx-keys-') as root:
    root = Path(root)
    (root / 'cfg' / 'venomx').mkdir(parents=True)
    # The defaults, with the leader ctrl+b.
    (root / 'cfg' / 'venomx' / 'config.json').write_text('{ "keys": ' + LEADER_KEYS + ' }\n')
    vx = vxtest.Case(EXE, root, socket=root / 'd.sock', PS1='$ ', ENV='', TERM='xterm-256color', SHELL='/bin/sh', NO_COLOR='1')
    path, env, cli = str(vx.socket), vx.env, vx.cli

    def capture(pane):
        return cli('pane', 'capture', f'--pane={pane}')['text']

    d = vx.serve()
    c = None
    try:
        cli('session', 'create', '--name', 'keys')
        # A program that shows every byte it gets.
        left = cli('workspace', 'create', '--session=s0', '--argv=' + json.dumps(['/bin/sh', '-c', 'stty -icanon -echo; exec cat -v']))['pane']
        c = Client(['--session', 's0', '--socket', path], env)
        c.shows('━', 'the pane')
        # Leader leader sends the leader to the pane, from legacy and Kitty
        # host input. The popup, levels, directions, resize, lock and the
        # rest of the grammar are keys_tests.zig's.
        before = capture(left).count('^B')
        c.type(PREFIX + PREFIX)
        until(lambda: capture(left).count('^B') == before + 1, 'ctrl+b in the pane')
        c.type(b'\x1b[98;5u\x1b[98;5u')
        until(lambda: capture(left).count('^B') == before + 2, 'kitty ctrl+b in the pane')
        print('ok key ctrl+b ctrl+b reaches the pane through a real client')
        c.type(PREFIX + b'd')
        code, err = c.wait()
        assert code == 0, (code, err)
        c.close()
        c = None
    finally:
        if c is not None:
            c.kill()
        if d.poll() is None:
            d.send_signal(signal.SIGINT)
        out, err = d.communicate(timeout=10)
        assert d.returncode == 0, (d.returncode, out, err)

# `config set theme` then `config reload` changes the colours (OSC 11) a
# truecolor screen paints a pane in and reports for its program, and an
# unknown theme is rejected by `config check`.
with tempfile.TemporaryDirectory(prefix='vx-attach-theme-') as root:
    root = Path(root)
    vx = vxtest.Case(EXE, root, socket=root / 'd.sock', PS1='$ ', ENV='', TERM='xterm-256color', SHELL='/bin/sh', NO_COLOR='1')
    path, env, cli = str(vx.socket), vx.env, vx.cli
    # A truecolor screen, whatever colour the test runner asked for.
    screen = {k: v for k, v in dict(env, COLORTERM='truecolor').items() if k != 'NO_COLOR'}

    def probe(tag):
        """A pane that asks for the background (OSC 11) once `go-<tag>` exists."""
        # Background (OSC 11) and cursor (OSC 12): the cursor has no libghostty default to match by luck.
        script = (f'echo ready-{tag}; while [ ! -e {root}/go-{tag} ]; do sleep 0.05; done; stty raw -echo; '
                  f"printf '\\033]11;?\\033\\\\\\033]12;?\\033\\\\'; dd bs=1 count=50 2>/dev/null > {root}/answer-{tag}; sleep 30")
        return cli('workspace', 'create', '--session=s0', f'--argv={json.dumps(["/bin/sh", "-c", script])}')['pane']

    def answer(tag, client):
        client.shows(f'ready-{tag}', 'the client to be attached to the pane')
        (root / f'go-{tag}').touch()
        # Keep reading the screen: a screen blocked on its output reports nothing.
        until(lambda: client.pump() or (root / f'answer-{tag}').exists() and (root / f'answer-{tag}').stat().st_size >= 50, f'the OSC 11/12 answers {tag}')
        return (root / f'answer-{tag}').read_text()

    d = vx.serve()
    c = None
    try:
        cli('session', 'create', '--name', 'work')
        cli('config', 'set', '--key=theme.mode', '--value=light')
        cli('config', 'reload')
        c = Client([f'--pane={probe("bone")}', '--socket', path], screen)
        got = answer('bone', c)
        assert 'rgb:ebeb/e7e7/e6e6' in got and 'rgb:2121/1212/1212' in got, got
        c.kill(); c.close(); c = None
        cli('config', 'set', '--key=theme.mode', '--value=dark')
        cli('config', 'reload')
        c = Client([f'--pane={probe("trve")}', '--socket', path], screen)
        got = answer('trve', c)
        assert 'rgb:0000/0000/0000' in got and 'rgb:f1f1/f1f1/f1f1' in got, got
        c.kill(); c.close(); c = None
        # A screen with colour draws the tiles' frames thin by default;
        # `layout.frames` is hot and checked.
        c = Client(['--session', 's0', '--socket', path], screen)
        TL = '\U0001FB7D'
        until(lambda: TL + '▔ ' in c.screen() and '▕' in c.screen() and '┃' not in c.screen(), 'thin frames by default')
        assert cli('config', 'set', '--key=layout.frames', '--value=dotted', code=2)['error']['code'].startswith('invalid_params')
        cli('config', 'set', '--key=layout.frames', '--value=lines')
        until(lambda: '┏━ ' in c.screen() and TL not in c.screen(), 'box-line frames')
        cli('config', 'set', '--key=layout.frames', '--value=thin')
        until(lambda: TL + '▔ ' in c.screen(), 'thin frames again')
        print('ok a colour screen draws thin frames by default; layout.frames is hot and checked')
        # A bad theme name never becomes effective.
        r = vx.run('config', 'set', '--key=theme.dark', '--value=../nope')
        assert r.returncode != 0, (r.stdout, r.stderr)
        assert cli('config', 'get', '--key=theme.dark')['content'] == '"trve"'
        (root / 'cfg' / 'venomx').mkdir(parents=True, exist_ok=True)
        (root / 'cfg' / 'venomx' / 'config.json').write_text('{ "theme": { "dark": "nope" } }\n')
        r = vx.run('config', 'check')
        assert r.returncode != 0 or '"valid":false' in r.stdout.replace(' ', ''), (r.returncode, r.stdout, r.stderr)
        print('ok config set theme + reload changes the OSC 11 answer of a truecolor attach; an unknown theme is rejected')
    finally:
        if c is not None:
            c.kill()
        if d.poll() is None:
            d.send_signal(signal.SIGINT)
        out, err = d.communicate(timeout=10)
        assert d.returncode == 0, (d.returncode, out, err)
