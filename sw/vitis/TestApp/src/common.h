#ifndef COMMON_H
#define COMMON_H
/*
 * Checks and results of the tests, as hw/src/sim/common/common.svh prints
 * them in simulation:
 *   Test #N: OK
 *   Test #N: FAILED, <name> was <value>, expected <value>
 *   Test #N-K: ..., for subtest K of test N, ended with subtest_end(); the
 *   test then ends with subtests_end() instead of test_end()
 *   TEST PASSED, when every test passed
 */

#include <stdint.h>

/* The number of the current test */
extern int testN;

/* Starts a new run of the suite, from test 1 */
void test_suite_start(void);

/* Compares a value with the expected one: name says what was read */
void check(const char *name, uint32_t got, uint32_t expected);

/* Ends the current test with its result, and goes to the next one */
void test_end(void);

/* Ends the current subtest with its result, and goes to the next one */
void subtest_end(void);

/* Ends a test made of subtests, and goes to the next test */
void subtests_end(void);

/* Prints the result of the whole suite */
void test_report(void);

#endif /* COMMON_H */
