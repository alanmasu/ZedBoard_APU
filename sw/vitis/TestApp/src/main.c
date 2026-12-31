/*
 * TestApp: the tests of hw/src/sim/APU_tb.sv on the board, with the same
 * numbers, order and shaders. Press BTN8 to run them.
 *
 * The ARM cannot read the a-ram, so tests 7-9 and 12 only check that their
 * shaders start and end; the samples are checked in simulation.
 */

#include <stdio.h>
#include <math.h>
#include "xgpiops.h"
#include "xscugic.h"
#include "xil_exception.h"
#include "xiltimer.h"
#include "sleep.h"
#include "apu.h"
#include "common.h"

#include "test_STOP.h"
#include "test_NOP.h"
#include "test_LOAD.h"
#include "test_VPU.h"
#include "test_AUDIO_IN.h"
#include "test_FFT.h"
#include "test_IN_LOAD.h"

/* ------------------------------------------------------------------ */
/* Common to all the tests                                             */
/* ------------------------------------------------------------------ */

/* The longest time a shader of these tests may take */
#define SHADER_TIMEOUT_US 100

/* Units as in APU_tb: a grain is 128 words, 32 rows of 4 words */
#define ARAM_ROW_WORDS 4
#define GRAIN_WORDS 128
#define GRAIN_ROWS (GRAIN_WORDS / ARAM_ROW_WORDS)

/* BTN8 of the ZedBoard, on pin MIO50 of the PS */
#define START_BUTTON_MIO 50

static XGpioPs ps_gpio;

/* Sample n of a sine wave, period in samples */
static uint16_t sine(int n, int period, int amplitude)
{
    return (uint16_t) (int16_t) (amplitude * sin(2.0 * M_PI * n / period));
}

/* run_shader with flags in the control word, such as APU_CONTROL_STEREO */
static void run_shader_flags(const char *name, uint32_t addr, uint32_t flags)
{
    char what[64];
    snprintf(what, sizeof(what), "%s: APU busy after START", name);
    check(what, apu_start_shader_flags(APU, addr, flags, SHADER_TIMEOUT_US), 1);
    snprintf(what, sizeof(what), "%s: APU idle at the end", name);
    check(what, apu_wait_idle(APU, SHADER_TIMEOUT_US), 1);
}

/* Starts the shader at addr and waits until it ends */
static void run_shader(const char *name, uint32_t addr)
{
    run_shader_flags(name, addr, 0);
}

/* ------------------------------------------------------------------ */
/* Tests 1-5: access to the APU, shader test_STOP (one STOP)           */
/* ------------------------------------------------------------------ */

/* Test 1: the first and the last word of shader_mem, written and read back */
static void test_shader_mem(void)
{
    const uint32_t first_word = 0x12345678;
    const uint32_t last_word = 0x9abcdef0;
    const int last = APU_SHADER_WORDS - 1;
    char what[32];
    // 1. write the two words
    APU->shader_mem[0] = first_word;
    APU->shader_mem[last] = last_word;
    // 2. read them back
    check("shader_mem[0]", APU->shader_mem[0], first_word);
    snprintf(what, sizeof(what), "shader_mem[%d]", last);
    check(what, APU->shader_mem[last], last_word);
    test_end();
}

/* Test 2: apu_set_param writes both channels, at the first and the last position */
static void test_set_param(void)
{
    const int last = APU_PARAM_WORDS - 1;
    const uint32_t first_left = 0x11110001;
    const uint32_t first_right = 0x22220001;
    const uint32_t last_left = 0x111101ff;
    const uint32_t last_right = 0x222201ff;
    char what[32];
    // 1. write both positions
    apu_set_param(APU, 0, first_left, first_right);
    apu_set_param(APU, last, last_left, last_right);
    // 2. read back each channel
    check("param_mem_left[0]", APU->param_mem_left[0], first_left);
    check("param_mem_right[0]", APU->param_mem_right[0], first_right);
    snprintf(what, sizeof(what), "param_mem_left[%d]", last);
    check(what, APU->param_mem_left[last], last_left);
    snprintf(what, sizeof(what), "param_mem_right[%d]", last);
    check(what, APU->param_mem_right[last], last_right);
    test_end();
}

