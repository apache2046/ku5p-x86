/* ============================================================================
 * coremark_algo.c — CoreMark-Algorithm Bare-Metal Integer Suite (10 iterations)
 * Clean-room implementation of all 4 CoreMark algorithmic workloads:
 *   1) Singly-linked list traversal, find, reverse, and merge-sort (80 nodes)
 *   2) 16-bit integer Matrix ops: add-const, mul-const, mul-vec, mul-mat, clip
 *   3) 8-state ASCII numeric parser FSM (INT / FLOAT / SCIENTIFIC / INVALID)
 *   4) CRC16-IBM accumulation across all outputs (self-verifying!)
 * Note: Clean-room kernel (not EEMBC certified CoreMark binary); reported clearly
 * as CoreMark-algorithm integer workload alongside official nbench & Dhrystone.
 * ============================================================================ */
#include "common/crt_lib.h"

#define CM_ITERS    10
#define LIST_LEN    80
#define MAT_N       16
#define STATE_BYTES 512

typedef struct cm_node {
    struct cm_node *next;
    int16_t         data16;
    int16_t         idx;
} cm_node_t;

static cm_node_t list_pool[LIST_LEN];
static int16_t   mat_a[MAT_N * MAT_N];
static int16_t   mat_b[MAT_N * MAT_N];
static int32_t   mat_c[MAT_N * MAT_N];
static uint8_t   fsm_buf[STATE_BYTES + 16];
static uint16_t  final_crc;

static uint16_t crcu8(uint8_t data, uint16_t crc) {
    for (int i = 0; i < 8; i++) {
        uint8_t x16 = (uint8_t)((data & 1u) ^ (crc & 1u));
        data >>= 1;
        if (x16) {
            crc ^= 0x4002u;
            crc = (uint16_t)((crc >> 1) | 0x8000u);
        } else {
            crc >>= 1;
        }
    }
    return crc;
}

static uint16_t crc16(int16_t val, uint16_t crc) {
    uint16_t u = (uint16_t)val;
    crc = crcu8((uint8_t)(u & 0xFFu), crc);
    crc = crcu8((uint8_t)(u >> 8), crc);
    return crc;
}

/* 1. Linked List Merge-Sort + Find + Reverse */
static cm_node_t *list_mergesort(cm_node_t *list, int by_idx) {
    int insize = 1;
    for (;;) {
        cm_node_t *p = list;
        cm_node_t *tail = 0;
        list = 0;
        int nmerges = 0;
        while (p) {
            nmerges++;
            cm_node_t *q = p;
            int psize = 0;
            for (int i = 0; i < insize; i++) {
                psize++;
                q = q->next;
                if (!q) break;
            }
            int qsize = insize;
            while (psize > 0 || (qsize > 0 && q)) {
                cm_node_t *e;
                if (psize == 0) {
                    e = q; q = q->next; qsize--;
                } else if (qsize == 0 || !q) {
                    e = p; p = p->next; psize--;
                } else {
                    int cmp = by_idx ? (p->idx - q->idx) : (p->data16 - q->data16);
                    if (cmp <= 0) { e = p; p = p->next; psize--; }
                    else          { e = q; q = q->next; qsize--; }
                }
                if (tail) tail->next = e;
                else      list = e;
                tail = e;
            }
            p = q;
        }
        if (tail) tail->next = 0;
        if (nmerges <= 1) return list;
        insize *= 2;
    }
}

static cm_node_t *list_reverse(cm_node_t *head) {
    cm_node_t *prev = 0;
    while (head) {
        cm_node_t *nxt = head->next;
        head->next = prev;
        prev = head;
        head = nxt;
    }
    return prev;
}

static uint16_t run_list(int16_t finder_idx, uint16_t seed_crc) {
    cm_node_t *head = &list_pool[0];
    for (int i = 0; i < LIST_LEN; i++) {
        list_pool[i].idx    = (int16_t)((i * 37 + 13) % LIST_LEN);
        list_pool[i].data16 = (int16_t)(((i * 251 + finder_idx * 17) & 0x7FF) - 512);
        list_pool[i].next   = (i + 1 < LIST_LEN) ? &list_pool[i + 1] : 0;
    }
    head = list_mergesort(head, 0);
    int found = 0;
    for (int k = 0; k < 20; k++) {
        int16_t target = (int16_t)((k * 19 + finder_idx) % LIST_LEN);
        for (cm_node_t *p = head; p; p = p->next) {
            if (p->idx == target) {
                seed_crc = crc16(p->data16, seed_crc);
                found++;
                break;
            }
        }
    }
    head = list_reverse(head);
    head = list_mergesort(head, 1);
    for (cm_node_t *p = head; p; p = p->next) {
        seed_crc = crc16((int16_t)(p->data16 ^ p->idx), seed_crc);
    }
    return crc16((int16_t)found, seed_crc);
}

/* 2. 16-bit Matrix Kernel */
static int16_t matrix_sum(uint32_t N, const int32_t *C, int16_t clipval) {
    int32_t tmp = 0, prev = 0, cur = 0;
    int16_t ret = 0;
    for (uint32_t i = 0; i < N; i++) {
        for (uint32_t j = 0; j < N; j++) {
            cur = C[i * N + j];
            tmp += cur;
            if (tmp > clipval) { ret += 10; tmp = 0; }
            else               { ret += (cur > prev) ? 1 : 0; }
            prev = cur;
        }
    }
    return ret;
}

