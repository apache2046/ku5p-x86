#include "crt_lib.h"

/* ============================================================================
 * Freestanding libc primitives (compiled with -march=i386 -O2)
 * ============================================================================ */

void *memcpy(void *dst, const void *src, size_t n) {
    uint8_t *d = (uint8_t *)dst;
    const uint8_t *s = (const uint8_t *)src;
    while (n >= 4u) {
        *(uint32_t *)d = *(const uint32_t *)s;
        d += 4;
        s += 4;
        n -= 4u;
    }
    while (n--) *d++ = *s++;
    return dst;
}

void *memmove(void *dst, const void *src, size_t n) {
    uint8_t *d = (uint8_t *)dst;
    const uint8_t *s = (const uint8_t *)src;
    if (d == s || n == 0u) return dst;
    if (d < s) {
        while (n >= 4u) {
            *(uint32_t *)d = *(const uint32_t *)s;
            d += 4;
            s += 4;
            n -= 4u;
        }
        while (n--) *d++ = *s++;
    } else {
        d += n;
        s += n;
        while (n >= 4u) {
            d -= 4;
            s -= 4;
            *(uint32_t *)d = *(const uint32_t *)s;
            n -= 4u;
        }
        while (n--) *--d = *--s;
    }
    return dst;
}

void *memset(void *dst, int c, size_t n) {
    uint8_t *d = (uint8_t *)dst;
    uint8_t b = (uint8_t)c;
    uint32_t w = (uint32_t)b | ((uint32_t)b << 8) | ((uint32_t)b << 16) | ((uint32_t)b << 24);
    while (n >= 4u) {
        *(uint32_t *)d = w;
        d += 4;
        n -= 4u;
    }
    while (n--) *d++ = b;
    return dst;
}

int memcmp(const void *a, const void *b, size_t n) {
    const uint8_t *pa = (const uint8_t *)a;
    const uint8_t *pb = (const uint8_t *)b;
    while (n--) {
        if (*pa != *pb) return (int)*pa - (int)*pb;
        pa++;
        pb++;
    }
    return 0;
}

int strncmp(const char *a, const char *b, size_t n) {
    while (n--) {
        unsigned char ca = (unsigned char)*a++;
        unsigned char cb = (unsigned char)*b++;
        if (ca != cb) return (int)ca - (int)cb;
        if (ca == 0u) return 0;
    }
    return 0;
}

int strcmp(const char *a, const char *b) {
    for (;;) {
        unsigned char ca = (unsigned char)*a++;
        unsigned char cb = (unsigned char)*b++;
        if (ca != cb) return (int)ca - (int)cb;
        if (ca == 0u) return 0;
    }
}

char *strcpy(char *dst, const char *src) {
    char *p = dst;
    while ((*p++ = *src++) != '\0') {}
    return dst;
}

int abs(int x) {
    return (x < 0) ? -x : x;
}

/* ============================================================================
 * Official BYTEmark / nbench 2.2.3 RNG (exact match with misc.c)
 * ============================================================================ */

nb_int32 nb_randnum(nb_int32 lngval) {
    static nb_int32 randw[2] = { 13, 117 };
    nb_int32 interm;
    if (lngval != 0) {
        randw[0] = 13;
        randw[1] = 117;
    }
    interm = (randw[0] * (nb_int32)254754 + randw[1] * (nb_int32)529562) % (nb_int32)999563;
    randw[1] = randw[0];
    randw[0] = interm;
    return interm;
}

nb_int32 nb_randwc(nb_int32 num) {
    return nb_randnum(0) % num;
}

nb_u32 nb_abs_randwc(nb_u32 num) {
    nb_int32 temp = nb_randwc((nb_int32)num);
    if (temp < 0) temp = -temp;
    return (nb_u32)temp;
}

/* ============================================================================
 * Pure-C Hardware-x87 IEEE-754 Double-Precision Math Helpers
 * Full ~53-bit precision (< 2 ULP) using Cody-Waite range reduction +
 * Horner minimax/Taylor polynomials compiled to native x87 FADD/FMUL/FDIV/FABS.
 * ============================================================================ */

double nb_fabs(double x) {
    return __builtin_fabs(x);
}

static inline int32_t fast_nearest_int(double x) {
    return (x >= 0.0) ? (int32_t)(x + 0.5) : (int32_t)(x - 0.5);
}

