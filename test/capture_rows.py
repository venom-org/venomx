#!/usr/bin/env python3
"""pane.capture_rows over a real headless daemon, real PTYs, CLI,
NDJSON and binary pane streams. The row rules, limits and epochs are
capture_rows.zig's tests; this suite keeps what needs real panes. Expected text is computed here from the
bytes written, never by asking the daemon. Output volumes stay small: Debug
emulation of short lines is slow."""
import json
from pathlib import Path
import select
import sys
import tempfile
import time

import vxtest
from vxtest import until

EXE = str(Path(sys.argv[1]).resolve())
TIMEOUT = 15
CANARY = 'CANARY-7f3a91-SECRET'


class Rows(vxtest.Wire):
    def rows(self, **params):
        return self.call('pane.capture_rows', params)

    def frames(self, wait=.3):
        """Frames that arrive within `wait` seconds."""
        frames = []
        deadline = time.monotonic() + wait
        while True:
            left = deadline - time.monotonic()
            if left <= 0 or not select.select([self.sock], [], [], left)[0]:
                return frames
            frames.append(self.recv())

def padded(text, cols, width=None):
    return text + ' ' * (cols - (len(text) if width is None else width))


def clean(line):
    assert all(ord(ch) >= 0x20 and ord(ch) != 0x7f and not 0x80 <= ord(ch) < 0xa0 for ch in line), repr(line)


def check_page(p, cols=None):
    assert p['end'] - p['start'] >= len(p['lines'])
    assert p['bounds']['end'] - p['bounds']['active'] == p['rows'], p
    if p['done']:
        assert 'next' not in p and p['start'] + len(p['lines']) == p['end'], p
    else:
        assert p['next'] == p['start'] + len(p['lines']), p
    for line in p['lines']:
        clean(line)
    return p