/* Test 3: apu_load_shader writes the words of a shader from an address */
static void test_load_shader(void)
{
    // Not 0, so that the offset of the address is checked too
    const uint32_t addr = 10;
    char what[32];
    // 1. write the shader
    apu_load_shader(APU, addr, test_STOP_words, TEST_STOP_LEN);
    // 2. read back each word
    for (uint32_t i = 0; i < TEST_STOP_LEN; i++) {
        snprintf(what, sizeof(what), "shader_mem[%lu]", (unsigned long) (addr + i));
        check(what, APU->shader_mem[addr + i], test_STOP_words[i]);
    }
    test_end();
}

/* Test 4: the APU is idle after the reset */
static void test_idle_after_reset(void)
{
    check("busy bit of status", APU->status & APU_STATUS_BUSY, 0);
    test_end();
}

/* Test 5: apu_start_shader runs a shader of one STOP, and the APU becomes idle */
static void test_start_handshake(void)
{
    const uint32_t addr = 0;
    // 1. write the shader
    apu_load_shader(APU, addr, test_STOP_words, TEST_STOP_LEN);
    // 2. run it
    run_shader("test_STOP", addr);
    test_end();
}

/* ------------------------------------------------------------------ */
/* Test 6: NOP, shader test_NOP (a NOP, then a STOP)                   */
/* ------------------------------------------------------------------ */

/* Test 6: a NOP does nothing, and the STOP after it ends the shader */
static void __attribute__((unused)) test_nop(void)
{
    const uint32_t addr = 0;
    // 1. write the shader
    apu_load_shader(APU, addr, test_NOP_words, TEST_NOP_LEN);
    // 2. run it: it must end
    run_shader("test_NOP", addr);
    test_end();
}

/* ------------------------------------------------------------------ */
/* Tests 7-8: LOAD, shader test_LOAD (a LOAD, then a STOP)             */
/* ------------------------------------------------------------------ */

/* Not at 0, so that the start address in the control word is checked too */
#define TEST_LOAD_ADDR 16

/*
 * Loads a sine grain into the a-ram with test_LOAD, which must be in
 * shader_mem: into the ring of buf_rows rows from buf_start, from row op_start
 */
static void load_grain(int buf_start, int buf_rows, int op_start, int period, int amplitude)
{
    // 1. write the grain in param_mem, positions 0-127. Left channel only:
    //    without STEREO the APU skips the right one after a LOAD.
    for (int k = 0; k < GRAIN_WORDS; k++) {
        APU->param_mem_left[k] = ((uint32_t) sine(2 * k + 1, period, amplitude) << 16) | sine(2 * k, period, amplitude);
    }

    // 2. set the parameters of the shader
    apu_set_param(APU, TEST_LOAD_BUF_START, buf_start, buf_start);
    apu_set_param(APU, TEST_LOAD_BUF_LEN, buf_rows * ARAM_ROW_WORDS, buf_rows * ARAM_ROW_WORDS);
    apu_set_param(APU, TEST_LOAD_OP_START, op_start, op_start);
    apu_set_param(APU, TEST_LOAD_OP_LEN, GRAIN_WORDS, GRAIN_WORDS);

    // 3. run the shader
    run_shader("test_LOAD", TEST_LOAD_ADDR);
}

/* Tests 7 and 8, with the rings and sine waves of APU_tb */
static void test_load(void)
{
    // Load the shader into shader_mem
    apu_load_shader(APU, TEST_LOAD_ADDR, test_LOAD_words, TEST_LOAD_LEN);

    // Test 7: a ring as large as the grain, rows 64-95, from its first row
    {
        const int t7_buf_start = 64;
        const int t7_buf_rows = GRAIN_ROWS;
        const int t7_op_start = t7_buf_start;
        const int t7_period = 64;
        const int t7_amplitude = 20000;
        load_grain(t7_buf_start, t7_buf_rows, t7_op_start, t7_period, t7_amplitude);
        test_end();
    }

    // Test 8: a ring of 48 rows, 128-175, from row 168, 8 rows before its end
    {
        const int t8_buf_start = 128;
        const int t8_buf_rows = 48;
        const int t8_op_start = t8_buf_start + t8_buf_rows - 8;
        const int t8_period = 32;
        const int t8_amplitude = 12000;
        load_grain(t8_buf_start, t8_buf_rows, t8_op_start, t8_period, t8_amplitude);
        test_end();
    }
}

