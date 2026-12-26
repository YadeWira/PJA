#!/usr/bin/env python3
"""The zpaq-std plugin, or libpja, with little memory left: a call may fail,
with its error, but never end the host's process, hang or give wrong bytes,
and the next call, with memory again, works (pas/pjareserve.pas).

    check_low_memory.py <pja.so> <file> ...

Each file is compressed and decompressed (libpja: its filter too) with 1
and 4 threads, in a process of its own for each limit: RLIMIT_AS, or
RLIMIT_DATA, at what it has plus 0 to 12 MB, and two more for files with
several bands. The limited call is the first in the process, so its first
thread too; then the same call without the limit. With 0 to 60 KB the call
also comes from a thread of the host that was there before the limit and
had not used the library. And libpja gets a JPEG 2000 file of thousands of
small parts, which take many small blocks. A limit where the process
ends fails the test if it does so three times in a row: FreePascal's own
start of a thread has a gap that cannot be closed from here, which one run
in thousands may hit. Linux."""
import ctypes as C, os, resource, signal, sys, threading

COMP = C.CFUNCTYPE(C.c_longlong, C.c_void_p, C.c_size_t, C.c_void_p, C.c_size_t, C.c_int)
BOUND = C.CFUNCTYPE(C.c_size_t, C.c_size_t, C.c_int)
READ = C.CFUNCTYPE(C.c_ssize_t, C.c_void_p, C.c_void_p, C.c_size_t)
WRITE = C.CFUNCTYPE(C.c_int, C.c_void_p, C.c_void_p, C.c_size_t)


class Codec(C.Structure):
    _fields_ = [('abi', C.c_int), ('name', C.c_char_p), ('library', C.c_char_p), ('min_level', C.c_int),
                ('max_level', C.c_int), ('bound', BOUND), ('compress', COMP), ('decompress', COMP),
                ('query', C.c_void_p), ('data', C.c_void_p)]


if len(sys.argv) < 3:
    sys.exit(__doc__)
path = os.path.abspath(sys.argv[1])
FAILED, WRONG, AFTER = 3, 4, 5
UNLIMITED = resource.RLIM_INFINITY
AS, DATA = resource.RLIMIT_AS, resource.RLIMIT_DATA


def plugin(lib, threads):
    """op(name, input, room) -> a call that gives the output's bytes, or None on its error"""
    lib.zpaqstd_codecs_v1.restype = C.POINTER(Codec)
    lib.zpaqstd_threads_v1(threads)
    i = 0
    while lib.zpaqstd_codecs_v1(i).contents.name != b'pja7':
        i += 1
    c = lib.zpaqstd_codecs_v1(i).contents

    def op(what, data, room):
        buf = C.create_string_buffer(room)
        run = c.compress if what == 'compress' else c.decompress

        def call():
            k = run(data, len(data), buf, room, c.max_level)
            return lambda: None if k < 0 else buf.raw[:k]
        return call
    return op


def library(lib, threads):
    def op(what, data, room):
        if what.startswith('filter'):
            run = lib.pja_filter_encode if what == 'filter' else lib.pja_filter_decode
            buf = C.create_string_buffer(room)
            src = C.create_string_buffer(data, len(data))
            at = [0, 0]

            def read(_, p, n):
                n = min(n, len(data) - at[0])
                C.memmove(p, C.addressof(src) + at[0], n)
                at[0] += n
                return n

            def write(_, p, n):
                if at[1] + n > room:
                    return 1
                C.memmove(C.addressof(buf) + at[1], p, n)
                at[1] += n
                return 0
            r, w = READ(read), WRITE(write)

            def call():
                at[0] = at[1] = 0
                k = run(r, None, w, None, threads)
                return lambda: None if k else buf.raw[:at[1]]
            return call
        out, size = C.c_void_p(), C.c_size_t()

        def call():
            if what == 'compress':
                k = lib.pja_compress(data, C.c_size_t(len(data)), C.byref(out), C.byref(size), threads)
            else:
                k = lib.pja_decompress(data, C.c_size_t(len(data)), C.byref(out), C.byref(size), C.c_size_t(0), threads)

            def result():
                if k:
                    return None
                b = C.string_at(out, size.value)
                lib.pja_free(out)
                return b
            return result
        return call
    return op


def child(threads, what, data, room, want, limit=None, kb=0, out=None, apart=False):
    """the call in a new process, limited and then not: its exit code, or minus the signal"""
    pid = os.fork()
    if pid == 0:
        code = WRONG
        try:
            signal.alarm(60)
            lib = C.CDLL(path)
            op = (plugin if hasattr(lib, 'zpaqstd_codecs_v1') else library)(lib, threads)
            call = op(what, data, room)
            if limit is not None:
                with open('/proc/self/status') as f:
                    s = dict(x.split(':', 1) for x in f.read().splitlines())
                have = int(s['VmSize' if limit == AS else 'VmData'].split()[0]) * 1024
                if apart:
                    (ready, go, done), box = [threading.Lock() for _ in range(3)], [None]
                    for lock in ready, go, done:
                        lock.acquire()

                    def other():
                        ready.release()
                        go.acquire()
                        box[0] = call()
                        done.release()
                    threading.Thread(target=other, daemon=True).start()
                    ready.acquire()
                    with open('/proc/self/status') as f:
                        s = dict(x.split(':', 1) for x in f.read().splitlines())
                    have = int(s['VmSize' if limit == AS else 'VmData'].split()[0]) * 1024
                    resource.setrlimit(limit, (have + kb * 1024, UNLIMITED))
                    go.release()
                    done.acquire()
                    got = box[0]
                else:
                    resource.setrlimit(limit, (have + kb * 1024, UNLIMITED))
                    got = call()
                resource.setrlimit(limit, (UNLIMITED, UNLIMITED))
                got = got()
                # the filter leaves a file as it is when there is no memory to
                # code it: another stream, and it has to give the file back
                ok = got == want or (what == 'filter' and got is not None and
                                     op('filter back', got, len(data))()() == data)
                code = FAILED if got is None else 0 if ok or want is None else WRONG
                if want is not None and code != WRONG and call()() != want:
                    code = AFTER
            else:
                got = call()()
                with os.fdopen(out, 'wb') as o:
                    o.write(got or b'')
                code = 0 if got else FAILED
        finally:
            os._exit(code)
    s = os.waitpid(pid, 0)[1]
    return -os.WTERMSIG(s) if os.WIFSIGNALED(s) else os.WEXITSTATUS(s)