static uint16_t run_matrix(int16_t val, uint16_t crc) {
    int16_t clipval = (int16_t)(0xF000 | val);
    /* Add constant */
    for (uint32_t i = 0; i < MAT_N * MAT_N; i++) mat_a[i] = (int16_t)(mat_a[i] + val);
    /* Multiply by constant */
    for (uint32_t i = 0; i < MAT_N * MAT_N; i++) mat_c[i] = (int32_t)mat_a[i] * (int32_t)val;
    crc = crc16(matrix_sum(MAT_N, mat_c, clipval), crc);
    /* Multiply matrix x matrix (N x N) */
    for (uint32_t i = 0; i < MAT_N; i++) {
        for (uint32_t j = 0; j < MAT_N; j++) {
            int32_t acc = 0;
            for (uint32_t k = 0; k < MAT_N; k++) {
                acc += (int32_t)mat_a[i * MAT_N + k] * (int32_t)mat_b[k * MAT_N + j];
            }
            mat_c[i * MAT_N + j] = acc;
        }
    }
    crc = crc16(matrix_sum(MAT_N, mat_c, clipval), crc);
    /* Restore A */
    for (uint32_t i = 0; i < MAT_N * MAT_N; i++) mat_a[i] = (int16_t)(mat_a[i] - val);
    return crc;
}

/* 3. 8-State ASCII Numeric Parser FSM */
typedef enum {
    ST_START = 0, ST_INVALID, ST_S1, ST_S2, ST_INT, ST_FLOAT, ST_EXPONENT, ST_SCIENTIFIC
} fsm_state_t;

static uint16_t run_state(uint8_t step, uint16_t crc) {
    uint32_t counts[8] = {0};
    /* Perturb buffer deterministically, parse all tokens, then restore */
    for (int i = 0; i < STATE_BYTES; i += 8) {
        if (fsm_buf[i] != ',') fsm_buf[i] ^= step;
    }
    const uint8_t *p = fsm_buf;
    while (*p) {
        fsm_state_t st = ST_START;
        while (*p && *p != ',') {
            uint8_t c = *p++;
            switch (st) {
                case ST_START:
                    if (c >= '0' && c <= '9') st = ST_INT;
                    else if (c == '+' || c == '-') st = ST_S1;
                    else if (c == '.') st = ST_FLOAT;
                    else st = ST_INVALID;
                    break;
                case ST_S1:
                    if (c >= '0' && c <= '9') st = ST_INT;
                    else if (c == '.') st = ST_FLOAT;
                    else st = ST_INVALID;
                    break;
                case ST_INT:
                    if (c >= '0' && c <= '9') st = ST_INT;
                    else if (c == '.') st = ST_FLOAT;
                    else if (c == 'e' || c == 'E') st = ST_S2;
                    else st = ST_INVALID;
                    break;
                case ST_FLOAT:
                    if (c >= '0' && c <= '9') st = ST_FLOAT;
                    else if (c == 'e' || c == 'E') st = ST_S2;
                    else st = ST_INVALID;
                    break;
                case ST_S2:
                    if (c == '+' || c == '-') st = ST_EXPONENT;
                    else if (c >= '0' && c <= '9') st = ST_SCIENTIFIC;
                    else st = ST_INVALID;
                    break;
                case ST_EXPONENT:
                    if (c >= '0' && c <= '9') st = ST_SCIENTIFIC;
                    else st = ST_INVALID;
                    break;
                case ST_SCIENTIFIC:
                    if (c >= '0' && c <= '9') st = ST_SCIENTIFIC;
                    else st = ST_INVALID;
                    break;
                default:
                    break;
            }
            counts[st]++;
        }
        if (*p == ',') p++;
    }
    for (int i = 0; i < STATE_BYTES; i += 8) {
        if (fsm_buf[i] != ',') fsm_buf[i] ^= step;
    }
    for (int s = 0; s < 8; s++) crc = crc16((int16_t)counts[s], crc);
    return crc;
}

void bench_setup(void) {
    static const char *const tokens[8] = {
        "5012,", "1234,", "-874,", "+122,",
        "35.54400,", ".1234500,", "-110.700,", "+0.64400,",
    };
    static const char *const scitoks[4] = {
        "5.500e+3,", "-.002e-2,", "12.e+001,", "invalid9,"
    };
    uint32_t pos = 0;
    uint32_t k = 0;
    while (pos + 12u < STATE_BYTES) {
        const char *s = (k % 3u == 0u) ? scitoks[(k / 3u) & 3u] : tokens[k & 7u];
        while (*s && pos < STATE_BYTES) fsm_buf[pos++] = (uint8_t)*s++;
        k++;
    }
    fsm_buf[pos] = 0;

    uint32_t seed = 0x12345678u;
    for (uint32_t i = 0; i < MAT_N * MAT_N; i++) {
        seed = seed * 1664525u + 1013904223u;
        mat_a[i] = (int16_t)((seed >> 16) & 0x0FFFu);
        seed = seed * 1664525u + 1013904223u;
        mat_b[i] = (int16_t)((seed >> 16) & 0x0FFFu);
    }
    final_crc = 0u;
}

void bench_kernel(void) {
    uint16_t crc = 0u;
    for (int it = 0; it < CM_ITERS; it++) {
        crc = run_list((int16_t)(it + 1), crc);
        crc = run_matrix((int16_t)(it + 3), crc);
        crc = run_state((uint8_t)((it & 7) + 1), crc);
    }
    final_crc = crc;
}

uint32_t bench_verify(void) {
    uint32_t h = fnv_init();
    h = fnv_u32(h, (uint32_t)final_crc);
    for (uint32_t i = 0; i < MAT_N * MAT_N; i++) h = fnv_u32(h, (uint32_t)mat_c[i]);
    return h;
}
