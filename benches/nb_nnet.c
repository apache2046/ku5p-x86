/* ============================================================================
 * nb_nnet.c — Official BYTEmark / nbench 2.2.3 Neural Net (Test 8, FP)
 * Exact port of DoNNetIteration / backprop from nbench1.c with official NNET.DAT
 * (MAXPATS = 10 patterns A..J, 1 learning pass, K6-233 baseline = 1.4799 iter/s)
 * ============================================================================ */
#include "common/crt_lib.h"

#define T        1
#define F        0
#define ERR     -1
#define MAXPATS 10
#define IN_SIZE 35
#define MID_SIZE 8
#define OUT_SIZE 8
#define BETA    0.09
#define ALPHA   0.09
#define STOP    0.1

static const uint8_t NNET_IN[MAXPATS][IN_SIZE] = {
    {0,0,1,0,0,0,1,0,1,0,1,0,0,0,1,1,0,0,0,1,1,1,1,1,1,1,0,0,0,1,1,0,0,0,1},
    {1,1,1,1,0,1,0,0,0,1,1,0,0,0,1,1,1,1,1,0,1,0,0,0,1,1,0,0,0,1,1,1,1,1,0},
    {0,1,1,1,0,1,0,0,0,1,1,0,0,0,0,1,0,0,0,0,1,0,0,0,0,1,0,0,0,1,0,1,1,1,0},
    {1,1,1,1,0,1,0,0,0,1,1,0,0,0,1,1,0,0,0,1,1,0,0,0,1,1,0,0,0,1,1,1,1,1,0},
    {1,1,1,1,1,1,0,0,0,0,1,0,0,0,0,1,1,1,0,0,1,0,0,0,0,1,0,0,0,0,1,1,1,1,1},
    {1,1,1,1,1,1,0,0,0,0,1,0,0,0,0,1,1,1,0,0,1,0,0,0,0,1,0,0,0,0,1,0,0,0,0},
    {0,1,1,1,0,1,0,0,0,1,1,0,0,0,0,1,0,0,0,0,1,0,0,1,1,1,0,0,0,1,0,1,1,1,0},
    {1,0,0,0,1,1,0,0,0,1,1,0,0,0,1,1,1,1,1,1,1,0,0,0,1,1,0,0,0,1,1,0,0,0,1},
    {0,1,1,1,0,0,0,1,0,0,0,0,1,0,0,0,0,1,0,0,0,0,1,0,0,0,0,1,0,0,0,1,1,1,0},
    {0,0,0,0,1,0,0,0,0,1,0,0,0,0,1,0,0,0,0,1,1,0,0,0,1,1,0,0,0,1,0,1,1,1,0},
};

static const uint8_t NNET_OUT[MAXPATS][OUT_SIZE] = {
    {0,1,0,0,0,0,0,1},
    {0,1,0,0,0,0,1,0},
    {0,1,0,0,0,0,1,1},
    {0,1,0,0,0,1,0,0},
    {0,1,0,0,0,1,0,1},
    {0,1,0,0,0,1,1,0},
    {0,1,0,0,0,1,1,1},
    {0,1,0,0,1,0,0,0},
    {0,1,0,0,1,0,0,1},
    {0,1,0,0,1,0,1,0},
};

static double mid_wts[MID_SIZE][IN_SIZE];
static double out_wts[OUT_SIZE][MID_SIZE];
static double mid_out[MID_SIZE];
static double out_out[OUT_SIZE];
static double mid_error[MID_SIZE];
static double out_error[OUT_SIZE];
static double mid_wt_change[MID_SIZE][IN_SIZE];
static double out_wt_change[OUT_SIZE][MID_SIZE];
static double in_pats[MAXPATS][IN_SIZE];
static double out_pats[MAXPATS][OUT_SIZE];
static double tot_out_error[MAXPATS];
static double out_wt_cum_change[OUT_SIZE][MID_SIZE];
static double mid_wt_cum_change[MID_SIZE][IN_SIZE];
static double avg_out_error[MAXPATS];
static double worst_error;
static double average_error;
static int    iteration_count;
static int    numpats;
static int    learned;
static int    numpasses;

static void do_mid_forward(int patt) {
    for (int neurode = 0; neurode < MID_SIZE; neurode++) {
        double sum = 0.0;
        for (int i = 0; i < IN_SIZE; i++)
            sum += mid_wts[neurode][i] * in_pats[patt][i];
        mid_out[neurode] = 1.0 / (1.0 + nb_exp(-sum));
    }
}

static void do_out_forward(void) {
    for (int neurode = 0; neurode < OUT_SIZE; neurode++) {
        double sum = 0.0;
        for (int i = 0; i < MID_SIZE; i++)
            sum += out_wts[neurode][i] * mid_out[i];
        out_out[neurode] = 1.0 / (1.0 + nb_exp(-sum));
    }
}

static void do_forward_pass(int patt) {
    do_mid_forward(patt);
    do_out_forward();
}

static void do_out_error(int patt) {
    double tot_error = 0.0;
    double sum = 0.0;
    for (int neurode = 0; neurode < OUT_SIZE; neurode++) {
        out_error[neurode] = out_pats[patt][neurode] - out_out[neurode];
        double error = out_error[neurode];
        if (error < 0.0) {
            sum += -error;
            if (-error > tot_error) tot_error = -error;
        } else {
            sum += error;
            if (error > tot_error) tot_error = error;
        }
    }
    avg_out_error[patt] = sum / OUT_SIZE;
    tot_out_error[patt] = tot_error;
}

