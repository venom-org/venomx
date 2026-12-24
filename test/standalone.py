#!/usr/bin/env python3
"""Standalone entry point: every conformance case.

Drives the real binary: interactive entry points run on PTYs (their screens
are not inspected here; test/attach.py covers rendering), headless checks
use the CLI with stdin on /dev/null. Each case has its own XDG runtime,
config and state root with the default socket inside it. Every daemon this
test starts is killed in `finally`, and the test fails if one is left.
"""
import fcntl
import hashlib
import json
import os
from pathlib import Path
import signal
import struct
import subprocess
import sys
import tempfile
import termios
import threading
import time
import traceback

import vxtest
from vxtest import until

EXE = str(Path(sys.argv[1]).resolve())
TIMEOUT = 15
ROOT = Path(tempfile.mkdtemp(prefix='vx-std-'))
PREFIX = b'\x02'  # the leader of the recipe below, Ctrl-B
# The tests key by the leader recipe: ctrl+b, then venomx's actions in `main`.
LEADER_KEYS = json.dumps(json.loads((Path(__file__).resolve().parent.parent / 'docs' / 'example' / 'leader.json').read_text())['keys'])
results = []


def ok(name):
    results.append(name)
    print(f'ok {name}', flush=True)


def children(pid):
    out = []
    for entry in Path('/proc').iterdir():
        if not entry.name.isdigit():
            continue
        try:
            stat = (entry / 'stat').read_text().rsplit(')', 1)[1].split()
            if int(stat[1]) == pid:
                out.append((int(entry.name), (entry / 'cmdline').read_bytes().split(b'\0')[:-1]))
        except OSError:
            continue
    return out


class Case(vxtest.Case):
    count = 0
    all = []

    def __init__(self, config=None, defaults=None):
        Case.count += 1
        root = ROOT / f'c{Case.count}'
        (root / 'cfg' / 'venomx').mkdir(parents=True)
        (root / 'work' / 'proj').mkdir(parents=True)
        super().__init__(EXE, root, cwd=root / 'work' / 'proj',
                         SHELL='/bin/sh', ENV='', PS1='$ ', TERM='xterm-256color')
        # The tests key by the leader ctrl+b; there is none by default.
        config = config or '{}'
        (self.root / 'cfg' / 'venomx' / 'config.json').write_text(config.replace('{', '{ "keys": ' + LEADER_KEYS + ', ', 1).replace(', }', ' }'))
        self.defaults = self.root / 'cfg' / 'xdg' / 'venomx' / 'defaults.json'
        if defaults:
            self.defaults.parent.mkdir(parents=True)
            self.defaults.write_text(defaults)
        self.owner = dict(self.env, VENOMX_TOKEN='@owner')
        self.ptys = []
        Case.all.append(self)

    def lock_holders(self):
        """Live `serve` processes holding the flock on this case's lock file."""
        lock = str(self.socket.with_suffix('.lock'))
        held = []
        for pid in self.alive():
            try:
                for fd in Path(f'/proc/{pid}/fdinfo').iterdir():
                    if os.readlink(f'/proc/{pid}/fd/{fd.name}') == lock and 'FLOCK' in fd.read_text():
                        held.append(pid)
            except OSError:
                continue
        return held

    def pty(self, *args, env=None):
        p = Pty([EXE, *args], env or self.env, self.cwd)
        self.ptys.append(p)
        return p

    def sessions(self):
        return self.cli('session', 'list')['sessions']

    def last_session(self, socket=None):
        """The file that remembers the last session of the server on `socket`."""
        key = hashlib.sha256(str(socket or self.socket).encode()).hexdigest()[:16]
        return self.root / 'state' / 'venomx' / f'last-session-{key}.json'

    def checks(self):
        return {k['id']: k for k in self.cli('doctor', token=None)['checks']}

    def close(self):
        """Stop clients, then every daemon of this case with SIGTERM."""
        for p in self.ptys:
            p.kill()
        for pid in self.alive():
            os.kill(pid, signal.SIGTERM)
        until(lambda: not self.alive(), 'case daemons stopped')


