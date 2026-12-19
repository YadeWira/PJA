#!/usr/bin/env python3
"""Builds the ZPAQL decoder the zpaq-std plugin carries (pas/plugin/).

    gen_pjadec.py [--check]

1. pas/plugin/zpaql/consts.zl from the Pascal sources: the model's
   constants, the size of every table of the full model (TCoefModel.Init's
   NewBits calls, the fast model's left out) and its mixers (their Init
   calls), the zigzag order, BASIS, K_BUCKET_OF, the partition networks of
   Split16 and Split8, the bucket tables, and squash's upper half (the
   same formula as pjamodel.InitTables; it agrees with it on all 4096
   values, the nearest one 0.00017 away from a rounding tie).
2. pjadec.zl, consts.zl, model.zl and huff.zl compiled with zpaqlc into
   pas/plugin/pjazpaql.inc: the config as a Pascal string, and the words
   of H the decoder takes besides what each file needs (for the plugin's
   query and detection).
4. pjadec.zl, consts.zl, model.zl, huff.zl and pjax.zl, the pjax codec's
   decoder (stream versions 5 and 6, Huffman only), into
   pas/plugin/pjaxzpaql.inc. Every program is compiled with its PJAX
   constant: 1 for this one, 0 for the frozen pja and pjals, whose
   programs the branches on it leave as they were.
6. pjadec.zl, consts.zl, model.zl, jls.zl and jlsx.zl, the pjalsx codec's
   decoder (JPEG-LS with subsampled components), into
   pas/plugin/pjalsxzpaql.inc, compiled with PJALSX = 1.
5. pjadec.zl, consts.zl, model.zl, jls.zl and ljpeg.zl, the pjall codec's
   decoder (lossless JPEG, stream version 5), into pas/plugin/pjallzpaql.inc,
   compiled with PJALL = 1 (0 for the others).
3. pjadec.zl, consts.zl, model.zl and jls.zl, the JPEG-LS decoder of the
   pjals codec, into pas/plugin/pjalszpaql.inc, with the words of its
   models (jls.zl's constants checked against pjamodel.pas and
   pjajls.pas). The compiler leaves out what a decoder does not reach.
7. The z codecs' decoders (pjaz, pjalsz, pjaxz, pjallz, pjalsxz) into
   pas/plugin/lzzpaql.inc: each is the decoder of its codec without the z,
   with lz.zl in front (the segments of a block come as zpaq's level 1
   LZ77, matches reaching back into the segments before), compiled with
   zpaqlc's opt. Their H is their codec's to the word (checked here), so
   that codec's query gives their $3; their M is 2^$1 bytes, $1 the
   window's bits.
8. The version 7 codecs' decoders (pja7, pjax7 and their z, pja7z and
   pjax7z) into pas/plugin/v7zpaql.inc: pja's and pjax's with model7.zl
   (stream version 7's coefficients, pjav7c_loop.h) and PJA7 = 1, compiled
   with zpaqlc's opt=2 (frames overlaid); their H: their static words, and
   two version 7 models (MODEL7_WORDS, from TCoefModel.InitV7) a band.

With --check nothing is written: it fails if any of the files is not what
the sources make now (the suite runs this)."""
import math, os, re, sys

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
PAS = os.path.join(REPO, 'pas')
ZL = os.path.join(PAS, 'plugin', 'zpaql')
sys.path.insert(0, HERE)
import zpaqlc

PH = '$3'               # H: what the plugin's query says this block needs
NAME = 'pja5'
LS_NAME = 'pjals5'
X_NAME = 'pjax6'
LL_NAME = 'pjall5'
LSX_NAME = 'pjalsx5'
BASE7 = ('pjadec.zl', 'consts.zl', 'model.zl', 'model7.zl')
# the version 7 codecs: name, PCOMP name, sources, PJAX; each plain and z
V7_CODECS = (('PJA7', 'pja7', BASE7 + ('huff.zl',), 0),
             ('PJAX7', 'pjax7', BASE7 + ('huff.zl', 'pjax.zl'), 1))
# the z codecs: name, PCOMP name, their codec's sources and PJAX, PJALL, PJALSX
BASE = ('pjadec.zl', 'consts.zl', 'model.zl')
Z_CODECS = (('PJAZ', 'pjaz5', BASE + ('huff.zl',), (0, 0, 0)),
            ('PJALSZ', 'pjalsz5', BASE + ('jls.zl',), (0, 0, 0)),
            ('PJAXZ', 'pjaxz6', BASE + ('huff.zl', 'pjax.zl'), (1, 0, 0)),
            ('PJALLZ', 'pjallz5', BASE + ('jls.zl', 'ljpeg.zl'), (0, 1, 0)),
            ('PJALSXZ', 'pjalsxz5', BASE + ('jls.zl', 'jlsx.zl'), (0, 0, 1)))