static void worst_pass_error(void) {
    double error = 0.0;
    double sum = 0.0;
    for (int i = 0; i < numpats; i++) {
        if (tot_out_error[i] > error) error = tot_out_error[i];
        sum += avg_out_error[i];
    }
    worst_error = error;
    average_error = sum / numpats;
}

static void do_mid_error(void) {
    for (int neurode = 0; neurode < MID_SIZE; neurode++) {
        double sum = 0.0;
        for (int i = 0; i < OUT_SIZE; i++)
            sum += out_wts[i][neurode] * out_error[i];
        mid_error[neurode] = mid_out[neurode] * (1.0 - mid_out[neurode]) * sum;
    }
}

static void adjust_out_wts(void) {
    double learn = BETA;
    double alph  = ALPHA;
    for (int neurode = 0; neurode < OUT_SIZE; neurode++) {
        for (int weight = 0; weight < MID_SIZE; weight++) {
            double delta = learn * out_error[neurode] * mid_out[weight];
            delta += alph * out_wt_change[neurode][weight];
            out_wts[neurode][weight] += delta;
            out_wt_cum_change[neurode][weight] += delta;
        }
    }
}

static void adjust_mid_wts(int patt) {
    double learn = BETA;
    double alph  = ALPHA;
    for (int neurode = 0; neurode < MID_SIZE; neurode++) {
        for (int weight = 0; weight < IN_SIZE; weight++) {
            double delta = learn * mid_error[neurode] * in_pats[patt][weight];
            delta += alph * mid_wt_change[neurode][weight];
            mid_wts[neurode][weight] += delta;
            mid_wt_cum_change[neurode][weight] += delta;
        }
    }
}

static void do_back_pass(int patt) {
    do_out_error(patt);
    do_mid_error();
    adjust_out_wts();
    adjust_mid_wts(patt);
}

static void move_wt_changes(void) {
    for (int i = 0; i < MID_SIZE; i++)
        for (int j = 0; j < IN_SIZE; j++) {
            mid_wt_change[i][j] = mid_wt_cum_change[i][j];
            mid_wt_cum_change[i][j] = 0.0;
        }
    for (int i = 0; i < OUT_SIZE; i++)
        for (int j = 0; j < MID_SIZE; j++) {
            out_wt_change[i][j] = out_wt_cum_change[i][j];
            out_wt_cum_change[i][j] = 0.0;
        }
}

static int check_out_error(void) {
    int result = T;
    int error  = F;
    worst_pass_error();
    for (int i = 0; i < numpats; i++) {
        if (worst_error >= STOP) result = F;
        if (tot_out_error[i] >= 16.0) error = T;
    }
    if (error == T) result = ERR;
    return result;
}

static void zero_changes(void) {
    for (int i = 0; i < MID_SIZE; i++)
        for (int j = 0; j < IN_SIZE; j++) {
            mid_wt_change[i][j] = 0.0;
            mid_wt_cum_change[i][j] = 0.0;
        }
    for (int i = 0; i < OUT_SIZE; i++)
        for (int j = 0; j < MID_SIZE; j++) {
            out_wt_change[i][j] = 0.0;
            out_wt_cum_change[i][j] = 0.0;
        }
}

static void randomize_wts(void) {
    for (int neurode = 0; neurode < MID_SIZE; neurode++) {
        for (int i = 0; i < IN_SIZE; i++) {
            double value = (double)nb_abs_randwc(100000u);
            value = value / 100000.0 - 0.5;
            mid_wts[neurode][i] = value / 2.0;
        }
    }
    for (int neurode = 0; neurode < OUT_SIZE; neurode++) {
        for (int i = 0; i < MID_SIZE; i++) {
            double value = (double)nb_abs_randwc(100000u);
            value = value / 10000.0 - 0.5; /* exact quirk from nbench1.c line 3713! */
            out_wts[neurode][i] = value / 2.0;
        }
    }
}

void bench_setup(void) {
    numpats = MAXPATS;
    for (int p = 0; p < numpats; p++) {
        for (int i = 0; i < IN_SIZE; i++) {
            double v = (double)NNET_IN[p][i];
            if (v >= 0.9) v = 0.9;
            if (v <= 0.1) v = 0.1;
            in_pats[p][i] = v;
        }
        for (int i = 0; i < OUT_SIZE; i++) {
            out_pats[p][i] = (double)NNET_OUT[p][i];
        }
    }
    nb_randnum(3);
}

void bench_kernel(void) {
    randomize_wts();
    zero_changes();
    iteration_count = 1;
    learned = F;
    numpasses = 0;
    while (learned == F) {
        for (int patt = 0; patt < numpats; patt++) {
            worst_error = 0.0;
            move_wt_changes();
            do_forward_pass(patt);
            do_back_pass(patt);
            iteration_count++;
        }
        numpasses++;
        learned = check_out_error();
    }
}

uint32_t bench_verify(void) {
    if (learned != T) return 0xDEAD0008u;
    uint32_t h = fnv_init();
    h = fnv_u32(h, (uint32_t)numpasses);
    h = fnv_u32(h, (uint32_t)iteration_count);
    for (int i = 0; i < MID_SIZE; i++)
        for (int j = 0; j < IN_SIZE; j++)
            h = fnv_f64(h, mid_wts[i][j]);
    for (int i = 0; i < OUT_SIZE; i++)
        for (int j = 0; j < MID_SIZE; j++)
            h = fnv_f64(h, out_wts[i][j]);
    return h;
}
