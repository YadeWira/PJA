#!/usr/bin/env python3
"""zpaqlvm.c against zpaqlvm.py's class VM, the reference: random programs of
every instruction, and a real decoder on a real segment. After each segment
the output, the steps, B, C, D, F, R, H and M (what lasts from one run to
the next) must be the same, and an error on one must be an error on the other.

    test_zpaqlvm.py [<programs>]              3000 by default
    test_zpaqlvm.py <programs> <segment> <ph>  and pjals8's decoder on it
                                               (pas/tests/zpaql_segments)"""
import os, random, re, sys
import zpaqlvm

HERE = os.path.dirname(os.path.abspath(__file__))
if not zpaqlvm.clib():
    sys.exit('FAIL: zpaqlvm.c was not built')
VALID = [i for i, n in enumerate(zpaqlvm.OPCODES) if n]
JUMPS = (zpaqlvm.OP['jt'], zpaqlvm.OP['jf'], zpaqlvm.OP['jmp'])
LJ, HALT, ERROR = zpaqlvm.OP['lj'], zpaqlvm.OP['halt'], zpaqlvm.OP['error']
BAD = [i for i in range(256) if i not in VALID]
ran = set()


def program(rng):
    """random instructions, their jumps forward onto an instruction (loops
    are the decoder's part); one in 10 past 256 bytes, for lj; one in 20 ends badly: an error instruction, an
    opcode that is none, or the end of the program with no halt"""
    ops = [rng.choice(VALID) for _ in range(rng.randrange(1, 60 if rng.random() < 0.9 else 600))]
    ops = [o for o in ops if o not in (HALT, ERROR)]
    ops += [HALT] if rng.random() < 0.95 else rng.choice(([ERROR], [rng.choice(BAD)], []))
    at, pc = [], 0
    for o in ops:
        at.append(pc)
        pc += 3 if o == LJ else 2 if o & 7 == 7 and o in VALID else 1
    ran.update(ops)
    code = []
    for i, o in enumerate(ops):
        code.append(o)
        if o == LJ:
            t = rng.choice(at[i + 1:] or [pc])
            code += [t & 255, t >> 8]
        elif o in JUMPS:
            near = [t for t in at[i + 1:] if t - at[i] - 2 <= 127] or [at[i] + 2]
            code.append(rng.choice(near) - at[i] - 2)
        elif o & 7 == 7 and o in VALID:
            code.append(rng.randrange(8) if o in (7, 15, 23, 31, 55) and rng.random() < 0.7 else rng.randrange(256))
    return code


def same(code, ph, pm, segments, what):
    p, c = zpaqlvm.PyVM(code, ph, pm), zpaqlvm.CVM(code, ph, pm)
    for seg in segments:
        errs = []
        for vm in (p, c):
            try:
                vm.segment(seg)
                errs.append(None)
            except (RuntimeError, IndexError) as e:
                errs.append(e)
        if (errs[0] is None) != (errs[1] is None):
            sys.exit('FAIL: %s: Python %r, C %r' % (what, errs[0], errs[1]))
        if errs[0]:
            return False
        s = c.p.contents
        a = (bytes(p.out), p.steps, p.b, p.c, p.d, int(p.f), list(p.r), p.h, bytes(p.m))
        b = (c.out, s.steps, s.b, s.c, s.d, s.f, list(s.r), s.h[:1 << ph], bytes(s.m[:1 << pm]))
        for name, x, y in zip(('output', 'steps', 'B', 'C', 'D', 'F', 'R', 'H', 'M'), a, b):
            if x != y:
                sys.exit('FAIL: %s: %s differs' % (what, name))
    return True


n = int(sys.argv[1]) if len(sys.argv) > 1 else 3000
good = bad = 0
for k in range(n):
    rng = random.Random(k)
    code = program(rng)
    segs = [bytes(rng.randrange(256) for _ in range(rng.randrange(1, 12))) for _ in range(2)]
    if same(code, rng.randrange(0, 7), rng.randrange(0, 9), segs, 'program %d' % k):
        good += 1
    else:
        bad += 1
if n >= 3000 and (good < n * 0.8 or bad < n * 0.02):
    sys.exit('FAIL: %d programs ran and %d ended in an error: not what was meant' % (good, bad))
if n >= 3000 and not ran >= set(VALID):
    sys.exit('FAIL: instructions in no program: %s' % sorted(set(VALID) - ran))
if len(sys.argv) > 3:
    inc = open(os.path.join(HERE, '..', '..', 'pas', 'plugin', 'v8zpaql.inc')).read()
    part = inc[inc.index('  PJALS8_ZPAQL: AnsiString ='):]
    part = part[:part.index(';\n')]
    cfg = '\n'.join(m.replace("''", "'") for m in re.findall(r"^\s+'(.*)'#10", part, re.M)) + '\n'
    seg = open(sys.argv[2], 'rb').read()
    ph, pm, code = zpaqlvm.parse_config(cfg, [20, 20, int(sys.argv[3])])
    if not same(code, ph, pm, [seg], sys.argv[2]):
        sys.exit('FAIL: the decoder ended in an error')
    print('pjals8 on %s: the same state' % os.path.basename(sys.argv[2]))
print('zpaqlvm.c = zpaqlvm.py: %d programs, %d of them ending in an error, 0 failures' % (good + bad, bad))
