/* ============================================================================
 * nb_lu.c — Official BYTEmark / nbench 2.2.3 LU Decomposition (Test 9, FP)
 * Exact port of build_problem / ludcmp / lubksb / lusolve from nbench1.c
 * (101 x 101 double matrix, 1 solve, K6-233 baseline = 26.732 iter/s)
 * ============================================================================ */
#include "common/crt_lib.h"

#define LUARRAYROWS 101
#define LUARRAYCOLS 101

static double seed_a[LUARRAYROWS][LUARRAYCOLS];
static double seed_b[LUARRAYROWS];
static double work_a[LUARRAYROWS][LUARRAYCOLS];
static double work_b[LUARRAYROWS];
static double LUtempvv[LUARRAYROWS];
static int    solve_ok;

static void build_problem(double a[][LUARRAYCOLS], int n, double b[LUARRAYROWS]) {
    nb_randnum(13);
    for (int i = 0; i < n; i++) {
        b[i] = (double)(nb_abs_randwc(100u) + 1u);
        for (int j = 0; j < n; j++) {
            if (i == j) a[i][j] = (double)(nb_abs_randwc(1000u) + 1u);
            else        a[i][j] = 0.0;
        }
    }
    for (int i = 0; i < 8 * n; i++) {
        int k  = (int)nb_abs_randwc((uint32_t)n);
        int k1 = (int)nb_abs_randwc((uint32_t)n);
        if (k != k1) {
            double rcon = (k < k1) ? 1.0 : -1.0;
            for (int j = 0; j < n; j++) a[k][j] += a[k1][j] * rcon;
            b[k] += b[k1] * rcon;
        }
    }
}

static int ludcmp(double a[][LUARRAYCOLS], int n, int indx[], int *d) {
    double tiny = 1.0e-20;
    *d = 1;
    for (int i = 0; i < n; i++) {
        double big = 0.0;
        for (int j = 0; j < n; j++) {
            double v = nb_fabs(a[i][j]);
            if (v > big) big = v;
        }
        if (big == 0.0) return 0;
        LUtempvv[i] = 1.0 / big;
    }

    int imax = 0;
    for (int j = 0; j < n; j++) {
        if (j != 0) {
            for (int i = 0; i < j; i++) {
                double sum = a[i][j];
                if (i != 0) {
                    for (int k = 0; k < i; k++) sum -= a[i][k] * a[k][j];
                }
                a[i][j] = sum;
            }
        }
        double big = 0.0;
        for (int i = j; i < n; i++) {
            double sum = a[i][j];
            if (j != 0) {
                for (int k = 0; k < j; k++) sum -= a[i][k] * a[k][j];
            }
            a[i][j] = sum;
            double dum = LUtempvv[i] * nb_fabs(sum);
            if (dum >= big) {
                big = dum;
                imax = i;
            }
        }
        if (j != imax) {
            for (int k = 0; k < n; k++) {
                double dum = a[imax][k];
                a[imax][k] = a[j][k];
                a[j][k] = dum;
            }
            *d = -*d;
            double dum = LUtempvv[imax];
            LUtempvv[imax] = LUtempvv[j];
            LUtempvv[j] = dum;
        }
        indx[j] = imax;
        if (a[j][j] == 0.0) a[j][j] = tiny;
        if (j != (n - 1)) {
            double dum = 1.0 / a[j][j];
            for (int i = j + 1; i < n; i++) a[i][j] *= dum;
        }
    }
    return 1;
}

static void lubksb(double a[][LUARRAYCOLS], int n, int indx[LUARRAYROWS], double b[LUARRAYROWS]) {
    int ii = -1;
    for (int i = 0; i < n; i++) {
        int ip = indx[i];
        double sum = b[ip];
        b[ip] = b[i];
        if (ii != -1) {
            for (int j = ii; j < i; j++) sum -= a[i][j] * b[j];
        } else if (sum != 0.0) {
            ii = i;
        }
        b[i] = sum;
    }
    for (int i = n - 1; i >= 0; i--) {
        double sum = b[i];
        if (i != (n - 1)) {
            for (int j = i + 1; j < n; j++) sum -= a[i][j] * b[j];
        }
        b[i] = sum / a[i][i];
    }
}

static int lusolve(double a[][LUARRAYCOLS], int n, double b[LUARRAYROWS]) {
    int indx[LUARRAYROWS];
    int d;
    if (ludcmp(a, n, indx, &d) == 0) return 0;
    lubksb(a, n, indx, b);
    return 1;
}

void bench_setup(void) {
    build_problem(seed_a, LUARRAYROWS, seed_b);
    for (int i = 0; i < LUARRAYROWS; i++) {
        work_b[i] = seed_b[i];
        for (int j = 0; j < LUARRAYCOLS; j++) {
            work_a[i][j] = seed_a[i][j];
        }
    }
    solve_ok = 0;
}

void bench_kernel(void) {
    solve_ok = lusolve(work_a, LUARRAYROWS, work_b);
}

uint32_t bench_verify(void) {
    if (!solve_ok) return 0xDEAD0009u;
    /* Verify Ax == b residual < 1e-5 */
    for (int i = 0; i < LUARRAYROWS; i++) {
        double ax = 0.0;
        for (int j = 0; j < LUARRAYCOLS; j++) ax += seed_a[i][j] * work_b[j];
        if (nb_fabs(ax - seed_b[i]) > 1.0e-5) return 0xDEAD000Au;
    }
    uint32_t h = fnv_init();
    for (int i = 0; i < LUARRAYROWS; i++) h = fnv_f64(h, work_b[i]);
    return h;
}
