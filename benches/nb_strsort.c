/* ============================================================================
 * nb_strsort.c — Official BYTEmark / nbench 2.2.3 String Sort (Test 1, MEM)
 * Exact port of DoStringSortIteration / StrHeapSort from nbench1.c
 * (STRINGARRAYSIZE = 8111, 1 array, K6-233 baseline = 14.459 iter/s)
 * ============================================================================ */
#include "common/crt_lib.h"

#define STRINGARRAYSIZE 8111u

static uint8_t  strarray[STRINGARRAYSIZE + 256u];
static uint32_t optrarray[STRINGARRAYSIZE];
static uint32_t nstrings;

static int str_is_less(uint32_t *optr, uint8_t *sarr, uint32_t a, uint32_t b) {
    int slen = (int)sarr[optr[a]];
    int blen = (int)sarr[optr[b]];
    if (slen > blen) slen = blen;
    int cmp = strncmp((const char *)(sarr + optr[a]),
                      (const char *)(sarr + optr[b]), (size_t)slen);
    if (cmp == 0) {
        return (sarr[optr[a]] > sarr[optr[b]]) ? 1 : 0;
    }
    return (cmp < 0) ? 1 : 0;
}

static void stradjust(uint32_t *optr, uint8_t *sarr, uint32_t nstr, uint32_t i, uint8_t l) {
    int direction = (int)l - (int)sarr[optr[i]];
    uint8_t adjamount = (uint8_t)abs(direction);
    if (i == (nstr - 1u)) {
        sarr[optr[i]] = l;
        return;
    }
    uint32_t nbytes = optr[nstr - 1u] + (uint32_t)sarr[optr[nstr - 1u]] + 1u - optr[i + 1u];
    memmove(sarr + optr[i] + l + 1u, sarr + optr[i + 1u], nbytes);
    for (uint32_t j = i + 1u; j < nstr; j++) {
        if (direction < 0) optr[j] -= adjamount;
        else               optr[j] += adjamount;
    }
    sarr[optr[i]] = l;
}

static void strsift(uint32_t *optr, uint8_t *sarr, uint32_t nstr, uint32_t i, uint32_t j) {
    uint8_t temp[80];
    while ((i + i) <= j) {
        uint32_t k = i + i;
        if (k < j) {
            if (str_is_less(optr, sarr, k, k + 1u)) ++k;
        }
        if (str_is_less(optr, sarr, i, k)) {
            uint8_t tlen = sarr[optr[k]];
            memmove(temp, sarr + optr[k], (size_t)tlen + 1u);

            tlen = sarr[optr[i]];
            stradjust(optr, sarr, nstr, k, tlen);
            memmove(sarr + optr[k], sarr + optr[i], (size_t)tlen + 1u);

            tlen = temp[0];
            stradjust(optr, sarr, nstr, i, tlen);
            memmove(sarr + optr[i], temp, (size_t)tlen + 1u);
            i = k;
        } else {
            i = j + 1u;
        }
    }
}

static void StrHeapSort(uint32_t *optr, uint8_t *sarr, uint32_t nstr, uint32_t top) {
    uint8_t temp[80];
    for (uint32_t i = top / 2u; i > 0u; --i) {
        strsift(optr, sarr, nstr, i, top);
    }
    for (uint32_t i = top; i > 0u; --i) {
        strsift(optr, sarr, nstr, 0u, i);

        uint8_t tlen = sarr[0];
        memmove(temp, sarr, (size_t)tlen + 1u);

        tlen = sarr[optr[i]];
        stradjust(optr, sarr, nstr, 0u, tlen);
        memmove(sarr, sarr + optr[i], (size_t)tlen + 1u);

        tlen = temp[0];
        stradjust(optr, sarr, nstr, i, tlen);
        memmove(sarr + optr[i], temp, (size_t)tlen + 1u);
    }
}

void bench_setup(void) {
    nb_randnum(13);
    nstrings = 0u;
    uint32_t curroffset = 0u;
    int fullflag = 0;
    do {
        uint8_t stringlength = (uint8_t)((1u + nb_abs_randwc(76u)) & 0xFFu);
        if ((uint32_t)stringlength + curroffset + 1u >= STRINGARRAYSIZE) {
            stringlength = (uint8_t)((STRINGARRAYSIZE - curroffset - 1u) & 0xFFu);
            fullflag = 1;
        }
        strarray[curroffset++] = stringlength;
        for (uint8_t i = 0; i < stringlength; i++) {
            strarray[curroffset++] = (uint8_t)nb_abs_randwc(0xFEu);
        }
        nstrings += 1u;
    } while (fullflag == 0);

    curroffset = 0u;
    for (uint32_t j = 0; j < nstrings; j++) {
        optrarray[j] = curroffset;
        curroffset += (uint32_t)strarray[curroffset] + 1u;
    }
}

void bench_kernel(void) {
    StrHeapSort(optrarray, strarray, nstrings, nstrings - 1u);
}

uint32_t bench_verify(void) {
    for (uint32_t i = 0; i + 1u < nstrings; i++) {
        if (str_is_less(optrarray, strarray, i + 1u, i)) {
            return 0xDEAD0001u;
        }
    }
    uint32_t h = fnv_init();
    h = fnv_u32(h, nstrings);
    for (uint32_t i = 0; i < nstrings; i++) h = fnv_u32(h, optrarray[i]);
    for (uint32_t i = 0; i < STRINGARRAYSIZE; i++) h = fnv_u8(h, strarray[i]);
    return h;
}
