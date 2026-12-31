#include <stdio.h>
#include <inttypes.h>
#include "common.h"

int testN = 1;
/* Number of the current subtest, 0 in a test without subtests */
static int subtestN = 0;
/* Tests and subtests that printed a result */
static int ended_tests = 0;
static int failed_tests = 0;
/* What failed in the current test, printed on the line of its result */
static char failures[256];
static size_t failures_len = 0;

void test_suite_start(void)
{
    testN = 1;
    subtestN = 0;
    ended_tests = 0;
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

/* Prints the result of a test or subtest, labelled N or N-K */
static void print_result(const char *label)
{
    if (failures_len == 0) {
        printf("Test #%s: OK\n", label);
    } else {
        printf("Test #%s: FAILED%s\n", label, failures);
        failed_tests++;
    }
    ended_tests++;
    failures[0] = '\0';
    failures_len = 0;
}

void test_end(void)
{
    char label[16];
    snprintf(label, sizeof(label), "%d", testN);
    print_result(label);
    testN++;
}

void subtest_end(void)
{
    char label[16];
    subtestN++;
    snprintf(label, sizeof(label), "%d-%d", testN, subtestN);
    print_result(label);
}

void subtests_end(void)
{
    subtestN = 0;
    testN++;
}

void test_report(void)
{
    if (failed_tests == 0) {
        printf("TEST PASSED\n");
    } else {
        printf("TEST FAILED: %d of %d tests failed\n", failed_tests, ended_tests);
    }
}