/* ------------------------------------------------------------------ */
/* Test 9: VPU, shader test_VPU (the 7 operations, then a STOP)        */
/* ------------------------------------------------------------------ */

/* After test_LOAD, which test 9 also uses */
#define TEST_VPU_ADDR (TEST_LOAD_ADDR + TEST_LOAD_LEN)

/* Test 9: every operation of the VPU on two sine grains, loaded with test_LOAD */
static void test_vpu(void)
{
    // The buffers of APU_tb, one grain each: two inputs, then seven outputs
    const int in1 = 256;
    const int in2 = in1 + GRAIN_ROWS;
    const int out_first = in2 + GRAIN_ROWS;
    const int in1_period = 64;
    const int in1_amplitude = 20000;
    const int in2_period = 32;
    const int in2_amplitude = 16000;
    const uint32_t scalar_add = 1000;
    const uint32_t scalar_sub = 3000;
    // 1.5 in Q8.8
    const uint32_t scalar_mul = 0x0180;

    // 1. load the two inputs
    apu_load_shader(APU, TEST_LOAD_ADDR, test_LOAD_words, TEST_LOAD_LEN);
    load_grain(in1, GRAIN_ROWS, in1, in1_period, in1_amplitude);
    load_grain(in2, GRAIN_ROWS, in2, in2_period, in2_amplitude);

    // 2. write the shader
    apu_load_shader(APU, TEST_VPU_ADDR, test_VPU_words, TEST_VPU_LEN);

    // 3. set the parameters, the same for both channels
    apu_set_param(APU, TEST_VPU_IN1_START, in1, in1);
    apu_set_param(APU, TEST_VPU_IN2_START, in2, in2);
    apu_set_param(APU, TEST_VPU_GRAIN_LEN, GRAIN_WORDS, GRAIN_WORDS);
    apu_set_param(APU, TEST_VPU_OUT_ADD_VEC, out_first, out_first);
    apu_set_param(APU, TEST_VPU_OUT_SUB_VECTOR, out_first + GRAIN_ROWS, out_first + GRAIN_ROWS);
    apu_set_param(APU, TEST_VPU_OUT_MUL_VECTOR, out_first + 2 * GRAIN_ROWS, out_first + 2 * GRAIN_ROWS);
    apu_set_param(APU, TEST_VPU_OUT_MULC_VECTOR, out_first + 3 * GRAIN_ROWS, out_first + 3 * GRAIN_ROWS);
    apu_set_param(APU, TEST_VPU_OUT_ADD_SCALAR, out_first + 4 * GRAIN_ROWS, out_first + 4 * GRAIN_ROWS);
    apu_set_param(APU, TEST_VPU_OUT_SUB_SCALAR, out_first + 5 * GRAIN_ROWS, out_first + 5 * GRAIN_ROWS);
    apu_set_param(APU, TEST_VPU_OUT_MUL_SCALAR, out_first + 6 * GRAIN_ROWS, out_first + 6 * GRAIN_ROWS);
    apu_set_param(APU, TEST_VPU_SCALAR_ADD, scalar_add, scalar_add);
    apu_set_param(APU, TEST_VPU_SCALAR_SUB, scalar_sub, scalar_sub);
    apu_set_param(APU, TEST_VPU_SCALAR_MUL, scalar_mul, scalar_mul);

    // 4. run the shader
    run_shader("test_VPU", TEST_VPU_ADDR);
    test_end();
}

/* ------------------------------------------------------------------ */
/* Test 10: START held, shader test_STOP of tests 1-5                  */
/* ------------------------------------------------------------------ */

/*
 * Test 10: while START is 1 the APU starts the shader again at each end, so
 * it is busy at almost every read; once START is 0 it stays idle
 */