double nb_exp(double x) {
    static const double INV_LN2 = 1.44269504088896340736;
    static const double LN2_HI  = 0.69314718036912381649;  /* exact 32-bit split */
    static const double LN2_LO  = 1.90821492927058770002e-10;

    if (x > 709.782712893384)  return 1.7976931348623157e+308;
    if (x < -745.133219101941) return 0.0;

    int32_t k = fast_nearest_int(x * INV_LN2);
    double dk = (double)k;
    double r  = (x - dk * LN2_HI) - dk * LN2_LO;

    /* |r| <= 0.3466 -> degree-13 Taylor error < 1e-17 */
    double p = 1.0 / 6227020800.0;                   /* 1/13! */
    p = p * r + 1.0 / 479001600.0;                   /* 1/12! */
    p = p * r + 1.0 / 39916800.0;                    /* 1/11! */
    p = p * r + 1.0 / 3628800.0;                     /* 1/10! */
    p = p * r + 1.0 / 362880.0;                      /* 1/9!  */
    p = p * r + 1.0 / 40320.0;                       /* 1/8!  */
    p = p * r + 1.0 / 5040.0;                        /* 1/7!  */
    p = p * r + 1.0 / 720.0;                         /* 1/6!  */
    p = p * r + 1.0 / 120.0;                         /* 1/5!  */
    p = p * r + 1.0 / 24.0;                          /* 1/4!  */
    p = p * r + 1.0 / 6.0;                           /* 1/3!  */
    p = p * r + 0.5;                                 /* 1/2!  */
    p = p * r + 1.0;
    p = p * r + 1.0;

    /* Scale by 2^k via IEEE-754 exponent adjustment (handles normal + subnormal) */
    union { double d; uint32_t u[2]; } sc;
    if (k >= -1022 && k <= 1023) {
        sc.u[0] = 0u;
        sc.u[1] = (uint32_t)(k + 1023) << 20;
        return p * sc.d;
    } else if (k < -1022) {
        int32_t k1 = k + 512;
        if (k1 < -1022) return 0.0;
        sc.u[0] = 0u;
        sc.u[1] = (uint32_t)(k1 + 1023) << 20;
        double t = p * sc.d;
        sc.u[1] = (uint32_t)(1023 - 512) << 20;
        return t * sc.d;
    } else {
        int32_t k1 = k - 512;
        sc.u[0] = 0u;
        sc.u[1] = (uint32_t)(k1 + 1023) << 20;
        double t = p * sc.d;
        sc.u[1] = (uint32_t)(1023 + 512) << 20;
        return t * sc.d;
    }
}

double nb_log(double x) {
    static const double LN2_HI = 0.69314718036912381649;
    static const double LN2_LO = 1.90821492927058770002e-10;

    union { double d; uint32_t u[2]; } cvt;
    cvt.d = x;
    int32_t exp_raw = (int32_t)((cvt.u[1] >> 20) & 0x7FFu) - 1023;
    /* Normalize mantissa into [1.0, 2.0) */
    cvt.u[1] = (cvt.u[1] & 0x000FFFFFu) | (1023u << 20);
    double m = cvt.d;
    /* Center into [sqrt(0.5), sqrt(2)] so |t| <= 0.17157 */
    if (m > 1.4142135623730951) {
        m *= 0.5;
        exp_raw += 1;
    }
    double t  = (m - 1.0) / (m + 1.0);
    double t2 = t * t;
    /* ln(m) = 2*t*(1 + t^2/3 + t^4/5 + ... + t^14/15), truncation < 3e-16 */
    double p = 1.0 / 15.0;
    p = p * t2 + 1.0 / 13.0;
    p = p * t2 + 1.0 / 11.0;
    p = p * t2 + 1.0 / 9.0;
    p = p * t2 + 1.0 / 7.0;
    p = p * t2 + 1.0 / 5.0;
    p = p * t2 + 1.0 / 3.0;
    p = p * t2 + 1.0;
    double ln_m = 2.0 * t * p;
    double dk = (double)exp_raw;
    return dk * LN2_HI + (dk * LN2_LO + ln_m);
}

static inline double kernel_sin(double r) {
    double r2 = r * r;
    double s =  1.0 / 6227020800.0;                  /* +1/13! */
    s = s * r2 - 1.0 / 39916800.0;                   /* -1/11! */
    s = s * r2 + 1.0 / 362880.0;                     /* +1/9!  */
    s = s * r2 - 1.0 / 5040.0;                       /* -1/7!  */
    s = s * r2 + 1.0 / 120.0;                        /* +1/5!  */
    s = s * r2 - 1.0 / 6.0;                          /* -1/3!  */
    return r + r * r2 * s;
}

static inline double kernel_cos(double r) {
    double r2 = r * r;
    double c = -1.0 / 87178291200.0;                 /* -1/14! */
    c = c * r2 + 1.0 / 479001600.0;                  /* +1/12! */
    c = c * r2 - 1.0 / 3628800.0;                    /* -1/10! */
    c = c * r2 + 1.0 / 40320.0;                      /* +1/8!  */
    c = c * r2 - 1.0 / 720.0;                        /* -1/6!  */
    c = c * r2 + 1.0 / 24.0;                         /* +1/4!  */
    c = c * r2 - 0.5;                                /* -1/2!  */
    return 1.0 + r2 * c;
}

/* 3-part Cody-Waite pi/2 reduction (accurate for |x| up to >1e6) */
static inline double trig_reduce(double x, int32_t *quad_out) {
    static const double INV_PIO2  = 0.63661977236758134308;
    static const double PIO2_1    = 1.57079632673412561417e+00; /* 33 bits */
    static const double PIO2_2    = 6.07710050650619224932e-11; /* 33 bits */
    static const double PIO2_3    = 2.02226624879595063154e-21;
    int32_t q = fast_nearest_int(x * INV_PIO2);
    double dq = (double)q;
    double r  = ((x - dq * PIO2_1) - dq * PIO2_2) - dq * PIO2_3;
    *quad_out = q & 3;
    return r;
}

double nb_sin(double x) {
    int32_t q;
    double r = trig_reduce(x, &q);
    switch (q) {
        case 0: return  kernel_sin(r);
        case 1: return  kernel_cos(r);
        case 2: return -kernel_sin(r);
        default: return -kernel_cos(r);
    }
}

double nb_cos(double x) {
    int32_t q;
    double r = trig_reduce(x, &q);
    switch (q) {
        case 0: return  kernel_cos(r);
        case 1: return -kernel_sin(r);
        case 2: return -kernel_cos(r);
        default: return  kernel_sin(r);
    }
}

double nb_pow(double x, double y) {
    if (y == 0.0 || x == 1.0) return 1.0;
    if (x == 0.0) return 0.0;
    return nb_exp(y * nb_log(x));
}
