/* ============================================================================
 * nb_bitfield.c — Official BYTEmark / nbench 2.2.3 Bitfield (Test 2, MEM)
 * Exact port of DoBitfieldIteration / ToggleBitRun / FlipBitRun from nbench1.c
 * (BITFARRAYSIZE = 32768 ulongs, 30 ops, K6-233 baseline = 27,910,000 ops/s)
 * ============================================================================ */
#include "common/crt_lib.h"

#define BITFARRAYSIZE  32768u
#define BITOPARRAYSIZE 30u

static uint32_t bitarraybase[BITFARRAYSIZE];
static uint32_t bitoparraybase[BITOPARRAYSIZE * 2u];
static uint32_t nbitops;

static void ToggleBitRun(uint32_t *bitmap, uint32_t bit_addr, uint32_t nbits, uint32_t val) {
    while (nbits--) {
        uint32_t bindex  = bit_addr >> 5;
        uint32_t bitnumb = bit_addr & 31u;
        if (val) bitmap[bindex] |=  (1u << bitnumb);
        else     bitmap[bindex] &= ~(1u << bitnumb);
        bit_addr++;
    }
}

static void FlipBitRun(uint32_t *bitmap, uint32_t bit_addr, uint32_t nbits) {
    while (nbits--) {
        uint32_t bindex  = bit_addr >> 5;
        uint32_t bitnumb = bit_addr & 31u;
        bitmap[bindex] ^= (1u << bitnumb);
        bit_addr++;
    }
}

void bench_setup(void) {
    nbitops = 0u;
    nb_randnum(13);
    for (uint32_t i = 0; i < BITFARRAYSIZE; i++) {
        bitarraybase[i] = 0x55555555u;
    }
    nb_randnum(13);
    for (uint32_t i = 0; i < BITOPARRAYSIZE; i++) {
        uint32_t bitoffset = nb_abs_randwc(262140u);
        uint32_t runlen    = nb_abs_randwc(262140u - bitoffset);
        bitoparraybase[2u * i]      = bitoffset;
        bitoparraybase[2u * i + 1u] = runlen;
        nbitops += runlen;
    }
}

void bench_kernel(void) {
    for (uint32_t i = 0; i < BITOPARRAYSIZE; i++) {
        switch (i % 3u) {
            case 0u:
                ToggleBitRun(bitarraybase, bitoparraybase[2u * i], bitoparraybase[2u * i + 1u], 1u);
                break;
            case 1u:
                ToggleBitRun(bitarraybase, bitoparraybase[2u * i], bitoparraybase[2u * i + 1u], 0u);
                break;
            default:
                FlipBitRun(bitarraybase, bitoparraybase[2u * i], bitoparraybase[2u * i + 1u]);
                break;
        }
    }
}

uint32_t bench_verify(void) {
    uint32_t h = fnv_init();
    h = fnv_u32(h, nbitops);
    for (uint32_t i = 0; i < BITFARRAYSIZE; i++) {
        h = fnv_u32(h, bitarraybase[i]);
    }
    return h;
}
