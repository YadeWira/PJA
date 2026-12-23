/* zpaqlvm.py's interpreter in C, some hundred times faster: libzpaq's
   semantics (ZPAQL::execute), one instruction at a time. zpaqlvm.py builds
   it and calls it (run_segments); test_zpaqlvm.py checks it against the
   Python one, state and all. From PMPA's pcomprun.c (MIT, the same author). */
#include <stdint.h>
#include <stdlib.h>

typedef struct {
    const uint8_t *code;
    uint64_t size;                  /* of code */
    uint32_t *h;                    /* hmask + 1 words, a power of 2 */
    uint8_t *m;                     /* mmask + 1 bytes */
    uint32_t hmask, mmask;
    uint32_t r[256];
    uint32_t a, b, c, d, f;
    uint8_t *out;
    uint64_t nout, cap, steps;
    uint64_t pc;                    /* where it stopped, on an error */
} vm_t;

enum { VM_OK, VM_ERROR, VM_BAD_OP, VM_OFF_PROGRAM, VM_NO_MEMORY };

vm_t *vm_new(const uint8_t *code, uint64_t size, int ph, int pm)
{
    vm_t *v = calloc(1, sizeof *v);
    if (!v) return NULL;
    v->code = code; v->size = size;
    v->hmask = (uint32_t)(((uint64_t)1 << ph) - 1);
    v->mmask = (uint32_t)(((uint64_t)1 << pm) - 1);
    v->h = calloc((size_t)v->hmask + 1, 4);
    v->m = calloc((size_t)v->mmask + 1, 1);
    if (!v->h || !v->m) { free(v->h); free(v->m); free(v); return NULL; }
    return v;
}

void vm_free(vm_t *v)
{
    if (v) { free(v->h); free(v->m); free(v->out); free(v); }
}

/* one run of the program, A = a */
static int run(vm_t *v, uint32_t a)
{
    const uint8_t *const code = v->code;
    const uint64_t size = v->size;
    uint32_t *const H = v->h, *const R = v->r;
    uint8_t *const M = v->m;
    const uint32_t hm = v->hmask, mm = v->mmask;
    uint32_t b = v->b, c = v->c, d = v->d, f = v->f, x;
    uint64_t pc = 0, steps = 0;
    int res = VM_OK;
    /* the operand's byte; past the end it is an error, as in Python */
#define NEED(n) if (size - pc < (n)) { res = VM_OFF_PROGRAM; goto done; }
#define JUMP(cond) NEED(1) if (cond) pc += (uint64_t)(int64_t)((int)((code[pc] + 128) & 255) - 127); else pc++; continue;
    for (;;) {
        uint32_t op;
        if (pc >= size) { res = VM_OFF_PROGRAM; goto done; }
        op = code[pc++]; steps++;
        /* one case for each operation and operand */
#define ON(g, DO) \
        case 8 * g: x = a; DO; continue; \
        case 8 * g + 1: x = b; DO; continue; \
        case 8 * g + 2: x = c; DO; continue; \
        case 8 * g + 3: x = d; DO; continue; \
        case 8 * g + 4: x = M[b & mm]; DO; continue; \
        case 8 * g + 5: x = M[c & mm]; DO; continue; \
        case 8 * g + 6: x = H[d & hm]; DO; continue; \
        case 8 * g + 7: NEED(1) x = code[pc++]; DO; continue;
        /* a register's: <>a, ++, --, !, =0 */
#define REG(g, X) \
        case 8 * g: x = X; X = a; a = x; continue; \
        case 8 * g + 1: X++; continue; \
        case 8 * g + 2: X--; continue; \
        case 8 * g + 3: X = ~X; continue; \
        case 8 * g + 4: X = 0; continue;
        /* a byte of M: <>a leaves the rest of A */
#define BYTE(g, X) \
        case 8 * g: x = X; X = (uint8_t)a; a = (a & ~(uint32_t)255) | x; continue; \
        case 8 * g + 1: X = (uint8_t)(X + 1); continue; \
        case 8 * g + 2: X = (uint8_t)(X - 1); continue; \
        case 8 * g + 3: X = (uint8_t)~X; continue; \
        case 8 * g + 4: X = 0; continue;
        switch (op) {
        case 0: res = VM_ERROR; goto done;
        case 1: a++; continue;
        case 2: a--; continue;
        case 3: a = ~a; continue;
        case 4: a = 0; continue;
        case 7: NEED(1) a = R[code[pc++]]; continue;
        case 15: NEED(1) b = R[code[pc++]]; continue;
        case 23: NEED(1) c = R[code[pc++]]; continue;
        case 31: NEED(1) d = R[code[pc++]]; continue;
        case 55: NEED(1) R[code[pc++]] = a; continue;
        REG(1, b)
        REG(2, c)
        REG(3, d)
        BYTE(4, M[b & mm])
        BYTE(5, M[c & mm])
        REG(6, H[d & hm])
        case 39: JUMP(f)
        case 47: JUMP(!f)
        case 63: JUMP(1)
        case 56: goto done;
        case 57:
            if (v->nout == v->cap) {
                uint64_t cap = v->cap ? 2 * v->cap : 65536;
                uint8_t *p = realloc(v->out, (size_t)cap);
                if (!p) { res = VM_NO_MEMORY; goto done; }
                v->out = p; v->cap = cap;
            }
            v->out[v->nout++] = (uint8_t)a;
            continue;
        case 59: a = (a + M[b & mm] + 512) * 773; continue;
        case 60: H[d & hm] = (H[d & hm] + a + 512) * 773; continue;
        ON(8, a = x)
        ON(9, b = x)
        ON(10, c = x)
        ON(11, d = x)
        ON(12, M[b & mm] = (uint8_t)x)
        ON(13, M[c & mm] = (uint8_t)x)
        ON(14, H[d & hm] = x)
        ON(16, a += x)
        ON(17, a -= x)
        ON(18, a *= x)
        ON(19, a = x ? a / x : 0)
        ON(20, a = x ? a % x : 0)
        ON(21, a &= x)
        ON(22, a &= ~x)
        ON(23, a |= x)
        ON(24, a ^= x)
        ON(25, a <<= x & 31)
        ON(26, a >>= x & 31)
        ON(27, f = a == x)
        ON(28, f = a < x)
        ON(29, f = a > x)
        case 255: NEED(2) pc = code[pc] + 256u * code[pc + 1]; continue;
        default: res = VM_BAD_OP; goto done;
        }
    }
done:
    v->a = a; v->b = b; v->c = c; v->d = d; v->f = f;
    v->steps += steps; v->pc = pc;
    return res;
}

/* a segment: a run for each of its bytes, then one with 2^32-1 */
int vm_segment(vm_t *v, const uint8_t *seg, uint64_t n)
{
    uint64_t i;
    int res;
    for (i = 0; i < n; i++)
        if ((res = run(v, seg[i])) != VM_OK) return res;
    return run(v, 0xFFFFFFFFu);
}
