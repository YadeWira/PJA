#!/usr/bin/env python3
"""The zpaq-std plugin called from many short-lived threads, as zpaq-std
does: the process's memory must not grow with every thread that ends. The
models' tables live in threadvars, which nothing frees when a thread the
plugin did not start ends (18 MB a thread): the plugin parks them between
calls.

    check_plugin_threads.py <pja.so> <file> ...

Each file goes to every codec that takes it (detect), and each of the
plugin's calls is measured alone: detect, compress, query and decompress,
10 rounds of 4 new threads each. Exit code 1 where one grows by more than
32 MB from the 2nd round to the 10th, three times in a row, or a file does
not come back. Three times: the plugin keeps a set of tables for each call
that ran at the same time as others, 4 at most here (72 MB), and on a busy
machine they may first do so in a late round. That happens once; a leak
grows every time. Linux (/proc)."""
import ctypes as C, itertools, os, sys, threading

BOUND = C.CFUNCTYPE(C.c_size_t, C.c_size_t, C.c_int)
COMP = C.CFUNCTYPE(C.c_longlong, C.c_void_p, C.c_size_t, C.c_void_p, C.c_size_t, C.c_int)
QUERY = C.CFUNCTYPE(C.c_longlong, C.c_int, C.c_void_p, C.c_size_t)
DATA = C.CFUNCTYPE(C.c_void_p, C.c_int, C.POINTER(C.c_size_t))
ROUNDS, THREADS, LIMIT, TRIES = 10, 4, 32, 3


class Codec(C.Structure):
    _fields_ = [('abi', C.c_int), ('name', C.c_char_p), ('library', C.c_char_p), ('min_level', C.c_int),
                ('max_level', C.c_int), ('bound', BOUND), ('compress', COMP), ('decompress', COMP),
                ('query', QUERY), ('data', DATA)]


def rss_mb():
    with open('/proc/self/status') as f:
        for line in f:
            if line.startswith('VmRSS'):
                return int(line.split()[1]) / 1024
    raise SystemExit('no VmRSS in /proc/self/status')


if len(sys.argv) < 3:
    sys.exit(__doc__)
lib = C.CDLL(os.path.abspath(sys.argv[1]))
lib.zpaqstd_codecs_v1.restype = C.POINTER(Codec)
lib.zpaqstd_codecs_v1.argtypes = [C.c_int]
lib.zpaqstd_detect_v1.restype = C.c_int
lib.zpaqstd_detect_v1.argtypes = [C.c_char_p, C.c_char_p, C.c_size_t]
lib.zpaqstd_threads_v1.argtypes = [C.c_int]
lib.zpaqstd_threads_v1(1)
codecs = []
while True:
    p = lib.zpaqstd_codecs_v1(len(codecs))
    if not p:
        break
    codecs.append(p.contents)
fails = 0
count = itertools.count(1)


def rounds(what, call):
    """call() -> True where it did what it must; each on a thread of its own"""
    global fails
    bad, calls = [], 0

    def one():
        if not call():
            bad.append(1)

    for _ in range(TRIES):
        marks = []
        for _ in range(ROUNDS):
            ts = [threading.Thread(target=one) for _ in range(THREADS)]
            for t in ts:
                t.start()
            for t in ts:
                t.join()
            marks.append(rss_mb())
            calls += THREADS
        grew = marks[-1] - marks[1]
        if grew <= LIMIT:
            break
    if bad:
        fails += 1
        print('FAIL: %s: %d of %d calls' % (what, len(bad), calls))
    if grew > LIMIT:
        fails += 1
        print('FAIL: %s: the memory grew %d MB in %d rounds of %d new threads, and as much before' % (what, grew, ROUNDS - 2, THREADS))
    return grew


for path in sys.argv[2:]:
    d = open(path, 'rb').read()
    base = os.path.basename(path)
    took = 0
    for c in codecs:
        if lib.zpaqstd_detect_v1(c.name, d, len(d)) != 1:
            continue
        took += 1
        name = c.name.decode()
        lv = c.max_level
        cap = c.bound(len(d), lv)
        buf = C.create_string_buffer(cap)
        k = c.compress(d, len(d), buf, cap, lv)
        if k <= 0:
            fails += 1
            print('FAIL: %s, %s: compress gave %d' % (base, name, k))
            continue
        st = buf.raw[:k]

        def compress():
            b = C.create_string_buffer(cap)
            return c.compress(d, len(d), b, cap, lv) == k and b.raw[:k] == st

        def decompress():
            b = C.create_string_buffer(len(d))
            return c.decompress(st, len(st), b, len(d), lv) == len(d) and b.raw[:len(d)] == d

        def detect():
            # other bytes after the image each time: the plugin remembers
            # its verdict on the last files
            t = d + next(count).to_bytes(4, 'little')
            return lib.zpaqstd_detect_v1(c.name, t, len(t)) in (0, 1, 2)

        def query():
            return all(c.query(w, st, len(st)) is not None for w in range(8))

        g = [rounds('%s, %s: %s' % (base, name, w), f) for w, f in (
            ('detect', detect),
            ('compress', compress), ('query', query), ('decompress', decompress))]
        print('%s, %s: detect %+d, compress %+d, query %+d, decompress %+d MB' % ((base, name) + tuple(g)))
    if not took:
        fails += 1
        print('FAIL: %s: no codec takes it' % base)
print('the memory with %d new threads a call: %s' % (ROUNDS * THREADS, 'FAIL' if fails else 'flat'))
sys.exit(1 if fails else 0)
