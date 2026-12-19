"""Shared support for the venomx process suites.

Waits on a condition, an NDJSON/binary socket client, an isolated client
environment, the discovery of `serve` daemons, and `Case`: one isolated root
with the daemon it serves and the CLI, MCP and event calls against it. Every
suite runs its CLI calls through a `Case`. A suite imports what it uses:
`from vxtest import until, Wire`.
"""
from collections import namedtuple
import json
import os
from pathlib import Path
import signal
import socket
import struct
import subprocess
import time

TIMEOUT = 15
CAPS = ('cancel', 'venomx.pane_stream')


def until(fn, what='condition', timeout=TIMEOUT, every=.02):
    """Polls `fn` until it returns a truthy value, and returns that value."""
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        value = fn()
        if value:
            return value
        time.sleep(every)
    raise AssertionError(f'{what} did not become true')


def clean_env(**extra):
    """This process's environment without venomx variables, tokens,
    principals or token-shaped values."""
    env = {
        k: v for k, v in os.environ.items()
        if not k.startswith('VENOMX_') and not k.endswith(('_TOKEN', '_PRINCIPAL'))
        and 'vnt1.' not in v
    }
    env.update(extra)
    return env


def sandbox(root, isolation=False, runtime=False, **extra):
    """A client environment whose HOME and XDG folders are under `root`.

    With `isolation`, the system defaults turn grants.isolation on. With
    `runtime`, XDG_RUNTIME_DIR is `root/run` too, so the default socket is
    `root/run/venomx/venomx.sock`."""
    root = Path(root)
    root.mkdir(parents=True, exist_ok=True, mode=0o700)
    env = clean_env(
        HOME=str(root),
        XDG_CONFIG_HOME=str(root / 'cfg'),
        XDG_CONFIG_DIRS=str(root / 'cfg' / 'xdg'),
        XDG_STATE_HOME=str(root / 'state'),
        # No desktop entries from the host: a test that needs some makes its own.
        XDG_DATA_HOME=str(root / 'data'),
        XDG_DATA_DIRS=str(root / 'data' / 'dirs'),
    )
    if runtime:
        (root / 'run').mkdir(exist_ok=True, mode=0o700)
        env['XDG_RUNTIME_DIR'] = str(root / 'run')
    if isolation:
        defaults = root / 'cfg' / 'xdg' / 'venomx'
        defaults.mkdir(parents=True, exist_ok=True)
        (defaults / 'defaults.json').write_text('{ "grants": { "isolation": true } }\n')
    env.update(extra)
    return env


def alive(pid):
    try:
        state = Path(f'/proc/{pid}/stat').read_text().rsplit(')', 1)[1].split()[0]
    except OSError:
        return False
    return state != 'Z'


def daemons(root):
    """PIDs of live `serve` processes whose argv or environment names `root`."""
    needle = str(root).encode()
    found = []
    for entry in Path('/proc').iterdir():
        if not entry.name.isdigit():
            continue
        try:
            argv = (entry / 'cmdline').read_bytes().split(b'\0')
            environ = (entry / 'environ').read_bytes()
        except OSError:
            continue
        named = any(needle in a for a in argv) or needle in environ
        if b'serve' in argv and named and alive(int(entry.name)):
            found.append(int(entry.name))
    return found