class Pty:
    """A process whose stdin/stdout are one PTY; stderr is captured."""

    def __init__(self, argv, env, cwd):
        master, slave = os.openpty()
        fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack('HHHH', 24, 80, 0, 0))
        self.proc = subprocess.Popen(argv, stdin=slave, stdout=slave, stderr=subprocess.PIPE, env=env, cwd=cwd,
                                     start_new_session=True)
        os.close(slave)
        os.set_blocking(master, False)
        self.master = master
        self.out = bytearray()
        self.err = b''
        # Drain continuously so a full PTY buffer never blocks the client.
        self.stop = False
        self.thread = threading.Thread(target=self.drain, daemon=True)
        self.thread.start()

    def drain(self):
        while not self.stop and self.master >= 0:
            try:
                chunk = os.read(self.master, 65536)
                if not chunk:
                    return
                self.out += chunk
            except BlockingIOError:
                time.sleep(.02)
            except OSError:
                return

    def type(self, data):
        os.write(self.master, data)

    def wait(self):
        code = self.proc.wait(timeout=TIMEOUT)
        self.thread.join(timeout=2)  # EIO once every slave end is closed
        self.err = self.proc.stderr.read()
        return code, self.err.decode()

    def running(self):
        return self.proc.poll() is None

    def kill(self):
        if self.proc.poll() is None:
            self.proc.kill()
            self.proc.wait(timeout=TIMEOUT)
        self.stop = True
        if self.master >= 0:
            os.close(self.master)
            self.master = -1


def shell_child(pid):
    """The login shell the daemon started: $SHELL running with argv ['-sh']."""
    for child, argv in children(pid):
        if argv == [b'-sh'] and os.path.realpath(f'/proc/{child}/exe') == os.path.realpath('/bin/sh'):
            return True
    return False


def replay(c, cursor, types):
    events = c.events(f'--after={cursor}', f'--types={json.dumps(types)}', token=None)
    return [e for e in events if e.get('type') in types]


def marker(c):
    m = c.events(token=None)[-1]
    return f"{m['source']}:{m['seq']}"