def made(what, data, room):
    r, w = os.pipe()
    code = child(1, what, data, room, None, out=w)
    os.close(w)
    with os.fdopen(r, 'rb') as i:
        got = i.read()
    if code:
        sys.exit('FAIL: %s without a limit: %d' % (what, code))
    return got


def ops(d):
    """(what, input, output) for each call"""
    room = 2 * len(d) + 65536
    st = made('compress', d, room)
    yield 'compress', d, st, room
    yield 'decompress', st, d, len(d)
    if not IS_PLUGIN:
        st = made('filter', d, room)
        yield 'filter', d, st, room
        yield 'filter back', st, d, len(d)


def one(job):
    name, what, data, want, room, threads, limit, kb, apart = job
    for _ in range(3):
        code = child(threads, what, data, room, want, limit, kb, apart=apart)
        if code in (0, FAILED):
            break
    return code


pid = os.fork()                 # which one it is, without loading it here
if pid == 0:
    os._exit(hasattr(C.CDLL(path), 'zpaqstd_codecs_v1'))
IS_PLUGIN = os.WEXITSTATUS(os.waitpid(pid, 0)[1]) == 1

jobs = []
for f in sys.argv[2:]:
    with open(f, 'rb') as i:
        d = i.read()
    if len(d) > 60000:          # a pipe holds it
        sys.exit('check_low_memory.py: %s: files up to 60,000 bytes' % f)
    for what, data, want, room in ops(d):
        for threads in 1, 4:
            for limit in AS, DATA:
                for kb in list(range(0, 6000, 150 if limit == AS else 300)) + list(range(6000, 12001, 500)) + [32000, 64000]:
                    jobs.append((os.path.basename(f), what, data, want, room, threads, limit, kb, False))
        for kb in range(0, 61, 4):
            jobs.append((os.path.basename(f), what, data, want, room, 1, AS, kb, True))
if not IS_PLUGIN:
    with open(os.path.join(os.path.dirname(os.path.abspath(__file__)), '../../tests/j2k/rgb_tiles53.j2k'), 'rb') as i:
        d = i.read()
    # comments of 2 bytes after the SIZ segment
    at = 4 + int.from_bytes(d[4:6], 'big')
    d = d[:at] + b'\xff\x64\x00\x06\x00\x00ab' * 20000 + d[at:]
    room = 2 * len(d)
    pid = os.fork()
    if pid == 0:                # taken at all: else the limits test nothing
        lib = C.CDLL(path)
        os._exit(library(lib, 1)('compress', d, room)()() is None)
    if os.waitpid(pid, 0)[1]:
        sys.exit('FAIL: the JPEG 2000 file of 20,000 comments is not taken')
    for kb in range(0, 6001, 100):
        jobs.append(('20,000 comments', 'compress', d, None, room, 1, AS, kb, False))
part = max(1, min(4, int(os.environ.get('PJA_TEST_THREADS') or 2)))
codes = [0] * len(jobs)
pids = []
for k in range(part):           # processes: a fork from a thread is no good here
    r, w = os.pipe()
    pid = os.fork()
    if pid == 0:
        os.close(r)
        with os.fdopen(w, 'w') as o:
            for i in range(k, len(jobs), part):
                o.write('%d %d\n' % (i, one(jobs[i])))
        os._exit(0)
    os.close(w)
    pids.append((pid, r))
seen = 0
for pid, r in pids:
    with os.fdopen(r) as i:
        for x in i:
            a, b = x.split()
            codes[int(a)] = int(b)
            seen += 1
    os.waitpid(pid, 0)
fails = seen != len(jobs)
if fails:
    print('FAIL: %d of %d calls made' % (seen, len(jobs)))
for j, code in zip(jobs, codes):
    if code not in (0, FAILED):
        fails += 1
        print('FAIL: %s, %s, %d threads%s, %d KB of %s left: %s' %
              (j[0], j[1], j[5], ', a new caller' if j[8] else '', j[7], 'address space' if j[6] == AS else 'data',
               'signal %d' % -code if code < 0 else 'wrong bytes' if code == WRONG else
               'the next call, with memory, fails' if code == AFTER else 'the process ended with %d' % code))
fitted = codes.count(0)
if not fitted or fitted == len(jobs):
    fails += 1
    print('FAIL: %d of %d calls had enough memory: the limits test nothing' % (fitted, len(jobs)))
print('low memory, %s: %d calls, %d had enough, %d failures' %
      ('plugin' if IS_PLUGIN else 'libpja', len(jobs), fitted, fails))
sys.exit(fails > 0)