with tempfile.TemporaryDirectory(prefix='vx-rows-') as root:
    root = Path(root)
    daemons = []
    clients = []

    def daemon(name, extra=None):
        vx = vxtest.Case(EXE, root / name, socket=root / f'{name}.sock', **(extra or {}))
        vx.serve(log=root / f'{name}.log')
        daemons.append(vx)
        return vx

    try:
        main = daemon('main')
        path, token, cli = str(main.socket), main.token, main.cli
        w = Rows(path, token)
        clients.append(w)
        assert cli('session', 'create')['session'] == 's0'

        def workspace(argv, cols=20, rows=4):
            return cli('workspace', 'create', '--session=s0', f'--cols={cols}', f'--rows={rows}', f'--argv={json.dumps(argv)}')['pane']

        def settle(pane, check):
            return until(lambda: (v := w.rows(pane=pane, tail=1000000)).get('ok') and check(v['ok']) and v['ok'])

        # Seq 1 1000 in a 20x4 pane.
        p0 = workspace(['/bin/sh', '-c', 'seq 1 1000; exec sleep 1000'])
        settle(p0, lambda v: v['offset'] == 4893)
        t3 = cli('pane', 'capture-rows', f'--pane={p0}', '--tail=3')
        assert t3 == {'pane': p0, 'buffer': 'primary', 'epoch': t3['epoch'], 'offset': 4893, 'cols': 20, 'rows': 4,
                      'bounds': {'oldest': 0, 'active': 997, 'end': 1001}, 'start': 998, 'end': 1001, 'done': True,
                      'lines': [padded('999', 20), padded('1000', 20), ' ' * 20]}, t3
        epoch = t3['epoch']
        # Lines for [active, end) equal pane.capture's text.
        cap = cli('pane', 'capture', f'--pane={p0}')
        b = t3['bounds']
        same = cli('pane', 'capture-rows', f'--pane={p0}', f'--epoch={epoch}', f'--start={b["active"]}', f'--end={b["end"]}')
        assert same['lines'] == cap['text'].split('\n'), (same, cap)

        # One row per error class; the rules are capture_rows.zig's table.
        e = cli('pane', 'capture-rows', f'--pane={p0}', '--tail=3', '--start=0', code=2)['error']
        assert e == {'code': 'invalid_params.rows', 'message': 'tail cannot be combined with epoch, start or end', 'data': {'param': 'tail', 'reason': 'exclusive'}}, e
        e = cli('pane', 'capture-rows', f'--pane={p0}', '--max-rows=0', code=2)['error']
        assert e['code'] == 'invalid_params.range', e
        e = cli('pane', 'capture-rows', f'--pane={p0}', f'--epoch={epoch}', '--start=990', '--end=2000', code=3)['error']
        assert e['message'] == 'rows 1001 to 1999 do not exist yet' and e['data'] == {'reason': 'future', 'buffer': 'primary', 'epoch': epoch, 'oldest': 0, 'end': 1001}, e
        assert cli('pane', 'capture-rows', '--pane=p99', '--tail=1', code=3)['error']['code'] == 'not_found.pane'

        # An exited pane stays readable.
        gone = workspace(['/bin/sh', '-c', 'printf "a\\nb\\n"'])
        until(lambda: cli('pane', 'capture', f'--pane={gone}')['exited'])
        done = cli('pane', 'capture-rows', f'--pane={gone}')
        assert done['lines'][:2] == [padded('a', 20), padded('b', 20)] and done['done'], done

        # Unicode, tab, quote and backslash; raw wire bytes unescaped.
        uni = workspace(['/bin/sh'], cols=20, rows=8)
        script = r"""printf 'START\n\303\251\ne\314\201\n\346\274\242\345\255\227\n\360\237\221\251\342\200\215\360\237\222\273\na\tb\n"\\%s\n' ''"""
        cli('pane', 'send', f'--pane={uni}', f'--text=clear; {script}; printf "%s\\n" "{CANARY}"\n')
        page = settle(uni, lambda v: any(l.startswith(CANARY) for l in v['lines']))
        lines = page['lines']
        at = max(i for i, l in enumerate(lines) if l.startswith('START'))
        assert lines[at + 1] == padded('\u00e9', 20), lines
        assert lines[at + 2] == padded('e\u0301', 20, 1), lines
        assert lines[at + 3] == padded('\u6f22\u5b57', 20, 4), lines
        assert lines[at + 4].startswith('\U0001f469'), lines
        assert lines[at + 5] == padded('a' + ' ' * 7 + 'b', 20), lines
        assert lines[at + 6] == padded('"\\', 20), lines
        w.n += 1
        w.send({'id': w.n, 'verb': 'pane.capture_rows', 'params': {'pane': uni, 'tail': 8}})
        raw = w.raw()
        assert '\u6f22\u5b57'.encode() in raw and b'\\u' not in raw and b'\\"\\\\' in raw, raw
        assert not any(b < 0x20 for b in raw[:-1]) and raw.endswith(b'\n')

        # Styles, hyperlinks, titles and clears never reach the text.
        cli('pane', 'send', f'--pane={uni}', "--text=printf '\\033[31mRED\\033[0m \\033]8;;http://x\\033\\\\LINK\\033]8;;\\033\\\\ \\033]2;T\\007\\n'; seq 1 10; printf '\\033[2J'; echo AFTER\n")
        page = settle(uni, lambda v: any(l.startswith('AFTER') for l in v['lines']))
        every = cli('pane', 'capture-rows', f'--pane={uni}')
        for line in every['lines']:
            clean(line)
            assert '\x1b' not in line
        assert any(l.startswith('RED LINK ') for l in every['lines']), every['lines']

        # 100 pipelined calls while output streams continuously.
        flood = workspace(['/bin/sh', '-c', 'while :; do echo yyyyyyyyyy; done'], cols=20, rows=4)
        settle(flood, lambda v: v['bounds']['end'] > 20)
        for n in range(100):
            w.send({'id': 1000 + n, 'verb': 'pane.capture_rows', 'params': {'pane': flood, 'tail': 50}})
        last = 0
        for n in range(100):
            reply = w.read()
            assert reply['id'] == 1000 + n
            p = check_page(reply['ok'])
            assert len(p['lines']) == p['end'] - p['start'] and p['offset'] >= last
            assert all(len(l) == 20 for l in p['lines'])
            last = p['offset']
        cli('pane', 'kill', f'--pane={flood}', '--remove=true')

        # A writer attach with the latest policy resizes the pane.
        rz = workspace(['/bin/sh', '-c', 'i=0; while :; do i=$((i+1)); echo R$i; sleep 0.01; done'], cols=20, rows=4)
        settle(rz, lambda v: v['bounds']['end'] > 10)
        pinned = w.rows(pane=rz, tail=5)['ok']
        writer = Rows(path, token, binary=True)
        clients.append(writer)
        writer.attach(rz, size={'cols': 20, 'rows': 4})
        writer.frame(0x107, 1, {'cols': 25, 'rows': 6})
        until(lambda: w.rows(pane=rz, tail=1)['ok']['cols'] == 25)
        e = w.rows(pane=rz, epoch=pinned['epoch'], start=pinned['start'], end=pinned['end'])['error']
        assert e['code'] == 'conflict.epoch', e
        t = w.rows(pane=rz, tail=3)['ok']
        assert (t['cols'], t['rows']) == (25, 6) and t['epoch'] != pinned['epoch']
        seen = {}
        for n in range(1000):
            w.send({'id': 5000 + n, 'verb': 'pane.capture_rows', 'params': {'pane': rz, 'tail': 2}})
            if n == 500:
                writer.frame(0x107, 1, {'cols': 22, 'rows': 5})
        for n in range(1000):
            p = check_page(w.read()['ok'])
            o, en = seen.get(p['epoch'], (0, 0))
            assert p['bounds']['oldest'] >= o and p['bounds']['end'] >= en, (p, o, en)
            seen[p['epoch']] = (p['bounds']['oldest'], p['bounds']['end'])
        assert len(seen) >= 2, seen
        writer.close()
        clients.remove(writer)

        # Attached viewports, streams and events are untouched.
        view = workspace(['/bin/sh', '-c', 'seq 1 60; exec sleep 1000'], cols=20, rows=4)
        settle(view, lambda v: v['bounds']['end'] == 61)
        one = Rows(path, token, binary=True)
        two = Rows(path, binary=True)
        clients += [one, two]
        one.attach(view, size={'cols': 20, 'rows': 4}, mode='emulate', history=10)
        two.attach(view, size={'cols': 20, 'rows': 4}, mode='emulate', history=40)
        one.frames()
        two.frames()
        mark = main.events()[-1]
        cursor = f"{mark['source']}:{mark['seq']}"
        vb = w.rows(pane=view, tail=1)['ok']
        forms = [{'tail': 5}, {}, {'epoch': vb['epoch'], 'start': 3, 'end': 9}, {'epoch': vb['epoch'], 'start': 0, 'max_rows': 7},
                 {'tail': 1, 'start': 0}, {'epoch': vb['epoch'] + 1}, {'epoch': vb['epoch'], 'end': 999}, {'epoch': vb['epoch'], 'start': 0, 'end': 5, 'max_bytes': 1}]
        for n in range(50):
            for f in forms:
                w.rows(pane=view, **f)
        assert one.frames() == [] and two.frames() == []
        after = w.rows(pane=view, tail=1)['ok']
        assert (after['cols'], after['rows'], after['epoch'], after['offset']) == (vb['cols'], vb['rows'], vb['epoch'], vb['offset'])
        assert [e['type'] for e in main.events(f'--after={cursor}')] == ['stream.checkpoint']

        # Per-pane read authorization; no bounds leak.
        scoped = cli('grant', 'issue', f'--grants={json.dumps([{"right": "read", "scope": "pane:" + view}])}')
        sw = Rows(path, scoped['token'])
        clients.append(sw)
        assert sw.rows(pane=view, tail=1)['ok']['lines'] == [' ' * 20]
        audit = root / 'main' / 'state' / 'venomx' / 'audit.ndjson'
        before_audit = audit.read_text().count('\n') if audit.exists() else 0
        denials = []
        for target in (p0, 'p9'):
            for params in ({'tail': 1}, {'tail': 1, 'start': 0}):
                e = sw.rows(pane=target, **params)['error']
                assert e['code'] == 'denied.read' and 'oldest' not in json.dumps(e), e
                denials.append(json.dumps(e).replace(target, 'X'))
        assert len(set(denials)) == 1, denials
        records = audit.read_text().splitlines()[before_audit:]
        assert len(records) == 4 and all('"start"' not in r and '"tail"' not in r for r in records), records
        sess = cli('grant', 'issue', '--grants=[{"right":"read","scope":"session:s0"}]')
        assert 'ok' in Rows(path, sess['token']).rows(pane=view, tail=1)
        wild = cli('grant', 'issue', '--grants=[{"right":"read","scope":"workspace:*"}]')
        assert Rows(path, wild['token']).rows(pane=view, tail=1)['error']['code'] == 'denied.read'

        # Doctor counters; the canary appears only in results.
        doctor = cli('doctor')
        text = json.dumps(doctor)
        assert 'capture_rows' in text and CANARY not in text
        check = [c for c in doctor['checks'] if c['id'] == 'capture_rows'][0]
        calls = int(check['message'].split()[0])
        assert check['status'] in ('ok', 'warn') and calls > 1000 and ' 5 denied.read,' in check['message'], check
        print('doctor:', check['status'], check['message'])

        # On a daemon whose panes keep a tiny scrollback.
        tiny = daemon('tiny', {'VENOMX_TEST_SCROLLBACK_LINES': '5'})
        tcli = tiny.cli
        tcli('session', 'create')
        tw = Rows(tiny.socket, tiny.token)
        clients.append(tw)
        tp = tcli('workspace', 'create', '--session=s0', '--cols=20', '--rows=4', '--argv=["/bin/sh","-c","i=0; while :; do i=$((i+1)); echo L$i; done"]')['pane']
        until(lambda: tw.rows(pane=tp, tail=1)['ok']['bounds']['oldest'] > 0)
        cur = tw.rows(pane=tp, tail=1)['ok']
        e = tw.rows(pane=tp, epoch=cur['epoch'], start=cur['bounds']['oldest'] - 1)['error']
        assert e['code'] == 'not_found.rows' and e['data']['reason'] == 'evicted' and e['data']['oldest'] >= cur['bounds']['oldest'], e
        e = tw.rows(pane=tp, epoch=cur['epoch'], end=cur['bounds']['end'] + 1000000)['error']
        assert e['data']['reason'] == 'future'
        evicted = complete = 0
        for attempt in range(20):
            start = tw.rows(pane=tp, tail=1000000)['ok']
            sel = {'pane': tp, 'epoch': start['epoch'], 'start': start['start'], 'end': start['end'], 'max_rows': 1}
            offset = None
            while True:
                r = tw.rows(**sel)
                if 'error' in r:
                    assert r['error']['code'] == 'not_found.rows' and r['error']['data']['reason'] == 'evicted', r
                    assert r['error']['data']['oldest'] > sel['start']
                    evicted += 1
                    break
                p = check_page(r['ok'])
                assert p['start'] == sel['start'] and len(p['lines']) == 1
                line = p['lines'][0].strip()
                if line.startswith('L') and p['start'] < p['bounds']['active']:
                    # Row content minus row address is constant: no shift.
                    k = int(line[1:]) - p['start']
                    assert offset is None or k == offset, (k, offset)
                    offset = k
                if p['done']:
                    complete += 1
                    break
                time.sleep(.02)
                sel['start'] = p['next']
        assert evicted > 0, (evicted, complete)
        print(f'ok capture_rows: CLI and NDJSON, real panes, eviction ({evicted} evicted, {complete} complete), grants, viewports')
    finally:
        for c in clients:
            try:
                c.close()
            except Exception:
                pass
        for vx in daemons:
            vx.stop(expect=None)
        # No daemon log or audit record holds pane text.
        for f in root.rglob('*'):
            if f.is_file() and f.suffix in ('.log', '.ndjson'):
                assert CANARY not in f.read_text(errors='replace'), f