# the o codecs (0.7.0): pjals, pjall and pjalsx, and their z, the same
# programs compiled with opt=2 (about half the bytes): name, PCOMP name, sources,
# PJAX, PJALL, PJALSX; each plain and z
O_CODECS = (('PJALSO', 'pjalso5', BASE + ('jls.zl',), (0, 0, 0)),
            ('PJALLO', 'pjallo5', BASE + ('jls.zl', 'ljpeg.zl'), (0, 1, 0)),
            ('PJALSXO', 'pjalsxo5', BASE + ('jls.zl', 'jlsx.zl'), (0, 0, 1)))


def pascal_consts(src):
    """NAME = <integer expression>; from const sections, in order."""
    out = {}
    for m in re.finditer(r'^\s+([A-Z][A-Z0-9_]*)\s*=\s*([^;{]+);', src, re.M):
        name, expr = m.group(1), m.group(2).strip()
        try:
            out[name] = int(eval(expr.replace(' shl ', ' << ').replace(' div ', ' // '), {}, dict(out)))
        except Exception:
            pass
    return out


def make_consts():
    model = open(os.path.join(PAS, 'pjamodel.pas')).read()
    jpeg = open(os.path.join(PAS, 'pjajpeg.pas')).read()
    k = pascal_consts(model)
    names = ['NZ_BUCKETS', 'REM_BUCKETS', 'MAG_BUCKETS', 'K_BUCKETS', 'RATIO_BUCKETS', 'MAX_EXP_AC',
             'MAX_EXP_DC', 'ACT_BUCKETS', 'NO_NEIGHBOUR', 'PRED_BUCKETS', 'NO_PRED', 'EDGE_POS',
             'COUNTER_LIMIT', 'MAX_WEIGHT', 'O2_BITS', 'BAND_BLOCKS', 'MAX_BANDS']
    for n in names:
        if n not in k:
            raise SystemExit('gen_pjadec: %s not found in pjamodel.pas' % n)
    i = model.index('procedure TCoefModel.Init(isFast, isChroma: Boolean);')
    body = model[i:model.index('\nend;', i)]
    fast_from = body.index('if fast then begin')
    fast_to = body.index('Exit;', fast_from)
    full = body[:fast_from] + body[fast_to:]
    tables = []
    for m in re.finditer(r'NewBits\((\w+),\s*([^;]+)\);', full):
        tables.append((m.group(1).upper(), int(eval(m.group(2).replace(' div ', ' // '), {}, dict(k)))))
    mixers = []
    for m in re.finditer(r'(mx\w+)\.Init\(([^,]+),\s*([^)]+)\);', full):
        mixers.append((m.group(1)[2:].upper(), int(eval(m.group(2), {}, dict(k))), int(eval(m.group(3), {}, dict(k)))))

    def pairs(name):
        a = model.index('procedure %s(var e: TEstimates);' % name)
        b = model.index('end;', a)
        return [(int(x), int(y)) for x, y in re.findall(r'CompareSwap\(e\[(\d+)\], e\[(\d+)\]\)', model[a:b])]

    def int_list(src, start):
        a = src.index(start) + len(start)
        return [int(x) for x in re.findall(r'-?\d+', src[a:src.index(');', a)])]

    qa = jpeg.index('QE_TABLE: array[0..113] of LongInt = (')
    qe = [int(x, 16) for x in re.findall(r'\$([0-9a-fA-F]+)', jpeg[qa:jpeg.index(');', qa)])]
    assert len(qe) == 114
    basis = int_list(model, 'BASIS: array[0..7, 0..7] of Integer = (')
    kbucket = int_list(model, 'K_BUCKET_OF: array[0..63] of Byte = (')
    zigzag = int_list(jpeg, 'ZIGZAG: array[0..63] of Byte = (')
    assert len(basis) == 64 and len(kbucket) == 64 and len(zigzag) == 64

    def nzb(n):   # pjamodel.NzBucketOf
        return n if n <= 4 else 5 if n <= 6 else 6 if n <= 8 else 7 if n <= 12 else 8 if n <= 18 else 9 if n <= 27 else 10

    def remb(n):  # pjamodel.RemBucketOf
        return n - 1 if 1 <= n <= 4 else 4 if n <= 6 and n >= 5 else 5 if 7 <= n <= 9 else 6 if 10 <= n <= 14 else 7 if 15 <= n <= 22 else 8

    sq = [min(4095, max(1, round(4096 / (1 + math.exp(-(i - 2048) / 256))))) for i in range(4096)]
    assert sq[2048] == 2048 and sq[0] == 1 and all(sq[i] + sq[4096 - i] == 4096 for i in range(1, 4096))
    deltas = [sq[2048 + i + 1] - sq[2048 + i] for i in range(2047)]
    assert max(deltas) <= 7
    sqpack = []
    for a in range(0, 2047, 10):
        w = 0
        for j, d in enumerate(deltas[a:a + 10]):
            w |= d << (3 * j)
        sqpack.append(w)

    def tab(name, vals):
        return '%s = table([%s])\n' % (name, ', '.join(str(v & 0xFFFFFFFF) for v in vals))

    out = ['"""Generated by tools/zpaql/gen_pjadec.py from pas/pjamodel.pas and pas/pjajpeg.pas: do not edit."""\n']
    for n in names:
        out.append('%s = %d\n' % (n, k[n]))
    out.append('# the full model in H: its mixers\' addresses, then its tables\n')
    for idx, (n, _, _) in enumerate(mixers):
        out.append('MX_%s = %d\n' % (n, idx))
    off = len(mixers)
    for n, size in tables:
        out.append('T_%s = %d\n' % (n, off))
        off += size
    out.append('MODEL_WORDS = %d\n' % off)
    mixer_words = sum(12 + sets * 8 for _, _, sets in mixers)
    out.append('MIXER_WORDS = %d\n' % mixer_words)
    out.append(tab('zigzag', zigzag) + tab('basis', basis) + tab('kbucket', kbucket))
    out.append(tab('nzbucket', [nzb(n) for n in range(64)]) + tab('rembucket', [remb(n) for n in range(64)]))
    out.append(tab('split16', [a * 16 + b for a, b in pairs('Split16')]))
    out.append(tab('split8', [a * 16 + b for a, b in pairs('Split8')]))
    out.append(tab('qetable', qe))
    out.append('SQPACK_WORDS = %d\n' % len(sqpack))
    out.append(tab('sqpack', sqpack))
    out.append('\ndef newmodel():\n    m = alloc(MODEL_WORDS)\n')
    for n, inputs, sets in mixers:
        out.append('    H[m + MX_%s] = mxnew(%d, %d)\n' % (n, inputs, sets))
    out.append('    return m\n')
    return ''.join(out), off + mixer_words