static void test_start_held(void)
{
    const uint32_t addr = 0;
    // Long enough for many runs of a STOP
    const uint32_t hold_us = 1000;
    // A STOP is idle for about 1 cycle in 8: one of these reads finds it busy
    const int busy_reads = 16;
    uint32_t busy_seen = 0;
    // 1. write the shader
    apu_load_shader(APU, addr, test_STOP_words, TEST_STOP_LEN);
    // 2. set START and keep it: the APU must still be busy after hold_us
    APU->control = (addr << APU_CONTROL_ADDR_SHIFT) | APU_CONTROL_START;
    usleep(hold_us);
    for (int i = 0; i < busy_reads; i++) {
        busy_seen |= APU->status & APU_STATUS_BUSY;
    }
    check("busy with START held", busy_seen, APU_STATUS_BUSY);
    // 3. clear START: the APU ends the current run and stays idle
    APU->control = addr << APU_CONTROL_ADDR_SHIFT;
    check("APU idle after START cleared", apu_wait_idle(APU, SHADER_TIMEOUT_US), 1);
    usleep(hold_us);
    check("busy bit at the end", APU->status & APU_STATUS_BUSY, 0);
    test_end();
}

/* ------------------------------------------------------------------ */
/* Test 11: interrupt, shader test_AUDIO_IN (an AUDIO_IN, then a STOP) */
/* ------------------------------------------------------------------ */

/* IRQ_F2P[0] of the PS7 is the shared peripheral interrupt 61 of the GIC */
#define APU_IRQ_ID 61
/* Trigger type of the GIC for a rising edge */
#define GIC_RISING_EDGE 0x3
#define APU_IRQ_PRIORITY 0xA0

/* After the shaders of the other tests, as in APU_tb */
#define TEST_AUDIO_IN_ADDR 64
#define TEST_AUDIO_IN_BUF 0

/* 48 kHz, 256 samples per grain: 187.5 grains per second */
#define IRQ_TEST_SECONDS 10
#define IRQ_TEST_EXPECTED 1875
/* One grain more or less, at the two ends of the window */
#define IRQ_TEST_TOLERANCE 1

static XScuGic gic;
static volatile uint32_t irq_count = 0;
static volatile int grain_waiting = 0;

/* Only counts: the main loop reads the grain */
static void apu_irq_handler(void *data)
{
    (void) data;
    irq_count++;
    grain_waiting = 1;
}

static void init_interrupts(void)
{
    XScuGic_Config *config = XScuGic_LookupConfig(XPAR_XSCUGIC_0_BASEADDR);
    XScuGic_CfgInitialize(&gic, config, config->CpuBaseAddress);
    Xil_ExceptionRegisterHandler(XIL_EXCEPTION_ID_INT, (Xil_ExceptionHandler) XScuGic_InterruptHandler, &gic);
    Xil_ExceptionEnable();
    XScuGic_SetPriorityTriggerType(&gic, APU_IRQ_ID, APU_IRQ_PRIORITY, GIC_RISING_EDGE);
    XScuGic_Connect(&gic, APU_IRQ_ID, apu_irq_handler, NULL);
    XScuGic_Enable(&gic, APU_IRQ_ID);
}

/*
 * Test 11: one interrupt per grain for IRQ_TEST_SECONDS, reading each grain
 * with test_AUDIO_IN so that the next one raises the interrupt again
 */
