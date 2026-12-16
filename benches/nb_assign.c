/* ============================================================================
 * nb_assign.c — Official BYTEmark / nbench 2.2.3 Assignment (Test 5, MEM)
 * Exact port of LoadAssign / Assignment from nbench1.c
 * (101 x 101 cost matrix, 1 array, K6-233 baseline = 1.0132 iter/s)
 * ============================================================================ */
#include "common/crt_lib.h"

#define ASSIGNROWS 101
#define ASSIGNCOLS 101
#define MAXPOSLONG 0x7FFFFFFFL

static int32_t tableau[ASSIGNROWS][ASSIGNCOLS];
static int16_t assignedtableau[ASSIGNROWS][ASSIGNCOLS];

static void calc_minimum_costs(int32_t tab[][ASSIGNCOLS]) {
    for (int i = 0; i < ASSIGNROWS; i++) {
        int32_t currentmin = MAXPOSLONG;
        for (int j = 0; j < ASSIGNCOLS; j++)
            if (tab[i][j] < currentmin) currentmin = tab[i][j];
        for (int j = 0; j < ASSIGNCOLS; j++)
            tab[i][j] -= currentmin;
    }
    for (int j = 0; j < ASSIGNCOLS; j++) {
        int32_t currentmin = MAXPOSLONG;
        for (int i = 0; i < ASSIGNROWS; i++)
            if (tab[i][j] < currentmin) currentmin = tab[i][j];
        if (currentmin != 0)
            for (int i = 0; i < ASSIGNROWS; i++)
                tab[i][j] -= currentmin;
    }
}

static int first_assignments(int32_t tab[][ASSIGNCOLS], int16_t asgn[][ASSIGNCOLS]) {
    int selected = 0;
    for (int i = 0; i < ASSIGNROWS; i++)
        for (int j = 0; j < ASSIGNCOLS; j++)
            asgn[i][j] = 0;

    int totnumassigns = 0;
    int numassigns;
    do {
        numassigns = 0;
        for (int i = 0; i < ASSIGNROWS; i++) {
            int numzeros = 0;
            for (int j = 0; j < ASSIGNCOLS; j++) {
                if (tab[i][j] == 0 && asgn[i][j] == 0) {
                    numzeros++;
                    selected = j;
                }
            }
            if (numzeros == 1) {
                numassigns++;
                totnumassigns++;
                asgn[i][selected] = 1;
                for (int k = 0; k < ASSIGNROWS; k++)
                    if (k != i && tab[k][selected] == 0) asgn[k][selected] = 2;
            }
        }
        for (int j = 0; j < ASSIGNCOLS; j++) {
            int numzeros = 0;
            for (int i = 0; i < ASSIGNROWS; i++) {
                if (tab[i][j] == 0 && asgn[i][j] == 0) {
                    numzeros++;
                    selected = i;
                }
            }
            if (numzeros == 1) {
                numassigns++;
                totnumassigns++;
                asgn[selected][j] = 1;
                for (int k = 0; k < ASSIGNCOLS; k++)
                    if (k != j && tab[selected][k] == 0) asgn[selected][k] = 2;
            }
        }
    } while (numassigns != 0);

    if (totnumassigns == ASSIGNROWS) return totnumassigns;

    for (int i = 0; i < ASSIGNROWS; i++) {
        selected = -1;
        for (int j = 0; j < ASSIGNCOLS; j++) {
            if (tab[i][j] == 0 && asgn[i][j] == 0) {
                selected = j;
                break;
            }
        }
        if (selected != -1) {
            asgn[i][selected] = 1;
            totnumassigns++;
            for (int k = 0; k < ASSIGNCOLS; k++)
                if (k != selected && tab[i][k] == 0) asgn[i][k] = 2;
            for (int k = 0; k < ASSIGNROWS; k++)
                if (k != i && tab[k][selected] == 0) asgn[k][selected] = 2;
        }
    }
    return totnumassigns;
}

static void second_assignments(int32_t tab[][ASSIGNCOLS], int16_t asgn[][ASSIGNCOLS]) {
    int16_t linesrow[ASSIGNROWS];
    int16_t linescol[ASSIGNCOLS];
    for (int i = 0; i < ASSIGNROWS; i++) linesrow[i] = 0;
    for (int i = 0; i < ASSIGNCOLS; i++) linescol[i] = 0;

    for (int i = 0; i < ASSIGNROWS; i++) {
        int numassigns = 0;
        for (int j = 0; j < ASSIGNCOLS; j++) {
            if (asgn[i][j] == 1) { numassigns++; break; }
        }
        if (numassigns == 0) linesrow[i] = 1;
    }

    int newrows;
    do {
        newrows = 0;
        for (int i = 0; i < ASSIGNROWS; i++) {
            if (linesrow[i] == 1) {
                for (int j = 0; j < ASSIGNCOLS; j++)
                    if (tab[i][j] == 0) linescol[j] = 1;
            }
        }
        for (int j = 0; j < ASSIGNCOLS; j++) {
            if (linescol[j] == 1) {
                for (int i = 0; i < ASSIGNROWS; i++) {
                    if (asgn[i][j] == 1 && linesrow[i] != 1) {
                        linesrow[i] = 1;
                        newrows++;
                    }
                }
            }
        }
    } while (newrows != 0);

    int32_t smallest = MAXPOSLONG;
    for (int i = 0; i < ASSIGNROWS; i++)
        if (linesrow[i] != 0)
            for (int j = 0; j < ASSIGNCOLS; j++)
                if (linescol[j] != 1 && tab[i][j] < smallest)
                    smallest = tab[i][j];

    for (int i = 0; i < ASSIGNROWS; i++)
        if (linesrow[i] != 0)
            for (int j = 0; j < ASSIGNCOLS; j++)
                if (linescol[j] != 1)
                    tab[i][j] -= smallest;

    for (int i = 0; i < ASSIGNROWS; i++)
        if (linesrow[i] == 0)
            for (int j = 0; j < ASSIGNCOLS; j++)
                if (linescol[j] == 1)
                    tab[i][j] += smallest;
}

void bench_setup(void) {
    nb_randnum(13);
    for (int i = 0; i < ASSIGNROWS; i++)
        for (int j = 0; j < ASSIGNCOLS; j++)
            tableau[i][j] = (int32_t)nb_abs_randwc(5000000u);
}

void bench_kernel(void) {
    calc_minimum_costs(tableau);
    while (first_assignments(tableau, assignedtableau) != ASSIGNROWS) {
        second_assignments(tableau, assignedtableau);
    }
}

uint32_t bench_verify(void) {
    int col_cnt[ASSIGNCOLS];
    for (int j = 0; j < ASSIGNCOLS; j++) col_cnt[j] = 0;
    uint32_t h = fnv_init();
    for (int i = 0; i < ASSIGNROWS; i++) {
        int rcnt = 0;
        for (int j = 0; j < ASSIGNCOLS; j++) {
            if (assignedtableau[i][j] == 1) {
                rcnt++;
                col_cnt[j]++;
                h = fnv_u32(h, (uint32_t)(i * 256 + j));
            }
            h = fnv_u32(h, (uint32_t)tableau[i][j]);
        }
        if (rcnt != 1) return 0xDEAD0005u;
    }
    for (int j = 0; j < ASSIGNCOLS; j++) {
        if (col_cnt[j] != 1) return 0xDEAD0006u;
    }
    return h;
}