def make_consts7():
    """version 7's model in H (model7.zl): the tables TCoefModel.InitV7 makes
    (their NB calls, without the V7_ALIGN counters each has more for a cache
    line), then its mixers' weights (sets x 8: version 7's mixer keeps no
    other state), mxNz as Init left it; MX7_INFO: each mixer's offset,
    inputs (the constant one included) and sets, for newmodel7"""
    model = open(os.path.join(PAS, 'pjamodel.pas')).read()
    k = pascal_consts(model)
    i = model.index('procedure TCoefModel.InitV7(isChroma: Boolean);')
    body = model[i:model.index('\nend;', model.index('begin\n  Init(False, isChroma);', i))]
    tables = [(n.upper(), int(eval(e.replace(' div ', ' // '), {}, dict(k))))
              for n, e in re.findall(r'NB\((\w+),\s*([^;]+?)\);', body)]
    j = model.index('procedure TCoefModel.Init(isFast, isChroma: Boolean);')
    init = model[j:model.index('\nend;', j)]
    mixers = {}
    for src in (init, body):
        for n, a, b in re.findall(r'(mx\w+)\.Init\(([^,]+),\s*([^)]+)\);', src):
            mixers[n[2:].upper()] = (int(eval(a, {}, dict(k))), int(eval(b, {}, dict(k))))
    out = ['# version 7: generated by tools/zpaql/gen_pjadec.py from TCoefModel.InitV7\n']
    off = 0
    for n, size in tables:
        out.append('T7_%s = %d\n' % (n, off))
        off += size
    info = []
    for n in ('NZ', 'ZERO', 'EXPO', 'EZERO', 'EEXPO', 'DCZERO', 'DCEXPO', 'ECNT'):
        inputs, sets = mixers[n]
        out.append('MX7_%s = %d\n' % (n, off))
        info += [off, inputs, sets]
        off += sets * 8
    out.append('MODEL7_WORDS = %d\n' % off)
    out.append('MX7_COUNT = %d\n' % (len(info) // 3))
    out.append('mx7info = table([%s])\n' % ', '.join(map(str, info)))
    return ''.join(out), off


def make_j2k_consts():
    """stream version 8's model tables (pas/pjaj2km_tab.h, what pjaj2kmc.c
    uses) packed for j2kmodel.zl: J2KM_ST's upper half as its first
    differences in unary (st[i] = -st[4095 - i]), J2KM_SQ's upper half as
    the zigzag of its second differences in unary (sq[3072 - x] = 65536 -
    sq[3072 + x], sq[0] = 1), bits LSB first; J2KM_RC is pjadec.zl's
    RECIP (checked here)"""
    src = open(os.path.join(PAS, 'pjaj2km_tab.h')).read()

    def arr(name):
        a = src.index(name)
        a = src.index('{', a) + 1
        return [int(v) for v in re.findall(r'-?\d+', src[a:src.index('};', a)])]
    st, sq, rc = arr('J2KM_ST[4096]'), arr('J2KM_SQ[6144]'), arr('J2KM_RC[256]')
    assert len(st) == 4096 and len(sq) == 6144 and len(rc) == 256
    if any(st[i] != -st[4095 - i] for i in range(4096)) or st[2048] != 0:
        raise SystemExit('gen_pjadec: J2KM_ST is not antisymmetric')
    if sq[0] != 1 or sq[3072] != 32768 or any(sq[3072 + x] + sq[3072 - x] != 65536 for x in range(1, 3072)):
        raise SystemExit('gen_pjadec: J2KM_SQ is not symmetric')
    if any(rc[n] != (262144 + 2 * n + 3) // (2 * (2 * n + 3)) for n in range(256)):
        raise SystemExit('gen_pjadec: J2KM_RC is not RECIP')

    def pack(codes):
        bits = []
        for c in codes:
            bits += [1] * c + [0]
        words = []
        for a in range(0, len(bits), 32):
            words.append(sum(b << k for k, b in enumerate(bits[a:a + 32])))
        return words
    d1 = [st[i + 1] - st[i] for i in range(2048, 4095)]
    assert min(d1) >= 0
    u = sq[3072:]
    e1 = [u[i + 1] - u[i] for i in range(3071)]
    assert e1[0] == 64
    e2 = [e1[i + 1] - e1[i] for i in range(3070)]
    zz = [2 * v if v >= 0 else -2 * v - 1 for v in e2]
    return ('KSTPACK = table([%s])\nKSQPACK = table([%s])\n' %
            (', '.join(map(str, pack(d1))), ', '.join(map(str, pack(zz)))))


# the JPEG 2000 codec's name: PROVISIONAL until the owner approves it (as
# pjazsj2k.pas's PJK_NAME); the PCOMP is named after it, with the stream's
# version
J2K_NAME = 'pja2k'


def j2k_pk():
    """pjaj2kmc.c's PK (each context's values for one kind of event),
    checked against j2kmodel.zl's KPK"""
    src = open(os.path.join(PAS, 'pjaj2kmc.c')).read()
    a = src.index('enum {\n  R_SD')
    enum = dict((k, int(v)) for k, v in re.findall(r'(R_\w+) = (\d+)', src[a:src.index('};', a)]))
    a = src.index('static const int64_t PK[NC] = {')
    body = src[a:src.index('};', a)]
    pk = []
    for e in re.findall(r'/\* \d \*/ ([^,\n]+)', body):
        e = e.replace('(int64_t)', '')
        pk.append(int(eval(e, {}, enum)))
    zl = open(os.path.join(ZL, 'j2kmodel.zl')).read()
    kpk = [int(v) for v in re.search(r'KPK = table\(\[([^\]]*)\]\)', zl).group(1).split(',')]
    if len(pk) != 8 or pk != kpk:
        raise SystemExit('gen_pjadec: j2kmodel.zl\'s KPK is not pjaj2kmc.c\'s PK: %s %s' % (pk, kpk))
    return pk


J2K_FILES = ('pjadec.zl', 'consts.zl', 'model.zl', 'j2kmodel.zl', 'j2kt1.zl', 'j2kcs.zl', 'j2k.zl')


def j2k_source():
    """the JPEG 2000 codecs' decoder (stream version 8, modes 0 and 1)"""
    consts, _ = make_consts()
    return ('PJAX = 0\nPJALL = 0\nPJALSX = 0\nPJA7 = 0\nSVER = 8\n' +
            ''.join(open(os.path.join(ZL, f)).read() + '\n' if f != 'consts.zl' else consts + '\n' for f in J2K_FILES) +
            make_j2k_consts())


def zl_consts(src):
    """NAME = <integer> at the top level of a .zl source"""
    return {m.group(1): int(m.group(2)) for m in re.finditer(r'^([A-Z][A-Z0-9_]*) = (-?\d+)\s*(?:#.*)?$', src, re.M)}


def jls_words(jls):
    """the words of H pjals takes besides each file's own: the symbols
    model, and each band of the samples model (jls.zl's allocs)"""
    model = pascal_consts(open(os.path.join(PAS, 'pjamodel.pas')).read())
    jlsp = open(os.path.join(PAS, 'pjajls.pas')).read()
    k = zl_consts(jls)
    for n in ('JLS_CTX', 'JLS_ACT', 'JLS_NB', 'JLS_FIRST', 'JLS_MAX_EXP', 'JLS_BAND_SAMPLES',
              'SYM_K', 'SYM_CTX', 'SYM_NB', 'SYM_X', 'SYM_E', 'SYM_ACT', 'SYM_TEX'):
        if k.get(n) != model.get(n):
            raise SystemExit('gen_pjadec: jls.zl has %s = %s, pjamodel.pas %s' % (n, k.get(n), model.get(n)))
    if k.get('MAX_K') != pascal_consts(jlsp).get('MAX_K'):
        raise SystemExit('gen_pjadec: jls.zl\'s MAX_K is not pjajls.pas\'s')
    a = jlsp.index('RUN_J: array[0..31] of Integer = (') + len('RUN_J: array[0..31] of Integer = (')
    runj = re.search(r'RUN_J = table\(\[([^\]]*)\]\)', jls).group(1)
    if [int(x) for x in re.findall(r'\d+', jlsp[a:jlsp.index(');', a)])] != [int(x) for x in runj.split(',')]:
        raise SystemExit('gen_pjadec: jls.zl\'s RUN_J is not pjajls.pas\'s')
    K, CTX, NB, X, E, ACT, TEX = (k['SYM_' + n] for n in ('K', 'CTX', 'NB', 'X', 'E', 'ACT', 'TEX'))
    sym = (3 * K * E + CTX * E + 3 * NB * E + X * K * E + 16 * K * E + ACT * K * E + TEX * E +
           (E + 1) * 16 * K + (E + 1) * 16 * E + 3 * 15 * (E + 1) * 3 + 2 * 32 * 8 + 32 * 80 +
           12 + 3 * K * E * 8 + 2 * TEX)
    C, A, N, F, M = (k['JLS_' + n] for n in ('CTX', 'ACT', 'NB', 'FIRST', 'MAX_EXP'))
    band = (2 * C * 4 + 2 * A + 2 * C + 2 * N * 4 + F * A + 2 * A * M + 2 * C * M + 2 * N * M + F * M +
            (M + 1) * A + (M + 1) * M + 2 * A * 9 + 12 + 2 * A * 8 + 12 + 2 * M * 8)
    return sym, band


def chunked(cfg):
    lines = [l.strip() for l in cfg.split('\n') if l.strip()]
    chunks, cur = [], ''
    for l in lines:
        if len(cur) + len(l) + 1 > 200:
            chunks.append(cur); cur = l
        else:
            cur = cur + ' ' + l if cur else l
    if cur:
        chunks.append(cur)
    return ' +\n'.join("    '" + ch.replace("'", "''") + "'#10" for ch in chunks) + ';'


def build(check):
    consts, model_words = make_consts()
    cpath = os.path.join(ZL, 'consts.zl')

    consts7, model7_words = make_consts7()

    def source(files, pjax=0, pjall=0, pjalsx=0, pja7=0):
        # PJAX, PJALL, PJALSX, PJA7: the constants the shared sources test for
        # what pjax, pjall, pjalsx or the version 7 codecs have and the frozen
        # programs have not (zpaqlc compiles only the branch taken); SVER, the
        # stream version the decoder reads; NOARITH, 0 here: 1 leaves the
        # arithmetic coder out (huff.zl), for a program outside PJA (PPA's JNG)
        return ('PJAX = %d\nPJALL = %d\nPJALSX = %d\nPJA7 = %d\nSVER = %d\nNOARITH = 0\n' % (pjax, pjall, pjalsx, pja7, 7 if pja7 else 5) +
                ''.join(open(os.path.join(ZL, f)).read() + '\n' if f != 'consts.zl' else consts + '\n'
                        for f in files) + (consts7 if pja7 else ''))

    cfg, size, c = zpaqlc.compile_source(source(('pjadec.zl', 'consts.zl', 'model.zl', 'huff.zl')), NAME, PH, '$1+1')
    inc = ['{ Generated by tools/zpaql/gen_pjadec.py from pas/plugin/zpaql/*.zl: do not edit.',
           '  %d bytes of PCOMP. }' % size,
           'const',
           '  { the words of H the decoder takes for its variables and tables; and',
           '    for each band, two models with their mixers. Its config sizes H with',
           '    $3, which the plugin\'s query gives for each block }',
           '  ZPAQL_STATIC_WORDS = %d;' % c.hwords,
           '  ZPAQL_MODEL_WORDS = %d;' % model_words,
           '  PJA_ZPAQL: AnsiString =', chunked(cfg)]
    inc = '\n'.join(inc) + '\n'
    ipath = os.path.join(PAS, 'plugin', 'pjazpaql.inc')

    jsrc = source(('pjadec.zl', 'consts.zl', 'model.zl', 'jls.zl'))
    sym, band = jls_words(open(os.path.join(ZL, 'jls.zl')).read())
    lcfg, lsize, lc = zpaqlc.compile_source(jsrc, LS_NAME, PH, '$1+1')
    linc = ['{ Generated by tools/zpaql/gen_pjadec.py from pas/plugin/zpaql/*.zl: do not edit.',
            '  %d bytes of PCOMP. }' % lsize,
            'const',
            '  { the words of H the JPEG-LS decoder takes for its variables and',
            '    tables, for the symbols model, and for each band of the samples',
            '    model besides its rows of residuals (pjazpaqlargs.ZpaqlJlsWords) }',
            '  ZPAQL_LS_STATIC_WORDS = %d;' % lc.hwords,
            '  ZPAQL_LS_SYM_WORDS = %d;' % sym,
            '  ZPAQL_LS_BAND_WORDS = %d;' % band,
            '  PJALS_ZPAQL: AnsiString =', chunked(lcfg)]
    linc = '\n'.join(linc) + '\n'
    lpath = os.path.join(PAS, 'plugin', 'pjalszpaql.inc')

    xcfg, xsize, xc = zpaqlc.compile_source(source(('pjadec.zl', 'consts.zl', 'model.zl', 'huff.zl', 'pjax.zl'), 1),
                                            X_NAME, PH, '$1+1')
    xinc = ['{ Generated by tools/zpaql/gen_pjadec.py from pas/plugin/zpaql/*.zl: do not edit.',
            '  %d bytes of PCOMP. }' % xsize,
            'const',
            '  { the words of H the pjax decoder takes for its variables and tables;',
            '    each JPEG it decodes takes what pja\'s would besides',
            '    (pjazpaqlargs.ZpaqlPjaxWords) }',
            '  ZPAQL_X_STATIC_WORDS = %d;' % xc.hwords,
            '  PJAX_ZPAQL: AnsiString =', chunked(xcfg)]
    xinc = '\n'.join(xinc) + '\n'
    xpath = os.path.join(PAS, 'plugin', 'pjaxzpaql.inc')

    llcfg, llsize, llc = zpaqlc.compile_source(source(('pjadec.zl', 'consts.zl', 'model.zl', 'jls.zl', 'ljpeg.zl'), 0, 1),
                                               LL_NAME, PH, '$1+1')
    llinc = ['{ Generated by tools/zpaql/gen_pjadec.py from pas/plugin/zpaql/*.zl: do not edit.',
             '  %d bytes of PCOMP. }' % llsize,
             'const',
             '  { the words of H the pjall decoder takes for its variables and tables;',
             '    each band of its samples model takes ZPAQL_LS_BAND_WORDS besides',
             '    its rows of residuals (pjazpaqlargs.ZpaqlLjpegWords) }',
             '  ZPAQL_LL_STATIC_WORDS = %d;' % llc.hwords,
             '  PJALL_ZPAQL: AnsiString =', chunked(llcfg)]
    llinc = '\n'.join(llinc) + '\n'
    llpath = os.path.join(PAS, 'plugin', 'pjallzpaql.inc')

    sxcfg, sxsize, sxc = zpaqlc.compile_source(source(('pjadec.zl', 'consts.zl', 'model.zl', 'jls.zl', 'jlsx.zl'), 0, 0, 1),
                                               LSX_NAME, PH, '$1+1')
    sxinc = ['{ Generated by tools/zpaql/gen_pjadec.py from pas/plugin/zpaql/*.zl: do not edit.',
             '  %d bytes of PCOMP. }' % sxsize,
             'const',
             '  { the words of H the pjalsx decoder takes for its variables and tables;',
             '    besides, what pjals\'s takes for a file (pjazpaqlargs.ZpaqlJlsxWords) }',
             '  ZPAQL_LSX_STATIC_WORDS = %d;' % sxc.hwords,
             '  PJALSX_ZPAQL: AnsiString =', chunked(sxcfg)]
    sxinc = '\n'.join(sxinc) + '\n'
    sxpath = os.path.join(PAS, 'plugin', 'pjalsxzpaql.inc')

    zinc = ['{ Generated by tools/zpaql/gen_pjadec.py from pas/plugin/zpaql/*.zl: do not edit.',
            '  The z codecs\' decoders: their codec\'s with lz.zl in front, compiled with',
            '  zpaqlc\'s opt. Their H is their codec\'s ($3 from its query), their M',
            '  2^$1 bytes ($1: the LZ77 window\'s bits). }',
            'const']
    zsizes = []
    for cname, pname, files, flags in Z_CODECS:
        _, _, bc = zpaqlc.compile_source(source(files, *flags), pname, PH, '$1+1')
        zcfg, zsize, zc = zpaqlc.compile_source(source(files + ('lz.zl',), *flags), pname, PH, '$1', opt=True)
        if zc.hwords != bc.hwords:
            raise SystemExit('gen_pjadec: %s takes %d words of H, its codec %d' % (pname, zc.hwords, bc.hwords))
        zsizes.append(zsize)
        zinc += ['  { %d bytes of PCOMP }' % zsize, '  %s_ZPAQL: AnsiString =' % cname, chunked(zcfg)]
    zinc = '\n'.join(zinc) + '\n'
    zpath = os.path.join(PAS, 'plugin', 'lzzpaql.inc')

    v7inc = ['{ Generated by tools/zpaql/gen_pjadec.py from pas/plugin/zpaql/*.zl: do not edit.',
             '  The version 7 codecs\' decoders (zpaqlc opt=2). pja7 and pjax7: config',
             '  comp 0 0 $3 $1+1 0; their z: comp 0 0 $3 $1 0, $1 the LZ77 window\'s bits. }',
             'const',
             '  { a version 7 model\'s words of H (two a band, as version 5\'s) }',
             '  ZPAQL7_MODEL_WORDS = %d;' % model7_words]
    v7sizes = []
    v7words = {}
    for cname, pname, files, pjax in V7_CODECS:
        hw = None
        for z in (0, 1):
            f = files + (('lz.zl',) if z else ())
            cfg7, size7, c7 = zpaqlc.compile_source(source(f, pjax, 0, 0, 1), pname + ('z' if z else ''), PH,
                                                    '$1' if z else '$1+1', opt=2)
            if hw is None:
                hw = c7.hwords
                v7words[pname] = hw
                v7inc.append('  ZPAQL7_%sSTATIC_WORDS = %d;' % ('X_' if pjax else '', hw))
            elif c7.hwords != hw:
                raise SystemExit('gen_pjadec: %sz takes %d words of H, %s %d' % (pname, c7.hwords, pname, hw))
            v7sizes.append(size7)
            v7inc += ['  { %d bytes of PCOMP }' % size7, '  %s%s_ZPAQL: AnsiString =' % (cname, 'Z' if z else ''), chunked(cfg7)]
    v7inc = '\n'.join(v7inc) + '\n'
    v7path = os.path.join(PAS, 'plugin', 'v7zpaql.inc')

    # the o codecs: H to the word their codec's (checked here), so the
    # codec's query sizes their blocks too
    base_words = {'pjalso5': lc.hwords, 'pjallo5': llc.hwords, 'pjalsxo5': sxc.hwords}
    oinc = ['{ Generated by tools/zpaql/gen_pjadec.py from pas/plugin/zpaql/*.zl: do not edit.',
            '  The o codecs\' decoders: pjals\'s, pjall\'s and pjalsx\'s, and their z',
            '  (with lz.zl in front), compiled with zpaqlc\'s opt=2. Their H is their',
            '  codec\'s ($3 from its query); config comp 0 0 $3 $1+1 0, the z ones',
            '  comp 0 0 $3 $1 0, $1 the LZ77 window\'s bits. }',
            'const']
    osizes = []
    for cname, pname, files, flags in O_CODECS:
        for z in (0, 1):
            f = files + (('lz.zl',) if z else ())
            ocfg, osize, oc = zpaqlc.compile_source(source(f, *flags), pname.replace('o5', 'zo5') if z else pname, PH,
                                                    '$1' if z else '$1+1', opt=2)
            if oc.hwords != base_words[pname]:
                raise SystemExit('gen_pjadec: %s%s takes %d words of H, its codec %d' %
                                 (pname, ' (z)' if z else '', oc.hwords, base_words[pname]))
            osizes.append(osize)
            oinc += ['  { %d bytes of PCOMP }' % osize,
                     '  %s_ZPAQL: AnsiString =' % (cname.replace('O', 'ZO') if z else cname), chunked(ocfg)]
    oinc = '\n'.join(oinc) + '\n'
    opath = os.path.join(PAS, 'plugin', 'ozpaql.inc')

    # the 8 codecs (0.8.0): the version 7 codecs' and the o codecs' programs
    # compiled with zpaqlc's opt=3; H to the word their codec's (checked)
    v8inc = ['{ Generated by tools/zpaql/gen_pjadec.py from pas/plugin/zpaql/*.zl: do not edit.',
             '  The 8 codecs\' decoders: pja7\'s, pjax7\'s, pjals\', pjall\'s and pjalsx\'s,',
             '  and their z, compiled with zpaqlc\'s opt=3. Each has its codec\'s config',
             '  and H ($3 from its query). }',
             'const']
    v8sizes = []
    v8 = [(cname, pname, files, (pjax, 0, 0, 1), v7words[pname]) for cname, pname, files, pjax in V7_CODECS] + \
         [(cname[:-1], pname, files, flags, base_words[pname]) for cname, pname, files, flags in O_CODECS]
    for cname, pname, files, flags, words in v8:
        for z in (0, 1):
            f = files + (('lz.zl',) if z else ())
            cfg8, size8, c8 = zpaqlc.compile_source(source(f, *flags), pname.replace('o5', '') + ('z' if z else '') + '8',
                                                    PH, '$1' if z else '$1+1', opt=3)
            if c8.hwords != words:
                raise SystemExit('gen_pjadec: %s%s 8 takes %d words of H, its codec %d' %
                                 (pname, 'z' if z else '', c8.hwords, words))
            v8sizes.append(size8)
            v8inc += ['  { %d bytes of PCOMP }' % size8,
                      '  %s%s8_ZPAQL: AnsiString =' % (cname, 'Z' if z else ''), chunked(cfg8)]
    v8inc = '\n'.join(v8inc) + '\n'
    v8path = os.path.join(PAS, 'plugin', 'v8zpaql.inc')

    # the JPEG 2000 codec (0.9.6): stream version 8, modes 0 and 1, opt=3
    jcfg, jsize, jc = zpaqlc.compile_source(j2k_source(), J2K_NAME + '8', PH, '$4', opt=3)
    jinc = ['{ Generated by tools/zpaql/gen_pjadec.py from pas/plugin/zpaql/*.zl: do not edit.',
            '  The JPEG 2000 codec\'s decoder (stream version 8, modes 0 and 1:',
            '  j2k.zl, j2kcs.zl, j2kmodel.zl, j2kt1.zl), compiled with zpaqlc\'s opt=3,',
            '  %d bytes of PCOMP. Its config is comp 0 0 $3 $4 0: H 2^$3 words and' % jsize,
            '  M 2^$4 bytes, both from the codec\'s query (pjazsj2k.PjkArgs). }',
            'const',
            '  { the words of H the decoder takes for its variables and tables }',
            '  J2K_ZPAQL_STATIC_WORDS = %d;' % jc.hwords,
            '  { the model\'s eight tables: each one\'s counters at most (pjaj2kmc.c\'s',
            '    RANGE; a table holds min(RANGE, 2^hb), two words a counter) }',
            '  J2K_ZPAQL_RANGES: array[0..7] of Int64 = (%s);' % ', '.join(str(5 * v) for v in j2k_pk()),
            '  PJK_ZPAQL: AnsiString =', chunked(jcfg)]
    jinc = '\n'.join(jinc) + '\n'
    jpath = os.path.join(PAS, 'plugin', 'j2kzpaql.inc')

    outs = ((cpath, consts), (ipath, inc), (lpath, linc), (xpath, xinc), (llpath, llinc), (sxpath, sxinc), (zpath, zinc),
            (v7path, v7inc), (opath, oinc), (v8path, v8inc), (jpath, jinc))
    if check:
        stale = [p for p, t in outs if not os.path.exists(p) or open(p).read() != t]
        if stale:
            print('gen_pjadec: not up to date: ' + ', '.join(os.path.relpath(p, REPO) for p in stale))
            sys.exit(1)
        print('ZPAQL decoders up to date: %d, %d, %d, %d and %d bytes of PCOMP; the z ones %s; version 7 %s; o %s; 8 %s; '
              'JPEG 2000 %d' %
              (size, lsize, xsize, llsize, sxsize, ', '.join(map(str, zsizes)), ', '.join(map(str, v7sizes)),
               ', '.join(map(str, osizes)), ', '.join(map(str, v8sizes)), jsize))
        return
    for p, t in outs:
        open(p, 'w').write(t)
    print('%s: %d bytes of PCOMP, %d static words of H, %d words per model' % (os.path.relpath(ipath, REPO), size, c.hwords, model_words))
    print('%s: %d bytes of PCOMP, %d static words of H' % (os.path.relpath(lpath, REPO), lsize, lc.hwords))
    print('%s: %d bytes of PCOMP, %d static words of H' % (os.path.relpath(xpath, REPO), xsize, xc.hwords))
    print('%s: %d bytes of PCOMP, %d static words of H' % (os.path.relpath(llpath, REPO), llsize, llc.hwords))
    print('%s: %d bytes of PCOMP, %d static words of H' % (os.path.relpath(sxpath, REPO), sxsize, sxc.hwords))
    print('%s: %s bytes of PCOMP' % (os.path.relpath(zpath, REPO), ', '.join(map(str, zsizes))))
    print('%s: %s bytes of PCOMP (pja7, pja7z, pjax7, pjax7z)' % (os.path.relpath(v7path, REPO), ', '.join(map(str, v7sizes))))
    print('%s: %s bytes of PCOMP (pjalso, pjalszo, pjallo, pjallzo, pjalsxo, pjalsxzo)' %
          (os.path.relpath(opath, REPO), ', '.join(map(str, osizes))))
    print('%s: %s bytes of PCOMP (pja78, pja7z8, pjax78, pjax7z8, pjals8, pjalsz8, pjall8, pjallz8, pjalsx8, pjalsxz8)' %
          (os.path.relpath(v8path, REPO), ', '.join(map(str, v8sizes))))
    print('%s: %d bytes of PCOMP, %d static words of H' % (os.path.relpath(jpath, REPO), jsize, jc.hwords))


if __name__ == '__main__':
    build('--check' in sys.argv[1:])