def named_servers():
    """Servers side by side, each with its own name, config file and last session."""
    c = Case()
    blah, own = c.root / 'blah.json', c.root / 'cfg' / 'venomx' / 'config.json'
    before = own.read_text()

    # `--server` before the command starts that server, and a config file that
    # does not exist means the defaults, said on the screen.
    first = c.pty('--server', 'blah', '--config', str(blah))
    until(lambda: b'does not exist' in first.out, 'the missing config file is named')
    until(lambda: b'blah/' in first.out, 'the status line names the server')
    assert not blah.exists()
    got = c.cli('server', 'get', '--server', 'blah')
    assert got['name'] == 'blah' and got['config'] == str(blah) and not got['config_exists'], got
    assert c.err('ping', code=6)['data']['socket'] == str(c.socket), 'the default server must not run'

    # A changed setting creates that file and leaves the default one alone.
    c.cli('config', 'set', '--server', 'blah', '--key', 'theme.dark', '--value', 'bone')
    assert json.loads(blah.read_text()) == {'theme': {'dark': 'bone'}} and own.read_text() == before

    # The default server beside it: other config, other sessions, no name.
    plain = c.pty()
    until(lambda: b'proj' in plain.out and c.run('ping').returncode == 0, 'the default server')
    assert b'venomx/' not in plain.out
    c.cli('session', 'create', '--name', 'second')
    listed = c.cli('server', 'list')['servers']
    assert [(s['name'], s['sessions'], s['config']) for s in listed] == [
        ('venomx', 2, str(own)), ('blah', 1, str(blah))], listed
    ok('--server and --config start a second server beside the default one; server list shows both')

    # Attaching to one server leaves what the other remembers.
    other = c.socket.with_name('blah.sock')
    until(lambda: c.last_session().exists() and c.last_session(other).exists(), 'both last sessions')
    epochs = [json.loads(c.last_session(s).read_text())['epoch'] for s in (None, other)]
    assert epochs[0] != epochs[1], epochs
    # Panes know their server by its socket and inherit no config file.
    dump = c.root / 'env'
    c.cli('session', 'create', '--server', 'blah', '--name', 'probe')
    probe = [s for s in c.cli('session', 'list', '--server', 'blah')['sessions'] if s['name'] == 'probe'][0]['session']
    c.cli('workspace', 'create', '--server', 'blah', '--session', probe, '--cwd', str(c.cwd), '--cols=80', '--rows=24',
          '--argv', json.dumps(['/bin/sh', '-c', f'env > {dump}.tmp; mv {dump}.tmp {dump}']))
    until(dump.exists, 'the pane environment')
    env = dict(line.split('=', 1) for line in dump.read_text().splitlines() if '=' in line)
    assert env['VENOMX_SOCKET'] == str(other) and not {'VENOMX_CONFIG', 'VENOMX_SERVER'} & set(env), env

    # A pane sees every server, its own token going only to its own; another
    # server takes a command without it.
    seen = c.cli('server', 'list', env=env, token=None)['servers']
    assert [(s['name'], 'config' in s) for s in seen] == [('venomx', True), ('blah', True)], seen
    assert c.err('pane', 'list', '--server=venomx', env=env, token=None, code=4)['code'] == 'denied.token'
    c.cli('pane', 'list', '--server=venomx', env={k: v for k, v in env.items() if k != 'VENOMX_TOKEN'}, token=None)

    # The same file joins the running server, another one is refused; the
    # variable only matters when a server starts.
    refused = c.pty('--server=blah', '--config', str(own))
    code, err = refused.wait()
    assert code == 5 and 'conflict.config' in err + refused.out.decode(), (code, err, refused.out)
    (c.root / 'link').symlink_to(c.root)
    for args, extra in ((['--config', str(blah)], {}), (['--config', str(c.root / 'link' / 'blah.json')], {}),
                        ([], {'VENOMX_CONFIG': str(own)})):
        again = c.pty('--server=blah', *args, env=dict(c.env, **extra))
        until(lambda: b'blah/' in again.out, 'joining the running server')
        assert again.running(), again.wait()
        again.kill()
    ok('last sessions, panes and a running server\'s config file stay each server\'s own')

    # Both variables select a server and its file; a relative path is made absolute.
    env = dict(c.env, VENOMX_SERVER='work', VENOMX_CONFIG='work.json')
    third = c.pty(env=env)
    until(lambda: b'work/' in third.out, 'the server VENOMX_SERVER names')
    got = c.cli('server', 'get', env=env)
    assert got['name'] == 'work' and got['config'] == str(c.cwd / 'work.json'), got
    ok('VENOMX_SERVER and VENOMX_CONFIG do the same')


