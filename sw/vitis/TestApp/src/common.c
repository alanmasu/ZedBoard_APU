#include <stdio.h>
#include <inttypes.h>
#include "common.h"

int testN = 1;
static int failed_tests = 0;
/* What failed in the current test, printed on the line of its result */
static char failures[256];
static size_t failures_len = 0;

void test_suite_start(void)
{
    testN = 1;
    failed_tests = 0;
    failures[0] = '\0';
    failures_len = 0;
}

void check(const char *name, uint32_t got, uint32_t expected)
{
    if (got == expected || failures_len >= sizeof(failures)) {
        return;
    }
    failures_len += snprintf(failures + failures_len, sizeof(failures) - failures_len,
                             ", %s was 0x%08" PRIx32 ", expected 0x%08" PRIx32, name, got, expected);
}

void test_end(void)
{
    if (failures_len == 0) {
        printf("Test #%d: OK\n", testN);
    } else {
        printf("Test #%d: FAILED%s\n", testN, failures);
        failed_tests++;
    }
    failures[0] = '\0';
    failures_len = 0;
    testN++;
}

void test_report(void)
{
    if (failed_tests == 0) {
        printf("TEST PASSED\n");
    } else {
        printf("TEST FAILED: %d of %d tests failed\n", failed_tests, testN - 1);
    }
}