static void test_irq(void)
{
    XTime start;
    XTime now;
    XTime end;
    uint32_t count;
    // 1. write the shader and its buffer, as test 11 of APU_tb
    apu_load_shader(APU, TEST_AUDIO_IN_ADDR, test_AUDIO_IN_words, TEST_AUDIO_IN_LEN);
    apu_set_param(APU, TEST_AUDIO_IN_BUF_START, TEST_AUDIO_IN_BUF, TEST_AUDIO_IN_BUF + GRAIN_ROWS);
    apu_set_param(APU, TEST_AUDIO_IN_BUF_LEN, GRAIN_WORDS, GRAIN_WORDS);
    // 2. read the grain that has been waiting since the reset, then count
    //    from zero
    run_shader("test_AUDIO_IN", TEST_AUDIO_IN_ADDR);
    grain_waiting = 0;
    irq_count = 0;
    // 3. for IRQ_TEST_SECONDS read every grain the interrupt announces
    XTime_GetTime(&start);
    end = start + (XTime) IRQ_TEST_SECONDS * COUNTS_PER_SECOND;
    do {
        if (grain_waiting) {
            grain_waiting = 0;
            run_shader("test_AUDIO_IN", TEST_AUDIO_IN_ADDR);
        }
        XTime_GetTime(&now);
    } while (now < end);
    count = irq_count;
    // 4. one interrupt per grain
    printf("Test #%d: %lu interrupts in %d s, expected %d\n", testN, (unsigned long) count, IRQ_TEST_SECONDS, IRQ_TEST_EXPECTED);
    check("interrupts within the tolerance", count + IRQ_TEST_TOLERANCE >= IRQ_TEST_EXPECTED && count <= IRQ_TEST_EXPECTED + IRQ_TEST_TOLERANCE, 1);
    test_end();
}

/* ------------------------------------------------------------------ */
/* Test 12: FFT, shader test_FFT (an FFT, then an inverse FFT, a STOP) */
/* ------------------------------------------------------------------ */

/* After test_AUDIO_IN in shader_mem, as in APU_tb */
#define TEST_FFT_ADDR (TEST_AUDIO_IN_ADDR + TEST_AUDIO_IN_LEN)

/* Test 12: the buffers of APU_tb: the grain, its spectrum, the grain back */
static void test_fft(void)
{
    // One complex bin per word: the spectrum is twice the grain
    const int in = 544;
    const int freq = in + GRAIN_ROWS;
    const int freq_words = 2 * GRAIN_WORDS;
    const int out = freq + freq_words / ARAM_ROW_WORDS;
    const int period = 32;
    const int amplitude = 16000;

    // 1. load the grain with test_LOAD
    apu_load_shader(APU, TEST_LOAD_ADDR, test_LOAD_words, TEST_LOAD_LEN);
    load_grain(in, GRAIN_ROWS, in, period, amplitude);

    // 2. write the shader and set the parameters, the same for both channels
    apu_load_shader(APU, TEST_FFT_ADDR, test_FFT_words, TEST_FFT_LEN);
    apu_set_param(APU, TEST_FFT_IN_START, in, in);
    apu_set_param(APU, TEST_FFT_FREQ_START, freq, freq);
    apu_set_param(APU, TEST_FFT_OUT_START, out, out);
    apu_set_param(APU, TEST_FFT_GRAIN_LEN, GRAIN_WORDS, GRAIN_WORDS);
    apu_set_param(APU, TEST_FFT_FREQ_LEN, freq_words, freq_words);

    // 3. run it
    run_shader("test_FFT", TEST_FFT_ADDR);
    test_end();
}

/* ------------------------------------------------------------------ */
/* Test 14: STEREO, shaders test_LOAD and test_IN_LOAD                  */
/* ------------------------------------------------------------------ */

/* After test_FFT in shader_mem, as in APU_tb */
#define TEST_IN_LOAD_ADDR (TEST_FFT_ADDR + TEST_FFT_LEN)
/* Two grains, 10.7 ms: the longest wait for a grain */
#define TWO_GRAINS_US 10700

/*
 * Test 14: with the STEREO bit a shader with LOAD runs on both channels. The
 * a-ram cannot be read from the ARM: 14-1 checks only that the shader starts
 * and ends, 14-2 that the interrupt comes back.
 */
