/* ============================================================================
 * nb_fourier.c — Official BYTEmark / nbench 2.2.3 Fourier (Test 4, FP)
 * Exact port of DoFPUTransIteration / TrapezoidIntegrate from nbench1.c
 * (arraysize = 100 -> 199 coeffs, 200 steps, K6-233 baseline = 1565.5 coeff/s)
 * ============================================================================ */
#include "common/crt_lib.h"

#define FOURIER_SIZE 100u

static double abase[FOURIER_SIZE];
static double bbase[FOURIER_SIZE];

static double thefunction(double x, double omegan, int select) {
    switch (select) {
        case 0: return nb_pow(x + 1.0, x);
        case 1: return nb_pow(x + 1.0, x) * nb_cos(omegan * x);
        case 2: return nb_pow(x + 1.0, x) * nb_sin(omegan * x);
        default: return 0.0;
    }
}

static double TrapezoidIntegrate(double x0, double x1, int nsteps, double omegan, int select) {
    double x = x0;
    double dx = (x1 - x0) / (double)nsteps;
    double rvalue = thefunction(x0, omegan, select) / 2.0;
    if (nsteps != 1) {
        --nsteps;
        while (--nsteps) {
            x += dx;
            rvalue += thefunction(x, omegan, select);
        }
    }
    rvalue = (rvalue + thefunction(x1, omegan, select) / 2.0) * dx;
    return rvalue;
}

void bench_setup(void) {
    for (uint32_t i = 0; i < FOURIER_SIZE; i++) {
        abase[i] = 0.0;
        bbase[i] = 0.0;
    }
}

void bench_kernel(void) {
    double omega = 3.1415926535897932;
    abase[0] = TrapezoidIntegrate(0.0, 2.0, 200, 0.0, 0) / 2.0;
    for (uint32_t i = 1; i < FOURIER_SIZE; i++) {
        abase[i] = TrapezoidIntegrate(0.0, 2.0, 200, omega * (double)i, 1);
        bbase[i] = TrapezoidIntegrate(0.0, 2.0, 200, omega * (double)i, 2);
    }
}

uint32_t bench_verify(void) {
    uint32_t h = fnv_init();
    for (uint32_t i = 0; i < FOURIER_SIZE; i++) {
        h = fnv_f64(h, abase[i]);
        if (i > 0u) h = fnv_f64(h, bbase[i]);
    }
    return h;
}