def main():
    named_servers()
    # No terminal, no entry point; nothing is started.
    c = Case()
    for args in ([], ['new'], ['new', '-d', '--name', 'x']):
        r = c.run(*args, token=None)
        assert r.returncode == 10 and json.loads(r.stdout)['error']['code'] == 'unsupported.terminal', (args, r)
    assert not c.alive() and not c.socket.exists()
    ok('bare venomx and new without a terminal fail unsupported.terminal and start nothing')

    # One word starts an on-demand daemon, a login shell, attach.
    c = Case()
    p = c.pty()
    pid = until(lambda: c.alive(), 'on-demand daemon')[0]
    until(lambda: c.socket.exists() and c.sessions(), 'session')
    s = c.sessions()
    assert len(s) == 1 and s[0]['name'] == 'proj', s  # named after the cwd basename
    until(lambda: shell_child(pid), 'login shell child')
    checks = c.checks()
    assert checks['daemon.lifetime']['message'].startswith('on-demand'), checks['daemon.lifetime']
    assert checks['daemon.origin']['message'].startswith('origin interactive'), checks['daemon.origin']
    assert checks['daemon.interactive_start']['message'] == 'active true; persisted true'
    win = c.cli('session', 'get', '--session', s[0]['session'])['workspaces']
    assert len(win) == 1
    # Tagged root with the shell's directory, which the session list shows.
    tags = {t['key']: t['value'] for t in c.sessions()[0].get('tags', [])}
    assert tags.get('root') == str(c.cwd), tags
    # A following stream outlives the calls below, so it is no Case call.
    events = subprocess.Popen([EXE, 'events', '--types=["pane.removed","workspace.removed","session.removed"]', '--json'],
                              stdin=subprocess.DEVNULL, env=c.env, stdout=subprocess.PIPE, text=True)
    time.sleep(.3)
    last = json.loads(c.last_session().read_text())
    assert last['session'] == s[0]['session'] and last['epoch'].startswith('venomx/'), last
    p.type(b'exit\r')
    # The session stays with its empty workspace, and the screen on it.
    until(lambda: c.cli('pane', 'list')['panes'] == [], 'pane removal')
    time.sleep(.3)
    assert p.running() and len(c.cli('session', 'get', '--session', s[0]['session'])['workspaces']) == 1
    # alt+Q stops the server: no pane runs, so it does not ask.
    p.type(b'\x1bQ')
    code, err = p.wait()
    assert code == 0, (code, err)
    assert '[venomx: server stopped]' in err, err
    until(lambda: not c.alive() and not c.socket.exists(), 'daemon exit')
    out, _ = events.communicate(timeout=TIMEOUT)
    kinds = [(e['type'], e['data'].get('reason')) for e in map(json.loads, out.splitlines()) if e.get('type', '').endswith('.removed')]
    assert kinds[:1] == [('pane.removed', 'on_exit')] and ('session.removed', 'empty') not in kinds, kinds
    assert c.cli('ping', token=None, code=6)['error']['code'] == 'unavailable.not_running'
    ok('venomx starts an on-demand daemon, a login shell and attaches, tagging the session root with the cwd; exit keeps the session; alt+Q stops the daemon')
    ok('doctor reports lifetime on-demand and origin interactive')

    # A second bare venomx joins the running session as another screen, on a
    # workspace the first does not show; new makes a session.
    c = Case()
    first = c.pty()
    until(lambda: c.socket.exists() and c.sessions(), 'the first session')
    until(lambda: [x for x in c.cli('screen', 'list')['screens'] if x.get('workspace')], 'the first screen shows a workspace')
    second = c.pty()
    screens = until(lambda: (lambda xs: xs if len(xs) == 2 and all(x.get('workspace') for x in xs) else None)(c.cli('screen', 'list')['screens']), 'two screens')
    assert len(c.sessions()) == 1 and {x['session'] for x in screens} == {c.sessions()[0]['session']}, screens
    assert screens[0]['workspace'] != screens[1]['workspace'], screens
    assert first.running() and second.running()
    third = c.pty('new')
    until(lambda: len(c.sessions()) == 2, 'new makes a session')
    assert third.running()
    c.close()
    ok('a second bare venomx joins the session on another workspace; new makes a session')

    # Against a persistent daemon the session goes, the daemon stays.
    c = Case()
    d = c.serve()
    cursor = marker(c)
    p = c.pty('new', '--name', 'work')
    until(lambda: c.sessions(), 'session')
    sid = c.sessions()[0]['session']
    until(lambda: shell_child(d.pid), 'login shell child')
    p.type(b'exit\r')
    until(lambda: c.cli('pane', 'list')['panes'] == [], 'pane removal')
    time.sleep(.3)
    assert p.running() and [x['session'] for x in c.sessions()] == [sid] and d.poll() is None
    kinds = [(e['type'], e['data'].get('reason')) for e in replay(c, cursor, ['pane.removed', 'workspace.removed', 'session.removed'])]
    assert kinds == [('pane.removed', 'on_exit')], kinds
    p.type(PREFIX + b'd')
    code, err = p.wait()
    assert code == 0 and 'detached' in err, (code, err)
    assert 'origin serve' in c.checks()['daemon.origin']['message']
    ok('exiting the last shell on a persistent daemon keeps the session, its workspace and the daemon')

    # Managed-context guard before connecting; --nested with a token.
    for marker_env in ({'VENOMX_PANE': 'p0'}, {'VENOMX_PRINCIPAL': ''}):
        p = c.pty('new', '--json', env=dict(c.env, **marker_env))
        code, err = p.wait()
        assert code == 4, (marker_env, code, err)
    c2 = Case()
    p = c2.pty('new', env=dict(c2.env, VENOMX_PANE='p0'))
    assert p.wait()[0] == 4 and not c2.alive() and not c2.socket.exists()
    p = c2.pty('new', '--nested', env=dict(c2.env, VENOMX_PANE='p0', VENOMX_TOKEN='vxt_bogus'))
    assert p.wait()[0] == 6 and not c2.alive()  # never starts a daemon
    # With no daemon running, a manager's marker above the
    # caller refuses the launch and names the marker. This test holds the marker.
    c3 = Case()
    start = Path('/proc/self/stat').read_text().rpartition(')')[2].split()[19]
    c3.socket.parent.mkdir(mode=0o700)
    mark = c3.socket.parent / f'manager-{os.getpid()}-{start}'
    mark.touch(mode=0o600)
    # The marker's other cases are lifecycle.py's.
    p = c3.pty('new')
    code, err = p.wait()
    assert code == 4 and mark.name in err, (code, err)
    assert not c3.alive() and not c3.socket.exists() and list(c3.socket.parent.iterdir()) == [mark]
    owner_token = (c.root / 'run' / 'venomx' / 'venomx.owner').read_text().strip()
    nested = dict(c.env, VENOMX_PANE='p9', VENOMX_PRINCIPAL='g9', VENOMX_TOKEN=owner_token)
    p = c.pty('new', '--nested', '--name', 'inner', env=nested)
    until(lambda: [x for x in c.sessions() if x['name'] == 'inner'], 'nested session')
    time.sleep(.3)
    assert p.running()
    p.type(PREFIX + b'd')
    code, err = p.wait()
    assert code == 0 and '[venomx: detached from' in err and '(inner)' in err, (code, err)
    ok('new refuses managed contexts without connecting; --nested with a token attaches to a running daemon')

    # Selector-less attach picks the last-attached session, then detach.
    inner = [x for x in c.sessions() if x['name'] == 'inner'][0]['session']
    c.cli('session', 'create', '--name', 'newer')
    p = c.pty('attach')
    time.sleep(.5)
    assert p.running()
    p.type(PREFIX + b'd')
    code, err = p.wait()
    assert code == 0 and f'detached from {inner}' in err, (code, err)
    assert 'live session' in c.checks()['attach.last_session']['message']
    c.last_session().write_text(json.dumps({'epoch': 'venomx/stale', 'session': inner}) + '\n')
    assert c.checks()['attach.last_session']['status'] == 'warn'
    ok('selector-less attach uses the last-session file; doctor flags a stale one')

    # New -A attaches to the one match, creates when none, fails on two.
    before = len(c.sessions())
    p = c.pty('new', '-A', '-d', '--name', 'inner', '--json')
    code, _ = p.wait()
    assert code == 0 and len(c.sessions()) == before
    p = c.pty('new', '-A', '--name', 'inner')
    time.sleep(.5)
    assert p.running() and len(c.sessions()) == before
    p.type(PREFIX + b'd')
    assert p.wait()[0] == 0
    p = c.pty('new', '-A', '-d', '--name', 'fresh')
    assert p.wait()[0] == 0 and len(c.sessions()) == before + 1
    c.cli('session', 'create', '--name', 'inner')
    p = c.pty('new', '-A', '-d', '--name', 'inner', '--json')
    code, _ = p.wait()
    assert code == 5, code
    out = bytes(p.out).decode(errors='replace')
    assert 'conflict.ambiguous_name' in out, out
    ok('new -A attaches with one match, creates with none, fails conflict.ambiguous_name with two')

    # on_exit keep (the default) survives exit; run panes ignore on_exit;
    # remove cascades only as far as it empties.
    sid = c.cli('session', 'create', '--name', 'policies')['session']
    kept = c.cli('workspace', 'create', '--session', sid, '--argv', '["/bin/sh","-c","echo kept; exit 3"]')['pane']
    until(lambda: c.cli('pane', 'capture', '--pane', kept)['exited'], 'kept pane exit')
    cap = c.cli('pane', 'capture', '--pane', kept)
    assert cap['exit_code'] == 3 and 'kept' in cap['text']
    cursor = marker(c)
    split = c.cli('workspace', 'create', '--session', sid, '--argv', '["/bin/sh","-c","read x"]')
    gone = c.cli('pane', 'split', '--pane', split['pane'], '--axis', 'cols', '--on-exit', 'remove', '--argv', '["/bin/sh","-c","exit 0"]')['pane']
    until(lambda: gone not in [x['pane'] for x in c.cli('pane', 'list')['panes']], 'split pane removal')
    assert c.cli('workspace', 'get', '--workspace', split['workspace'])['nodes'] == [{'kind': 'pane', 'pane': split['pane']}]
    kinds = [(e['type'], e['data'].get('reason')) for e in replay(c, cursor, ['pane.removed', 'workspace.removed', 'workspace.layout_changed', 'session.removed'])]
    assert ('pane.removed', 'on_exit') in kinds and ('workspace.removed', 'empty') not in kinds, kinds
    # A whole workspace empties, but the session (on_empty keep) stays.
    alone = c.cli('workspace', 'create', '--session', sid, '--on-exit', 'remove', '--argv', '["/bin/sh","-c","exit 0"]')
    until(lambda: alone['workspace'] not in [w['workspace'] for w in c.cli('session', 'get', '--session', sid)['workspaces']], 'workspace removal')
    assert sid in [x['session'] for x in c.sessions()]
    started = c.cli('run', '--key', 'k1', '--session', sid, '--argv', '["/bin/sh","-c","echo ran"]')
    done = c.cli('run', 'wait', '--run', started['run'])
    assert done['outcome'] == 'succeeded'
    assert started['pane'] in [x['pane'] for x in c.cli('pane', 'list')['panes']]
    ok('on_exit=keep panes survive and can be captured; run panes ignore on_exit; cascades stop at non-empty containers')

    # Attach, session list, mcp never start a daemon (even when the
    # owner opted into on-demand session create).
    c = Case(config='{ "daemon": { "startup": "on-demand" } }\n')
    p = c.pty('attach')
    assert p.wait()[0] == 6
    # Other commands that never start one are lifecycle.py's table.
    assert not c.alive() and not c.socket.exists()
    # daemon.interactive_start = false: `new` gets unavailable.not_running.
    c3 = Case(config='{ "daemon": { "interactive_start": false } }\n')
    p = c3.pty('new')
    assert p.wait()[0] == 6 and not c3.alive()
    ok('attach never starts a daemon; interactive_start=false refuses new')

    # Two concurrent starts produce one daemon.
    c = Case()
    a = c.pty('new', '-d', '--name', 'one')
    b = c.pty('new', '-d', '--name', 'two')
    assert a.wait()[0] == 0 and b.wait()[0] == 0
    # Each client may launch a candidate and only one gets the
    # lock. A client can finish on the winner while its own candidate has not
    # reached the lock yet, so the loser is awaited; a second holder never is.
    holder = c.lock_holders()
    assert len(holder) == 1, (holder, c.alive())
    until(lambda: len(c.alive()) == 1, 'the losing candidate exits')
    assert c.alive() == holder == c.lock_holders(), (holder, c.alive())
    assert sorted(x['name'] for x in c.sessions()) == ['one', 'two']
    ok('two concurrent venomx starts produce one daemon')

    # A loser whose launcher is gone has no reader for its termination record:
    # it exits at once, without an error trace.
    reader, writer = os.pipe()
    os.close(reader)
    # Case.serve owns its output pipes; this one has no reader at all.
    r = subprocess.run([EXE, 'serve', '--lifetime=on-demand', '--json'], stdin=subprocess.DEVNULL, stdout=writer, stderr=subprocess.PIPE, env=c.env, timeout=TIMEOUT)
    os.close(writer)
    assert r.returncode == 1 and r.stderr == b'', (r.returncode, r.stderr[:500])
    assert c.alive() == holder, (holder, c.alive())
    ok('a losing candidate with no launcher left exits without an error trace')

    # attach.on_session_end = "next" moves to the next session.
    c = Case(config='{ "attach": { "on_session_end": "next" } }\n')
    d = c.serve()
    other = c.cli('session', 'create', '--name', 'other')['session']
    p = c.pty('new', '--name', 'first')
    until(lambda: len(c.sessions()) == 2, 'second session')
    until(lambda: shell_child(d.pid), 'login shell child')
    # The client may still be attaching here: its typeahead must survive the
    # raw-mode switch and the pane stream's attach.
    first = [x['session'] for x in c.sessions() if x['name'] == 'first'][0]
    c.cli('session', 'remove', '--session', first, '--recursive=true')
    until(lambda: len(c.sessions()) == 1, 'first session removal')
    time.sleep(.5)
    assert p.running(), p.wait()
    until(lambda: json.loads(c.last_session().read_text())['session'] == other, 'attached to the next session')
    p.type(PREFIX + b'd')
    code, err = p.wait()
    assert code == 0 and f'detached from {other}' in err, (code, err)
    ok('attach.on_session_end="next" attaches to the next session')

    # Keys typed while `new` is still starting reach the shell.
    # Typed right after spawning the client, before it has even connected.
    e = Case()
    ed = e.serve()
    p = e.pty('new', '--name', 'eager')
    p.type(b'exit\r')
    until(lambda: e.cli('pane', 'list')['panes'] == [], 'the shell ran exit')
    p.type(PREFIX + b'd')
    code, err = p.wait()
    assert code == 0 and 'detached' in err, (code, err)
    ed.terminate()
    ed.wait(timeout=TIMEOUT)
    ok('typeahead typed while venomx new starts reaches the pane')

    # The venom-os defaults file.
    c = Case(defaults='{ "daemon": { "interactive_start": false }, "status": { "position": "bottom" } }\n')
    p = c.pty('new')
    assert p.wait()[0] == 6 and not c.alive(), 'interactive_start=false from defaults.json must refuse new'
    d = c.serve()
    got = c.cli('config', 'get', '--key', 'daemon.interactive_start', token=None)
    assert got['content'] == 'false' and got['source'] == 'defaults', got
    assert c.checks()['daemon.interactive_start']['message'] == 'active false; persisted false'
    # A user key replaces the same default; config set writes the user file only.
    c.cli('config', 'set', '--key', 'status.position', '--value', 'off')
    got = c.cli('config', 'get', '--key', 'status.position', token=None)
    assert got['content'] == '"off"' and got['source'] == 'user', got
    assert '"bottom"' in c.defaults.read_text() and '"off"' in (c.root / 'cfg' / 'venomx' / 'config.json').read_text()
    # An invalid defaults file fails config check like an invalid user file.
    c.defaults.write_text('{ "daemon": { "interactive_start": 7 } }\n')
    bad = c.cli('config', 'check', code=2)['error']
    assert bad['code'] == 'invalid_params.config_json' and bad['data']['source'] == 'defaults', bad
    d.terminate()
    d.wait(timeout=TIMEOUT)
    ok('defaults.json: interactive_start=false refuses new, values report source defaults, user config wins, invalid defaults fail check')
    for case in Case.all:
        case.close()
    print(f'ok standalone entry point: {len(results)} cases', flush=True)


failed = False
try:
    main()
except BaseException:
    traceback.print_exc()
    failed = True
finally:
    stray = vxtest.kill_daemons(ROOT)
    subprocess.run(['rm', '-rf', str(ROOT)], check=False)
    if stray:
        print('stray daemons killed:', stray, file=sys.stderr)
    if failed or stray:
        sys.exit(1)