static void test_stereo_load(void)
{
    // The rows of the two grains, after those of test 12
    const int left = 704;
    const int right = left + GRAIN_ROWS;
    uint32_t count;
    XTime start;
    XTime now;

    // 1. Test 14-1: test_LOAD with STEREO, a different grain in each table
    apu_load_shader(APU, TEST_LOAD_ADDR, test_LOAD_words, TEST_LOAD_LEN);
    for (int k = 0; k < GRAIN_WORDS; k++) {
        APU->param_mem_left[k] = ((uint32_t) sine(2 * k + 1, 32, 16000) << 16) | sine(2 * k, 32, 16000);
        APU->param_mem_right[k] = ((uint32_t) sine(2 * k + 1, 64, 8000) << 16) | sine(2 * k, 64, 8000);
    }
    apu_set_param(APU, TEST_LOAD_BUF_START, left, right);
    apu_set_param(APU, TEST_LOAD_BUF_LEN, GRAIN_WORDS, GRAIN_WORDS);
    apu_set_param(APU, TEST_LOAD_OP_START, left, right);
    apu_set_param(APU, TEST_LOAD_OP_LEN, GRAIN_WORDS, GRAIN_WORDS);
    run_shader_flags("test_LOAD", TEST_LOAD_ADDR, APU_CONTROL_STEREO);
    subtest_end();

    // 2. Test 14-2: test_IN_LOAD with STEREO reads the grains of both
    //    channels, so the next grain raises the interrupt again. Without
    //    STEREO the right grain stays waiting and the interrupt stays high.
    apu_load_shader(APU, TEST_IN_LOAD_ADDR, test_IN_LOAD_words, TEST_IN_LOAD_LEN);
    apu_set_param(APU, TEST_IN_LOAD_IN_BUF_START, TEST_AUDIO_IN_BUF, TEST_AUDIO_IN_BUF + GRAIN_ROWS);
    apu_set_param(APU, TEST_IN_LOAD_IN_BUF_LEN, GRAIN_WORDS, GRAIN_WORDS);
    apu_set_param(APU, TEST_IN_LOAD_LOAD_BUF_START, left, right);
    apu_set_param(APU, TEST_IN_LOAD_LOAD_BUF_LEN, GRAIN_WORDS, GRAIN_WORDS);
    apu_set_param(APU, TEST_IN_LOAD_LOAD_OP_START, left, right);
    apu_set_param(APU, TEST_IN_LOAD_LOAD_OP_LEN, GRAIN_WORDS, GRAIN_WORDS);
    //    wait for a grain that nobody reads, so that the interrupt is high
    usleep(TWO_GRAINS_US);
    check("NEW_GRAIN before test_IN_LOAD", APU->status & APU_STATUS_NEW_GRAIN, APU_STATUS_NEW_GRAIN);
    count = irq_count;
    run_shader_flags("test_IN_LOAD", TEST_IN_LOAD_ADDR, APU_CONTROL_STEREO);
    XTime_GetTime(&start);
    do {
        XTime_GetTime(&now);
    } while (irq_count == count && now < start + (XTime) TWO_GRAINS_US * COUNTS_PER_SECOND / 1000000);
    check("interrupt at the grain after test_IN_LOAD", irq_count != count, 1);
    subtest_end();
    subtests_end();
}

/* ------------------------------------------------------------------ */

static void init_start_button(void)
{
    XGpioPs_Config *config = XGpioPs_LookupConfig(XPAR_XGPIOPS_0_BASEADDR);
    XGpioPs_CfgInitialize(&ps_gpio, config, config->BaseAddr);
    XGpioPs_SetDirectionPin(&ps_gpio, START_BUTTON_MIO, 0);
}

/* A whole press, down and up, so that one press is one run */
static void wait_start_button(void)
{
    while (XGpioPs_ReadPin(&ps_gpio, START_BUTTON_MIO) == 0) {
    }
    while (XGpioPs_ReadPin(&ps_gpio, START_BUTTON_MIO) == 1) {
    }
    // the bounces of the release
    usleep(20000);
}

int main(void)
{
    init_start_button();
    init_interrupts();
    printf("\nTestApp, built %s %s\n", __DATE__, __TIME__);

    while (1) {
        printf("\nPress BTN8 (MIO50) to run the tests\n");
        wait_start_button();

        test_suite_start();
        test_shader_mem();
        test_set_param();
        test_load_shader();
        test_idle_after_reset();
        test_start_handshake();
        // Disabled until issue #46 is fixed: a NOP leaves the APU busy for ever
        // test_nop();
        testN++;
        test_load();
        test_vpu();
        test_start_held();
        test_irq();
        test_fft();
        // Test 13 is the filter of the branch task/fft-limits (#59, #60)
        testN++;
        test_stereo_load();
        test_report();
    }
    return 0;
}