def kill_daemons(root):
    """SIGKILLs the daemons under `root` and returns their PIDs."""
    found = daemons(root)
    for pid in found:
        try:
            os.kill(pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
    return found


def mcp(exe, env, name, arguments, *args):
    """One MCP tools/call through `exe mcp`: (decoded body, isError)."""
    msgs = [
        {'jsonrpc': '2.0', 'id': 0, 'method': 'initialize', 'params': {
            'protocolVersion': '2025-06-18', 'capabilities': {},
            'clientInfo': {'name': 't', 'version': '0'}}},
        {'jsonrpc': '2.0', 'method': 'notifications/initialized'},
        {'jsonrpc': '2.0', 'id': 1, 'method': 'tools/call',
         'params': {'name': name, 'arguments': arguments}},
    ]
    r = subprocess.run(
        [exe, 'mcp', *args], input=''.join(json.dumps(m) + '\n' for m in msgs),
        capture_output=True, text=True, timeout=TIMEOUT, env=env,
    )
    assert r.returncode == 0 and not r.stderr, (r.returncode, r.stderr)
    replies = [json.loads(line) for line in r.stdout.splitlines()]
    reply = [m for m in replies if m.get('id') == 1][0]['result']
    return json.loads(reply['content'][0]['text']), reply['isError']


class Wire:
    """One client connection: NDJSON requests, or binary frames after 0xf5."""

    def __init__(self, path, token=None, binary=False, maximum=1048576, caps=CAPS):
        self.sock = socket.socket(socket.AF_UNIX)
        self.sock.settimeout(TIMEOUT)
        self.sock.connect(str(path))
        self.io = self.sock.makefile('rwb', buffering=0)
        self.n = 100
        self.pending = []
        params = {'proto': [1], 'caps': list(caps), 'max_frame': maximum}
        if token:
            params['auth'] = {'token': token}
        if binary:
            self.io.write(b'\xf5')
            self.frame(1, 0, params)
            assert self.recv()[0] == 2
        else:
            self.send({'id': 0, 'verb': 'hello', 'params': params})
            assert 'ok' in self.read(), 'hello failed'

    def send(self, value):
        self.io.write(json.dumps(value, separators=(',', ':')).encode() + b'\n')

    def pipeline(self, *requests):
        self.io.write(b''.join(
            json.dumps(r, separators=(',', ':')).encode() + b'\n' for r in requests
        ))

    def raw(self):
        return self.io.readline()

    def read(self):
        line = self.raw()
        assert line, 'connection closed'
        return json.loads(line)

    def request(self, verb, params=None):
        """Sends one request and returns its id."""
        self.n += 1
        self.send({'id': self.n, 'verb': verb, 'params': params or {}})
        return self.n

    def reply(self, n):
        """The reply to request `n`; other messages wait in `pending`."""
        for i, m in enumerate(self.pending):
            if m.get('id') == n and ('ok' in m or 'error' in m):
                return self.pending.pop(i)
        while True:
            m = self.read()
            if m.get('id') == n and ('ok' in m or 'error' in m):
                return m
            self.pending.append(m)

    def call(self, verb, params=None):
        return self.reply(self.request(verb, params))

    def frame(self, kind, stream, payload):
        if not isinstance(payload, bytes):
            payload = json.dumps(payload, separators=(',', ':')).encode()
        self.io.write(struct.pack('>HII', kind, stream, len(payload)) + payload)

    def exact(self, n):
        out = b''
        while len(out) < n:
            chunk = self.io.read(n - len(out))
            assert chunk, 'connection closed'
            out += chunk
        return out

    def recv(self):
        kind, stream, n = struct.unpack('>HII', self.exact(10))
        return kind, stream, self.exact(n)

    def attach(self, pane, stream=1, mode='raw', size=None, history=0):
        """Attaches a pane stream; returns (ATTACHED payload, replayed bytes)."""
        self.frame(0x100, stream, {
            'pane': pane, 'mode': mode, 'formats': ['vt'],
            'size': size or {'cols': 80, 'rows': 24}, 'history': history,
        })
        attached, prefix = None, b''
        while True:
            kind, number, data = self.recv()
            assert number == stream
            assert kind != 3, data
            if kind == 0x101:
                attached = json.loads(data)
            elif kind == 0x102:
                prefix += data[12:]
            elif kind == 0x103:
                return attached, prefix

    def close(self):
        self.io.close()
        self.sock.close()


Stopped = namedtuple('Stopped', 'code out err elapsed')


class Case:
    """One isolated root: its sandbox environment, the daemon it serves, and
    CLI calls against that daemon.

    With `socket`, the daemon listens there and every call passes `--socket`;
    without, both use the default socket under `root/run`. `env` is what CLI
    calls get (on-demand starts inherit it, `extra` adds to it); `serve_env`
    reaches only the daemon `serve` starts. Every call's output is kept
    in `outputs` (a shared list if one is given) for leak checks."""

    def __init__(self, exe, root, socket=None, cwd=None, isolation=False, outputs=None,
                 serve_env=None, **extra):
        self.exe = exe
        self.root = Path(root)
        self.env = sandbox(self.root, isolation=isolation, runtime=socket is None, **extra)
        self.socket = Path(socket) if socket else self.root / 'run' / 'venomx' / 'venomx.sock'
        self.flags = ['--socket', str(socket)] if socket else []
        self.cwd = cwd
        self.serve_env = serve_env or {}
        self.outputs = [] if outputs is None else outputs
        self.daemon = None
        self.log = None
        self.token = None

    def run(self, *args, token='@owner', env=None, record=True):
        """One CLI call: the completed process. `env` replaces this case's
        environment; `token` (None for none) is set on top of either."""
        e = dict(self.env if env is None else env)
        if token:
            e['VENOMX_TOKEN'] = token
        started = time.monotonic()
        r = subprocess.run(
            [self.exe, *args, *self.flags, '--json'], stdin=subprocess.DEVNULL, env=e,
            cwd=self.cwd, capture_output=True, text=True, timeout=TIMEOUT,
        )
        r.elapsed = time.monotonic() - started
        if record:
            self.outputs.append(r.stdout + r.stderr)
        return r

    def cli(self, *args, code=0, stderr_ok=False, **kw):
        """A call that exits `code` and prints one JSON reply (None for no
        output). With `stderr_ok`, stderr may be written: (reply, elapsed,
        stderr)."""
        r = self.run(*args, **kw)
        assert r.returncode == code, (args, r.returncode, r.stdout, r.stderr)
        assert stderr_ok or not r.stderr, (args, r.stderr)
        lines = r.stdout.splitlines()
        assert len(lines) <= 1, (args, r.stdout)  # no readiness chatter
        value = json.loads(lines[0]) if lines else None
        return (value, r.elapsed, r.stderr) if stderr_ok else value

    def err(self, *args, code, **kw):
        """The error body of a call that fails with exit `code`."""
        return self.cli(*args, code=code, **kw)['error']

    def verb(self, verb, params, token='@owner'):
        """(ok, body, exit code) of one verb through the CLI, params given as
        the verb's."""
        args = verb.split('.')
        for k, v in params.items():
            args.append(f'--{k.replace("_", "-")}={v if isinstance(v, str) else json.dumps(v)}')
        r = self.run(*args, token=token)
        assert not r.stderr, r.stderr
        out = json.loads(r.stdout)
        if 'error' in out:
            return False, out['error'], r.returncode
        return True, out, r.returncode

    def events(self, *args, **kw):
        """Retained events, oldest first, without following."""
        r = self.run('events', '--follow=false', *args, **kw)
        assert r.returncode == 0 and not r.stderr, (args, r.returncode, r.stdout, r.stderr)
        return [json.loads(line) for line in r.stdout.splitlines() if line.strip()]

    def mcp(self, name, arguments, token='@owner'):
        """One MCP tools/call: (decoded body, isError)."""
        e = dict(self.env, VENOMX_TOKEN=token) if token else self.env
        body, is_error = mcp(self.exe, e, name, arguments, *self.flags)
        self.outputs.append(json.dumps(body))
        return body, is_error

    def alive(self):
        return daemons(self.root)

    def serve(self, *args, cwd=None, log=None, **env):
        """Starts `serve` with this case's environment plus `env` and returns
        it once it answers a ping. Its output goes to the file `log`, or to
        pipes that `stop` reads."""
        out = subprocess.PIPE
        if log:
            self.log = out = open(log, 'w')
        self.daemon = d = subprocess.Popen(
            [self.exe, 'serve', *self.flags, *args, '--json'], stdin=subprocess.DEVNULL,
            env=dict(self.env, **self.serve_env, **env), cwd=cwd, stdout=out, stderr=out, text=True,
        )
        # A SIGKILLed predecessor leaves a stale socket path: wait for a reply.
        until(lambda: d.poll() is not None or (
            self.socket.exists() and self.run('ping', token=None, record=False).returncode == 0
        ), 'daemon reply')
        assert d.poll() is None, d.communicate()
        self.token = self.socket.with_suffix('.owner').read_text().strip()
        return d

    def stop(self, sig=signal.SIGTERM, expect=0):
        """Signals the daemon this case started and waits for it to exit
        `expect` (None for any code); once it exits on its own terms, its
        socket is gone too."""
        d, self.daemon = self.daemon, None
        if d is None:
            return None
        started = time.monotonic()
        if d.poll() is None:
            d.send_signal(sig)
        out, err = d.communicate(timeout=TIMEOUT)
        if self.log:
            self.log.close()
            self.log = None
        elapsed = time.monotonic() - started
        self.outputs.append((out or '') + (err or ''))
        if expect is not None:
            assert d.returncode == expect, (d.returncode, out, err)
        if sig != signal.SIGKILL and d.returncode == 0:
            until(lambda: not self.socket.exists(), 'socket removal')
        return Stopped(d.returncode, out, err, elapsed)

    def kill(self):
        """SIGKILLs the daemon this case started, if it still runs."""
        if self.daemon and self.daemon.poll() is None:
            self.daemon.kill()
            self.daemon.wait()
        self.daemon = None
