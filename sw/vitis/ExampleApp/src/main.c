/*
 * ExampleApp: the firmware of the APU authors (software/firmware/main/src/
 * main.c, run by their RISC-V) on the ARM, bare metal. Changes:
 * - UART and interrupt with the Xilinx drivers of the PS, and the names of
 *   sw/lib/apu and of out/shaders/examples;
 * - the PL has no AXI GPIO yet: the code of switches and LEDs is commented
 *   out and the UART menu is always on;
 * - the IR upload is not called: no mode reads the IR;
 * - the global timer is started, for the timeouts of sw/lib/apu;
 * - one interrupt per grain instead of polling the status;
 * - each shader runs to its end before the next parameters are written,
 *   because the shaders share param_mem;
 * - the volume goes only to the shader of the current mode;
 * - a Mix mode: Line In plus the tone of Synth in place of a file grain,
 *   each with its own volume;
 * - Keys loads its notes on both channels, into rows of their own, because
 *   keys_add runs on both and added every note but the first twice,
 *   and with 18 dB less gain, because the sum of the notes clips;
 * - printf instead of printuart.
 */

#include <stdio.h>
#include "xparameters.h"
#include "xscugic.h"
#include "xil_exception.h"
#include "xil_io.h"
#include "xiltimer.h"
#include "xuartps_hw.h"
#include "apu.h"
// #include <gpio.h>
#include "example_volume.h"
#include "example_synth_drain.h"
#include "example_synth_load.h"
#include "example_synth_play.h"
#include "example_ampmod_in.h"
#include "example_ampmod_load.h"
#include "example_ampmod_process.h"
#include "example_delay.h"
#include "example_keys_add.h"
#include "example_mix.h"

// #define GPIO ((gpio_t*) 0x00029000) //base address of GPIO peripheral

// ---- ARM platform ----

// The original returns once the shader has started: this one waits for its end
#define SHADER_TIMEOUT_US 1000

static void apu_run_shader(apu_t* apu, uint32_t addr) {
    apu_start_shader(apu, addr, SHADER_TIMEOUT_US);
    apu_wait_idle(apu, SHADER_TIMEOUT_US);
}

// without STEREO a shader with LOAD skips the right channel
static void apu_run_shader_stereo(apu_t* apu, uint32_t addr) {
    apu_start_shader_flags(apu, addr, APU_CONTROL_STEREO, SHADER_TIMEOUT_US);
    apu_wait_idle(apu, SHADER_TIMEOUT_US);
}

// little endian, as ir_protocol.py sends it
static uint32_t uart_read_word(void) {
    uint32_t b0 = XUartPs_RecvByte(STDIN_BASEADDRESS);
    uint32_t b1 = XUartPs_RecvByte(STDIN_BASEADDRESS);
    uint32_t b2 = XUartPs_RecvByte(STDIN_BASEADDRESS);
    uint32_t b3 = XUartPs_RecvByte(STDIN_BASEADDRESS);
    return b0 | (b1 << 8) | (b2 << 16) | (b3 << 24);
}

// IRQ_F2P[0] of the PS7 is the shared peripheral interrupt 61 of the GIC
#define APU_IRQ_ID 61
#define GIC_RISING_EDGE 0x3
#define APU_IRQ_PRIORITY 0xA0

// The global timer of XTime, for the timeouts of sw/lib/apu: the FSBL starts
// it when the board boots from the SD, but not when Vitis loads the app
// through JTAG
#define GLOBAL_TIMER_CONTROL 0xF8F00208
#define GLOBAL_TIMER_ENABLE 0x1

static XScuGic gic;
// set by the interrupt of each grain, cleared when the grain is processed
static volatile int grain_waiting = 0;

static void apu_irq_handler(void* data) {
    (void) data;
    grain_waiting = 1;
}

static void init_board(void) {
    XScuGic_Config* gic_config = XScuGic_LookupConfig(XPAR_XSCUGIC_0_BASEADDR);
    Xil_Out32(GLOBAL_TIMER_CONTROL, Xil_In32(GLOBAL_TIMER_CONTROL) | GLOBAL_TIMER_ENABLE);

    XScuGic_CfgInitialize(&gic, gic_config, gic_config->CpuBaseAddress);
    Xil_ExceptionRegisterHandler(XIL_EXCEPTION_ID_INT, (Xil_ExceptionHandler) XScuGic_InterruptHandler, &gic);
    Xil_ExceptionEnable();
    XScuGic_SetPriorityTriggerType(&gic, APU_IRQ_ID, APU_IRQ_PRIORITY, GIC_RISING_EDGE);
    XScuGic_Connect(&gic, APU_IRQ_ID, apu_irq_handler, NULL);
    XScuGic_Enable(&gic, APU_IRQ_ID);
}

// ---- The firmware of the authors ----


#define GRAIN_ROWS 128 // 256 samples / 2 samples-per-row

typedef struct {
    const char* name;
    void (*on_select)(void);        // re-applies this mode's constant params
    void (*on_grain)(void);         // called once per new grain; NULL = silent (Off mode)
    void (*apply_number)(int x10);  // handles a typed numeric value; NULL = no numeric entry
    void (*print_value)(void);      // prints the mode's current adjustable value; NULL = none
    const char* number_hint;        // shown on an invalid typed value; NULL = no numeric entry
    int (*handle_key)(char c);      // mode-specific key, returns 1 if consumed; NULL = none
    const char* help;               // the commands of this mode, one per line; NULL = none
} demo_mode_t;


// Passthrough runs volume.shader.
#define PASSTHROUGH_SHADER_ADDR 0
#define SYNTH_DRAIN_SHADER_ADDR (PASSTHROUGH_SHADER_ADDR + (int)(sizeof(example_volume_words) / sizeof(example_volume_words[0])))
#define SYNTH_LOAD_SHADER_ADDR (SYNTH_DRAIN_SHADER_ADDR + (int)(sizeof(example_synth_drain_words) / sizeof(example_synth_drain_words[0])))
#define SYNTH_PLAY_SHADER_ADDR (SYNTH_LOAD_SHADER_ADDR + (int)(sizeof(example_synth_load_words) / sizeof(example_synth_load_words[0])))
#define AMPMOD_IN_SHADER_ADDR (SYNTH_PLAY_SHADER_ADDR + (int)(sizeof(example_synth_play_words) / sizeof(example_synth_play_words[0])))
#define AMPMOD_LOAD_SHADER_ADDR (AMPMOD_IN_SHADER_ADDR + (int)(sizeof(example_ampmod_in_words) / sizeof(example_ampmod_in_words[0])))
#define AMPMOD_PROCESS_SHADER_ADDR (AMPMOD_LOAD_SHADER_ADDR + (int)(sizeof(example_ampmod_load_words) / sizeof(example_ampmod_load_words[0])))
#define DELAY_SHADER_ADDR (AMPMOD_PROCESS_SHADER_ADDR + (int)(sizeof(example_ampmod_process_words) / sizeof(example_ampmod_process_words[0])))
#define KEYS_ADD_SHADER_ADDR (DELAY_SHADER_ADDR + (int)(sizeof(example_delay_words) / sizeof(example_delay_words[0])))
#define MIX_SHADER_ADDR (KEYS_ADD_SHADER_ADDR + (int)(sizeof(example_keys_add_words) / sizeof(example_keys_add_words[0])))

#define ENTRY_BUF_CAP 8
static char entry_buf[ENTRY_BUF_CAP];
static int entry_buf_len = 0;
static int entering_volume = 0;
static int entering_delay_time = 0;

static int parse_signed_x10(const char* s, int len, int* out) {
    int i = 0;
    int neg = 0;
    if (i < len && (s[i] == '+' || s[i] == '-')) {
        neg = (s[i] == '-');
        i++;
    }

    int int_part = 0;
    int frac_digit = 0;
    int seen_dot = 0;
    int any_digit = 0;

    for (; i < len; i++) {
        char c = s[i];
        if (c == '.') {
            if (seen_dot) return 0;
            seen_dot = 1;
        } else if (c >= '0' && c <= '9') {
            any_digit = 1;
            if (!seen_dot) {
                int_part = int_part * 10 + (c - '0');
            } else if (frac_digit == 0) {
                frac_digit = c - '0';
            }
        } else {
            return 0;
        }
    }
    if (!any_digit) return 0;

    int mag_x10 = int_part * 10 + frac_digit;
    *out = neg ? -mag_x10 : mag_x10;
    return 1;
}

// ---- Global volume ----
#define VOL_DB_X10_UNITY 0
#define VOL_DB_X10_MIN (-600)
#define VOL_DB_X10_MAX 60

static int volume_db_x10 = VOL_DB_X10_UNITY;
// position of the volume in param_mem for the shader of the current mode, -1 = none
static int volume_param = -1;

// 10^(dB/20) as Q8.8, 1 dB steps from -60 to +6
static const uint16_t db_to_q88[] = {
    0, 0, 0, 0, 0, 0, 1, 1,
    1, 1, 1, 1, 1, 1, 1, 1,
    2, 2, 2, 2, 3, 3, 3, 4,
    4, 5, 5, 6, 6, 7, 8, 9,
    10, 11, 13, 14, 16, 18, 20, 23,
    26, 29, 32, 36, 41, 46, 51, 57,
    64, 72, 81, 91, 102, 114, 128, 144,
    162, 181, 203, 228, 256, 287, 322, 362,
    406, 455, 511, 573,
};

// interpolates between adjacent 1 dB entries for the fractional part
static uint32_t db_x10_to_q88(int db_x10) {
    if (db_x10 < VOL_DB_X10_MIN) db_x10 = VOL_DB_X10_MIN;
    if (db_x10 > VOL_DB_X10_MAX) db_x10 = VOL_DB_X10_MAX;

    int shifted = db_x10 + 600; // -60.0dB..+6.0dB -> 0..660, non-negative
    int idx = shifted / 10;
    int frac = shifted % 10;

    uint32_t lo = db_to_q88[idx];
    uint32_t hi = db_to_q88[idx + 1];
    return lo + ((hi - lo) * (uint32_t)frac) / 10;
}

static void apply_volume(void) {
    uint32_t q88 = db_x10_to_q88(volume_db_x10);
    if (volume_param >= 0) {
        apu_set_param(APU, volume_param, q88, q88);
    }
}

static void print_volume(void) {
    int mag = volume_db_x10 < 0 ? -volume_db_x10 : volume_db_x10;
    printf("Volume: %s%d.%d dB\n", volume_db_x10 < 0 ? "-" : "", mag / 10, mag % 10);
}

static void volume_apply_number(int db_x10) {
    if (db_x10 < VOL_DB_X10_MIN) db_x10 = VOL_DB_X10_MIN;
    if (db_x10 > VOL_DB_X10_MAX) db_x10 = VOL_DB_X10_MAX;
    volume_db_x10 = db_x10;
    apply_volume();
    printf("\n");
    print_volume();
    printf("---\n");
}

// Off

static void mode_off_select(void) {

}

// Passthrough
static void mode_passthrough_select(void) {
    apu_set_param(APU, EXAMPLE_VOLUME_V_IN_START, 0, 128);
    apu_set_param(APU, EXAMPLE_VOLUME_V_GRAIN_LEN, GRAIN_ROWS, GRAIN_ROWS);
    apu_set_param(APU, EXAMPLE_VOLUME_V_OP_LEN, GRAIN_ROWS, GRAIN_ROWS);
    volume_param = EXAMPLE_VOLUME_V_VOLUME;
    apply_volume();
}

static void mode_passthrough_grain(void) {
    apu_run_shader(APU, PASSTHROUGH_SHADER_ADDR);
}

//Synth

#define SYNTH_ROW 256          // fixed a-ram destination row for the synth's grain
#define SYNTH_TABLE_SIZE 256   // matches phase accumulator's top 8 bits (phase >> 24)
#define SYNTH_AMPLITUDE 10000  // headroom under int16 full scale (32767)
#define SYNTH_PI 3.14159265f

#define SYNTH_FREQ_X10_DEFAULT 4400 // 440.0 Hz
#define SYNTH_FREQ_X10_MIN 200      // 20.0 Hz
#define SYNTH_FREQ_X10_MAX 200000   // 20000.0 Hz

static int16_t synth_sine_table[SYNTH_TABLE_SIZE];
static uint32_t synth_phase = 0;
static uint32_t synth_phase_inc = 0;
static int synth_freq_x10 = SYNTH_FREQ_X10_DEFAULT;

// Bhaskara I's sine approximation
static float synth_bhaskara_sin(float x) {
    int neg = 0;
    if (x >= SYNTH_PI) { x -= SYNTH_PI; neg = 1; }
    float y = x * (SYNTH_PI - x);
    float s = (16.0f * y) / (5.0f * SYNTH_PI * SYNTH_PI - 4.0f * y);
    return neg ? -s : s;
}

static void synth_init_table(void) {
    for (int i = 0; i < SYNTH_TABLE_SIZE; i++) {
        float angle = 2.0f * SYNTH_PI * (float)i / (float)SYNTH_TABLE_SIZE;
        synth_sine_table[i] = (int16_t)(SYNTH_AMPLITUDE * synth_bhaskara_sin(angle));
    }
}

// increment = freq_hz * 2^32 / 48000 = freq_x10 * 2^32 / 480000
static void synth_set_frequency(int freq_x10) {
    synth_phase_inc = (uint32_t)(((uint64_t)freq_x10 * 4294967296ULL) / 480000ULL);
}

static void mode_synth_select(void) {
    apu_set_param(APU, EXAMPLE_SYNTH_LOAD_S_WAVE_START, SYNTH_ROW, SYNTH_ROW);
    apu_set_param(APU, EXAMPLE_SYNTH_LOAD_S_WAVE_LEN, GRAIN_ROWS, GRAIN_ROWS);
    apu_set_param(APU, EXAMPLE_SYNTH_LOAD_S_OP_START, SYNTH_ROW, SYNTH_ROW);
    apu_set_param(APU, EXAMPLE_SYNTH_LOAD_S_OP_LEN, GRAIN_ROWS, GRAIN_ROWS);
    synth_set_frequency(synth_freq_x10);
}

static void mode_synth_grain(void) {
    // drain the real grain-arrival pulse first (both channels)
    apu_set_param(APU, EXAMPLE_SYNTH_DRAIN_S_DRAIN_START, 0, 128);
    apu_set_param(APU, EXAMPLE_SYNTH_DRAIN_S_DRAIN_LEN, GRAIN_ROWS, GRAIN_ROWS);
    apu_run_shader(APU, SYNTH_DRAIN_SHADER_ADDR);

    uint32_t gain_q88 = db_x10_to_q88(volume_db_x10);

    for (int i = 0; i < GRAIN_ROWS; i++) {
        int16_t s0 = (int16_t)(((int32_t)synth_sine_table[synth_phase >> 24] * (int32_t)gain_q88) >> 8);
        synth_phase += synth_phase_inc;
        int16_t s1 = (int16_t)(((int32_t)synth_sine_table[synth_phase >> 24] * (int32_t)gain_q88) >> 8);
        synth_phase += synth_phase_inc;

        uint32_t word = ((uint32_t)(uint16_t)s0) | (((uint32_t)(uint16_t)s1) << 16);
        apu_set_param(APU, i, word, word);
    }

    apu_run_shader(APU, SYNTH_LOAD_SHADER_ADDR);

    apu_set_param(APU, EXAMPLE_SYNTH_PLAY_S_PLAY_START, SYNTH_ROW, SYNTH_ROW);
    apu_set_param(APU, EXAMPLE_SYNTH_PLAY_S_PLAY_LEN, GRAIN_ROWS, GRAIN_ROWS);
    apu_run_shader(APU, SYNTH_PLAY_SHADER_ADDR);
}

static void print_frequency(void) {
    printf("Frequency: %d.%d Hz\n", synth_freq_x10 / 10, synth_freq_x10 % 10);
}

static void synth_apply_number(int freq_x10) {
    if (freq_x10 < SYNTH_FREQ_X10_MIN) freq_x10 = SYNTH_FREQ_X10_MIN;
    if (freq_x10 > SYNTH_FREQ_X10_MAX) freq_x10 = SYNTH_FREQ_X10_MAX;
    synth_freq_x10 = freq_x10;
    synth_set_frequency(freq_x10);
    printf("\n");
    print_frequency();
    printf("---\n");
}

// Keys
#define KEYS_ACCUM_ROW 11520
#define KEYS_TEMP_ROW 11776
// right channel rows: keys_add runs on both channels
#define KEYS_ACCUM_ROW_R (KEYS_ACCUM_ROW + GRAIN_ROWS)
#define KEYS_TEMP_ROW_R (KEYS_TEMP_ROW + GRAIN_ROWS)
// headroom for the sum of the notes, which does not saturate
#define KEYS_HEADROOM_DB_X10 (-180)
#define KEYS_NUM_NOTES 13
static const char keys_key_map[KEYS_NUM_NOTES] = {'a','w','s','e','d','f','t','g','y','h','u','j','k'};
static const char* const keys_note_name[KEYS_NUM_NOTES] = {"C4","C#4","D4","D#4","E4","F4","F#4","G4","G#4","A4","A#4","B4","C5"};
static const uint32_t keys_note_freq_x10[KEYS_NUM_NOTES] = {2616, 2772, 2937, 3111, 3296, 3492, 3700, 3920, 4153, 4400, 4662, 4939, 5233};

static int keys_active[KEYS_NUM_NOTES];
static uint32_t keys_phase[KEYS_NUM_NOTES];
static uint32_t keys_phase_inc[KEYS_NUM_NOTES];

static void print_keys_status(void) {
    printf("Notes:");
    int any = 0;
    for (int n = 0; n < KEYS_NUM_NOTES; n++) {
        if (keys_active[n]) {
            printf(" %s", keys_note_name[n]);
            any = 1;
        }
    }
    if (!any) {
        printf(" (none)");
    }
    printf("\n");
}

// space releases all
static int keys_handle_key(char c) {
    if (c == ' ') {
        for (int n = 0; n < KEYS_NUM_NOTES; n++) {
            keys_active[n] = 0;
        }
        print_keys_status();
        printf("---\n");
        return 1;
    }
    for (int n = 0; n < KEYS_NUM_NOTES; n++) {
        if (keys_key_map[n] == c) {
            keys_active[n] = !keys_active[n];
            if (keys_active[n]) {
                keys_phase[n] = 0;
            }
            print_keys_status();
            printf("---\n");
            return 1;
        }
    }
    return 0;
}

static void mode_keys_select(void) {
    apu_set_param(APU, EXAMPLE_SYNTH_LOAD_S_WAVE_LEN, GRAIN_ROWS, GRAIN_ROWS);
    apu_set_param(APU, EXAMPLE_SYNTH_LOAD_S_OP_LEN, GRAIN_ROWS, GRAIN_ROWS);
    for (int n = 0; n < KEYS_NUM_NOTES; n++) {
        keys_active[n] = 0;
        keys_phase[n] = 0;
        keys_phase_inc[n] = (uint32_t)(((uint64_t)keys_note_freq_x10[n] * 4294967296ULL) / 480000ULL);
    }
}

static void keys_load_note(int n, uint32_t gain_q88, uint32_t target_l, uint32_t target_r) {
    for (int i = 0; i < GRAIN_ROWS; i++) {
        int16_t s0 = (int16_t)(((int32_t)synth_sine_table[keys_phase[n] >> 24] * (int32_t)gain_q88) >> 8);
        keys_phase[n] += keys_phase_inc[n];
        int16_t s1 = (int16_t)(((int32_t)synth_sine_table[keys_phase[n] >> 24] * (int32_t)gain_q88) >> 8);
        keys_phase[n] += keys_phase_inc[n];
        uint32_t word = ((uint32_t)(uint16_t)s0) | (((uint32_t)(uint16_t)s1) << 16);
        apu_set_param(APU, i, word, word);
    }
    apu_set_param(APU, EXAMPLE_SYNTH_LOAD_S_WAVE_START, target_l, target_r);
    apu_set_param(APU, EXAMPLE_SYNTH_LOAD_S_OP_START, target_l, target_r);
    apu_run_shader_stereo(APU, SYNTH_LOAD_SHADER_ADDR);
}

static void mode_keys_grain(void) {
    apu_set_param(APU, EXAMPLE_SYNTH_DRAIN_S_DRAIN_START, 0, 128);
    apu_set_param(APU, EXAMPLE_SYNTH_DRAIN_S_DRAIN_LEN, GRAIN_ROWS, GRAIN_ROWS);
    apu_run_shader(APU, SYNTH_DRAIN_SHADER_ADDR);

    uint32_t gain_q88 = db_x10_to_q88(volume_db_x10 + KEYS_HEADROOM_DB_X10);
    int any_active = 0;

    for (int n = 0; n < KEYS_NUM_NOTES; n++) {
        if (!keys_active[n]) continue;

        if (!any_active) {
            keys_load_note(n, gain_q88, KEYS_ACCUM_ROW, KEYS_ACCUM_ROW_R);
            any_active = 1;
        } else {
            keys_load_note(n, gain_q88, KEYS_TEMP_ROW, KEYS_TEMP_ROW_R);
            apu_set_param(APU, EXAMPLE_KEYS_ADD_K_ACC_START, KEYS_ACCUM_ROW, KEYS_ACCUM_ROW_R);
            apu_set_param(APU, EXAMPLE_KEYS_ADD_K_ACC_LEN, GRAIN_ROWS, GRAIN_ROWS);
            apu_set_param(APU, EXAMPLE_KEYS_ADD_K_TEMP_START, KEYS_TEMP_ROW, KEYS_TEMP_ROW_R);
            apu_run_shader(APU, KEYS_ADD_SHADER_ADDR); // accumulator += temp
        }
    }

    if (!any_active) {
        for (int i = 0; i < GRAIN_ROWS; i++) {
            apu_set_param(APU, i, 0, 0);
        }
        apu_set_param(APU, EXAMPLE_SYNTH_LOAD_S_WAVE_START, KEYS_ACCUM_ROW, KEYS_ACCUM_ROW_R);
        apu_set_param(APU, EXAMPLE_SYNTH_LOAD_S_OP_START, KEYS_ACCUM_ROW, KEYS_ACCUM_ROW_R);
        apu_run_shader_stereo(APU, SYNTH_LOAD_SHADER_ADDR);
    }

    apu_set_param(APU, EXAMPLE_SYNTH_PLAY_S_PLAY_START, KEYS_ACCUM_ROW, KEYS_ACCUM_ROW_R);
    apu_set_param(APU, EXAMPLE_SYNTH_PLAY_S_PLAY_LEN, GRAIN_ROWS, GRAIN_ROWS);
    apu_run_shader(APU, SYNTH_PLAY_SHADER_ADDR);
}

// AmpMod
#define AM_IN_ROW 0    // scratch row for captured audio, 0=left/128=right
#define AM_MOD_ROW 512 // fixed a-ram row for the modulator wave
#define AM_TABLE_SIZE 256   // matches phase accumulator's top 8 bits (phase >> 24)
#define AM_MOD_AMPLITUDE 256 // Q8.8 unity -- this wave is a MUL_VECTOR multiplier, not a raw audio sample
#define AM_PI 3.14159265f

#define AM_FREQ_X10_DEFAULT 50   // 5.0 Hz
#define AM_FREQ_X10_MIN 1        // 0.1 Hz
#define AM_FREQ_X10_MAX 20000    // 2000.0 Hz

static int16_t am_mod_table[AM_TABLE_SIZE];
static uint32_t am_phase = 0;
static uint32_t am_phase_inc = 0;
static int am_freq_x10 = AM_FREQ_X10_DEFAULT;
static int am_bipolar = 0; // 0 = unipolar/tremolo (default), 1 = bipolar/ring-mod

static void am_init_table(void) {
    for (int i = 0; i < AM_TABLE_SIZE; i++) {
        float angle = 2.0f * AM_PI * (float)i / (float)AM_TABLE_SIZE;
        am_mod_table[i] = (int16_t)(AM_MOD_AMPLITUDE * synth_bhaskara_sin(angle));
    }
}

static void am_set_frequency(int freq_x10) {
    am_phase_inc = (uint32_t)(((uint64_t)freq_x10 * 4294967296ULL) / 480000ULL);
}

static void mode_ampmod_select(void) {
    // AM_IN/AM_AUDIO reasserted each grain
    apu_set_param(APU, EXAMPLE_AMPMOD_LOAD_AM_MOD_WAVE_START, AM_MOD_ROW, AM_MOD_ROW);
    apu_set_param(APU, EXAMPLE_AMPMOD_LOAD_AM_MOD_WAVE_LEN, GRAIN_ROWS, GRAIN_ROWS);
    apu_set_param(APU, EXAMPLE_AMPMOD_LOAD_AM_MOD_OP_START, AM_MOD_ROW, AM_MOD_ROW);
    apu_set_param(APU, EXAMPLE_AMPMOD_LOAD_AM_MOD_OP_LEN, GRAIN_ROWS, GRAIN_ROWS);
    am_set_frequency(am_freq_x10);
}

static void mode_ampmod_grain(void) {

    apu_set_param(APU, EXAMPLE_AMPMOD_IN_AM_IN_START, 0, 128);
    apu_set_param(APU, EXAMPLE_AMPMOD_IN_AM_IN_LEN, GRAIN_ROWS, GRAIN_ROWS);
    apu_run_shader(APU, AMPMOD_IN_SHADER_ADDR);

    // modulator wave for the grain, with volume folded in
    uint32_t gain_q88 = db_x10_to_q88(volume_db_x10);

    for (int i = 0; i < GRAIN_ROWS; i++) {
        int32_t m0 = am_mod_table[am_phase >> 24];
        am_phase += am_phase_inc;
        int32_t m1 = am_mod_table[am_phase >> 24];
        am_phase += am_phase_inc;

        if (!am_bipolar) {
            m0 = (m0 + 256) / 2; // -256..256 -> 0..256
            m1 = (m1 + 256) / 2;
        }
        m0 = (m0 * (int32_t)gain_q88) >> 8;
        m1 = (m1 * (int32_t)gain_q88) >> 8;

        uint32_t word = ((uint32_t)(uint16_t)(int16_t)m0) | (((uint32_t)(uint16_t)(int16_t)m1) << 16);
        apu_set_param(APU, i, word, word);
    }

    apu_run_shader(APU, AMPMOD_LOAD_SHADER_ADDR);

    apu_set_param(APU, EXAMPLE_AMPMOD_PROCESS_AM_AUDIO_START, 0, 128);
    apu_set_param(APU, EXAMPLE_AMPMOD_PROCESS_AM_GRAIN_LEN, GRAIN_ROWS, GRAIN_ROWS);
    apu_set_param(APU, EXAMPLE_AMPMOD_PROCESS_AM_OP_LEN, GRAIN_ROWS, GRAIN_ROWS);
    apu_set_param(APU, EXAMPLE_AMPMOD_PROCESS_AM_MOD_START, AM_MOD_ROW, AM_MOD_ROW);
    apu_run_shader(APU, AMPMOD_PROCESS_SHADER_ADDR);
}

static void print_ampmod(void) {
    printf("Mod freq: %d.%d Hz (%s, 'b' to toggle)\n", am_freq_x10 / 10, am_freq_x10 % 10,
           am_bipolar ? "bipolar/ring-mod" : "unipolar/tremolo");
    printf("Type a number + Enter to set frequency\n");
}

static void ampmod_apply_number(int freq_x10) {
    if (freq_x10 < AM_FREQ_X10_MIN) freq_x10 = AM_FREQ_X10_MIN;
    if (freq_x10 > AM_FREQ_X10_MAX) freq_x10 = AM_FREQ_X10_MAX;
    am_freq_x10 = freq_x10;
    am_set_frequency(freq_x10);
    printf("\n");
    print_ampmod();
    printf("---\n");
}

static void toggle_am_bipolar(void) {
    am_bipolar = !am_bipolar;
    print_ampmod();
    printf("---\n");
}

// Delay
#define DELAY_MAX_SLOTS 100         // reserves up to 100 * 5.33ms =~ 533ms
#define DELAY_SLOT_SPACING 32       // actual rows per 256-sample grain
#define DELAY_RING_BASE_L 1024
#define DELAY_RING_BASE_R (DELAY_RING_BASE_L + DELAY_MAX_SLOTS * DELAY_SLOT_SPACING)
#define DELAY_TEMP_ROW 768
#define DELAY_OUT_ROW 896 // volume-scaled output copy, kept separate from D_DELAY_START (see delay.shader)

#define DELAY_FEEDBACK_X10_DEFAULT 550 // 55.0%
#define DELAY_FEEDBACK_X10_MIN 0
#define DELAY_FEEDBACK_X10_MAX 900     // clamped below 100% so echoes always decay

#define DELAY_TIME_MS_X10_DEFAULT 1000 // 100.0 ms
#define DELAY_TIME_MS_X10_MIN 100      // 10.0 ms
#define DELAY_TIME_MS_X10_MAX 5000     // 500.0 ms

static int delay_feedback_x10 = DELAY_FEEDBACK_X10_DEFAULT;
static int delay_time_ms_x10 = DELAY_TIME_MS_X10_DEFAULT;
static int delay_num_slots = 1;
static int delay_grain_counter = 0;

static void apply_delay_feedback(void) {
    uint32_t q88 = (uint32_t)((delay_feedback_x10 * 256) / 1000);
    apu_set_param(APU, EXAMPLE_DELAY_D_FEEDBACK, q88, q88);
}

// slots = ms / (256 samples / 48000 Hz * 1000) = ms * 3/16, rounded
static int delay_ms_x10_to_slots(int ms_x10) {
    int n = (ms_x10 * 3 + 80) / 160;
    if (n < 1) n = 1;
    if (n > DELAY_MAX_SLOTS) n = DELAY_MAX_SLOTS;
    return n;
}

static void print_delay(void) {
    printf("Feedback: %d.%d%%\n", delay_feedback_x10 / 10, delay_feedback_x10 % 10);
    printf("Delay time: %d.%d ms (%d slots, 'm' to set)\n", delay_time_ms_x10 / 10, delay_time_ms_x10 % 10,
           delay_num_slots);
}

static void delay_apply_number(int feedback_x10) {
    if (feedback_x10 < DELAY_FEEDBACK_X10_MIN) feedback_x10 = DELAY_FEEDBACK_X10_MIN;
    if (feedback_x10 > DELAY_FEEDBACK_X10_MAX) feedback_x10 = DELAY_FEEDBACK_X10_MAX;
    delay_feedback_x10 = feedback_x10;
    apply_delay_feedback();
    printf("\n");
    print_delay();
    printf("---\n");
}

static void delay_time_apply_number(int ms_x10) {
    if (ms_x10 < DELAY_TIME_MS_X10_MIN) ms_x10 = DELAY_TIME_MS_X10_MIN;
    if (ms_x10 > DELAY_TIME_MS_X10_MAX) ms_x10 = DELAY_TIME_MS_X10_MAX;
    delay_time_ms_x10 = ms_x10;
    delay_num_slots = delay_ms_x10_to_slots(ms_x10);
    printf("\n");
    print_delay();
    printf("---\n");
}

static void mode_delay_select(void) {
    apu_set_param(APU, EXAMPLE_DELAY_D_IN_START, 0, 128);
    apu_set_param(APU, EXAMPLE_DELAY_D_LEN, GRAIN_ROWS, GRAIN_ROWS);
    apu_set_param(APU, EXAMPLE_DELAY_D_TEMP_START, DELAY_TEMP_ROW, DELAY_TEMP_ROW);
    apu_set_param(APU, EXAMPLE_DELAY_D_OUT_START, DELAY_OUT_ROW, DELAY_OUT_ROW);
    delay_grain_counter = 0;
    delay_num_slots = delay_ms_x10_to_slots(delay_time_ms_x10);
    apply_delay_feedback();
    volume_param = EXAMPLE_DELAY_D_VOLUME;
    apply_volume();
}

static void mode_delay_grain(void) {
    int slot = delay_grain_counter % delay_num_slots;
    uint32_t row_l = DELAY_RING_BASE_L + slot * DELAY_SLOT_SPACING;
    uint32_t row_r = DELAY_RING_BASE_R + slot * DELAY_SLOT_SPACING;
    apu_set_param(APU, EXAMPLE_DELAY_D_DELAY_START, row_l, row_r);
    apu_run_shader(APU, DELAY_SHADER_ADDR);
    delay_grain_counter++;
}

// Mix: Line In plus the tone of Synth, which stands in for a file grain

#define MIX_FILE_ROW_L 256 // a-ram rows of the file grain, one per channel
#define MIX_FILE_ROW_R 384
#define MIX_FILE_DB_X10_DEFAULT (-60) // -6.0 dB, headroom for the sum

static int mix_file_db_x10 = MIX_FILE_DB_X10_DEFAULT;

static void apply_mix_file_volume(void) {
    uint32_t q88 = db_x10_to_q88(mix_file_db_x10);
    apu_set_param(APU, EXAMPLE_MIX_M_FILE_VOLUME, q88, q88);
}

static void mode_mix_select(void) {
    apu_set_param(APU, EXAMPLE_MIX_M_IN_START, 0, 128);
    apu_set_param(APU, EXAMPLE_MIX_M_FILE_START, MIX_FILE_ROW_L, MIX_FILE_ROW_R);
    apu_set_param(APU, EXAMPLE_MIX_M_LEN, GRAIN_ROWS, GRAIN_ROWS);
    // the global volume is the one of Line In
    volume_param = EXAMPLE_MIX_M_IN_VOLUME;
    apply_volume();
    apply_mix_file_volume();
    synth_set_frequency(synth_freq_x10);
}

static void mode_mix_grain(void) {
    // the tone without gain: the shader applies the volume
    for (int i = 0; i < GRAIN_ROWS; i++) {
        int16_t s0 = synth_sine_table[synth_phase >> 24];
        synth_phase += synth_phase_inc;
        int16_t s1 = synth_sine_table[synth_phase >> 24];
        synth_phase += synth_phase_inc;

        uint32_t word = ((uint32_t)(uint16_t)s0) | (((uint32_t)(uint16_t)s1) << 16);
        apu_set_param(APU, i, word, word);
    }

    // without STEREO the LOAD skips the right channel
    apu_start_shader_flags(APU, MIX_SHADER_ADDR, APU_CONTROL_STEREO, SHADER_TIMEOUT_US);
    apu_wait_idle(APU, SHADER_TIMEOUT_US);
}

static void print_mix(void) {
    int mag = mix_file_db_x10 < 0 ? -mix_file_db_x10 : mix_file_db_x10;
    printf("Tone volume: %s%d.%d dB\n", mix_file_db_x10 < 0 ? "-" : "", mag / 10, mag % 10);
    print_frequency();
}

static void mix_apply_number(int db_x10) {
    if (db_x10 < VOL_DB_X10_MIN) db_x10 = VOL_DB_X10_MIN;
    if (db_x10 > VOL_DB_X10_MAX) db_x10 = VOL_DB_X10_MAX;
    mix_file_db_x10 = db_x10;
    apply_mix_file_volume();
    printf("\n");
    print_mix();
    printf("---\n");
}

// Mode table

static const demo_mode_t modes[] = {
    { "Off",         mode_off_select,         0,                       0,                   0,                 0, 0, 0 },
    { "Passthrough", mode_passthrough_select, mode_passthrough_grain,  0,                   0,                 0, 0, 0 },
    { "Synth",       mode_synth_select,       mode_synth_grain,        synth_apply_number,  print_frequency,
      "e.g. 440, 440.5, range 20..20000 Hz", 0,
      "  <value> + Enter : frequency, 20..20000 Hz\n" },
    { "Keys",        mode_keys_select,        mode_keys_grain,         0,                   print_keys_status,
      0, keys_handle_key,
      "  a w s e d f t g y h u j k : toggle C4..C5\n"
      "  space                     : release all\n" },
    { "AmpMod",      mode_ampmod_select,      mode_ampmod_grain,       ampmod_apply_number, print_ampmod,
      "e.g. 5, 0.1, 200, range 0.1..2000 Hz", 0,
      "  <value> + Enter : modulator frequency, 0.1..2000 Hz\n"
      "  b               : toggle bipolar/unipolar (ring-mod/tremolo)\n" },
    { "Delay",       mode_delay_select,       mode_delay_grain,        delay_apply_number,  print_delay,
      "e.g. 55, 0, 90, range 0..90 %", 0,
      "  <value> + Enter : feedback, 0..90 %\n"
      "  m               : delay time -- type a ms value + Enter\n" },
    { "Mix",         mode_mix_select,         mode_mix_grain,          mix_apply_number,    print_mix,
      "e.g. -6, 0, +3.5, range -60..+6 dB", 0,
      "  <value> + Enter : tone volume, -60..+6 dB (frequency of Synth)\n"
      "  v               : Line In volume\n" },
};
#define NUM_MODES ((int)(sizeof(modes) / sizeof(modes[0])))

// static uint16_t mode_switch_mask(int i) { return BIT(i + 1); }
// static uint8_t mode_led_mask(int i) { return (uint8_t)BIT(i + 1); }

static int current_mode = 0;

// static void update_mode_leds(void) {
//     for (int i = 0; i < NUM_MODES; i++) {
//         gpio_set_output(GPIO, mode_led_mask(i), i == current_mode);
//     }
// }

static void print_help(void) {
    printf("-- APU Demo --\n");
    // printf("SW1-SW6 : select mode directly (matches LED1-LED6)\n");
    printf("n/p : next/prev mode\n");
    printf("l   : list modes\n");
    printf("v   : set volume (any mode) -- type a dB value + Enter\n");
    printf("?   : this help\n");
}

// the general commands, then the commands and the values of the mode
static void print_status(void) {
    print_help();
    printf("==== Mode %d/%d: %s ====\n", current_mode, NUM_MODES - 1, modes[current_mode].name);
    if (modes[current_mode].help) {
        printf("%s", modes[current_mode].help);
    }
    if (modes[current_mode].print_value) {
        modes[current_mode].print_value();
    }
    print_volume();
    printf("---\n");
}

static void finalize_entry(void) {
    if (entry_buf_len == 0) {
        entering_volume = 0;
        entering_delay_time = 0;
        return;
    }

    int x10;
    void (*target)(int) = entering_volume ? volume_apply_number
                         : entering_delay_time ? delay_time_apply_number
                         : modes[current_mode].apply_number;
    const char* hint = entering_volume ? "e.g. -6, 0, +3.5, range -60..+6 dB"
                     : entering_delay_time ? "e.g. 100, 10, 500, range 10..500 ms"
                     : modes[current_mode].number_hint;

    if (parse_signed_x10(entry_buf, entry_buf_len, &x10) && target) {
        target(x10);
    } else {
        printf("\nInvalid value");
        if (hint) {
            printf(" (expected %s)", hint);
        }
        printf("\n---\n");
    }
    entering_volume = 0;
    entering_delay_time = 0;
    entry_buf_len = 0;
}

static void list_modes(void) {
    for (int i = 0; i < NUM_MODES; i++) {
        printf("%d: %s", i, modes[i].name);
        if (i == current_mode) {
            printf("  <-- current");
        }
        printf("\n");
    }
    printf("---\n");
}

static void set_mode(int idx) {
    if (idx < 0) idx = NUM_MODES - 1;
    if (idx >= NUM_MODES) idx = 0;
    current_mode = idx;
    entry_buf_len = 0;
    entering_volume = 0;
    entering_delay_time = 0;
    volume_param = -1;
    modes[current_mode].on_select();
    // a grain not read before gives no new edge: take it from the status
    if (APU->status & APU_STATUS_NEW_GRAIN) {
        grain_waiting = 1;
    }
    // update_mode_leds();
    print_status();
}

// IR pre-load stage: not called, no mode reads the IR
#define IR_READY_SIGNAL 0xCC
#define IR_ACK_SIGNAL 0xCD
#define IR_CMD_LOAD_GRAIN 0x01
#define IR_CMD_FINISHED 0x02

#define IR_BASE_ROW 12800
#define IR_GRAIN_SPACING 32    // actual rows per 256-sample grain
#define IR_MAX_GRAINS 350      // caps a-ram usage well under its real capacity

static void __attribute__((unused)) ir_preload_stage(void) {
    printf("\nWaiting for IR upload (flip SW0 to skip)...\n");

    // uint32_t sw0_prev = gpio_get_input(GPIO, SW_00) != 0;
    while (!XUartPs_IsReceiveData(STDIN_BASEADDRESS)) {
        // uint32_t sw0 = gpio_get_input(GPIO, SW_00) != 0;
        // if (sw0 && !sw0_prev) {
        //     printf("IR upload skipped.\n");
        //     return;
        // }
        // sw0_prev = sw0;
        XUartPs_SendByte(STDIN_BASEADDRESS, IR_READY_SIGNAL);
    }

    uint32_t grain_index = 0;
    while (1) {
        uint8_t cmd = XUartPs_RecvByte(STDIN_BASEADDRESS);
        if (cmd == IR_CMD_FINISHED) {
            break;
        } else if (cmd == IR_CMD_LOAD_GRAIN) {
            for (int i = 0; i < GRAIN_ROWS; i++) {
                uint32_t word = uart_read_word();
                apu_set_param(APU, i, word, word);
            }

            uint32_t idx = grain_index < IR_MAX_GRAINS ? grain_index : IR_MAX_GRAINS - 1;
            uint32_t target = IR_BASE_ROW + idx * IR_GRAIN_SPACING;
            apu_set_param(APU, EXAMPLE_SYNTH_LOAD_S_WAVE_START, target, target);
            apu_set_param(APU, EXAMPLE_SYNTH_LOAD_S_WAVE_LEN, GRAIN_ROWS, GRAIN_ROWS);
            apu_set_param(APU, EXAMPLE_SYNTH_LOAD_S_OP_START, target, target);
            apu_set_param(APU, EXAMPLE_SYNTH_LOAD_S_OP_LEN, GRAIN_ROWS, GRAIN_ROWS);
            apu_run_shader(APU, SYNTH_LOAD_SHADER_ADDR);

            grain_index++;
            XUartPs_SendByte(STDIN_BASEADDRESS, IR_ACK_SIGNAL);
        }
    }

    printf("IR upload done: %lu grains.\n", (unsigned long)grain_index);
}

int main() {
    init_board();

    apu_load_shader(APU, PASSTHROUGH_SHADER_ADDR, example_volume_words,
                     sizeof(example_volume_words) / sizeof(example_volume_words[0]));
    apu_load_shader(APU, SYNTH_DRAIN_SHADER_ADDR, example_synth_drain_words,
                     sizeof(example_synth_drain_words) / sizeof(example_synth_drain_words[0]));
    apu_load_shader(APU, SYNTH_LOAD_SHADER_ADDR, example_synth_load_words,
                     sizeof(example_synth_load_words) / sizeof(example_synth_load_words[0]));
    apu_load_shader(APU, SYNTH_PLAY_SHADER_ADDR, example_synth_play_words,
                     sizeof(example_synth_play_words) / sizeof(example_synth_play_words[0]));
    apu_load_shader(APU, AMPMOD_IN_SHADER_ADDR, example_ampmod_in_words,
                     sizeof(example_ampmod_in_words) / sizeof(example_ampmod_in_words[0]));
    apu_load_shader(APU, AMPMOD_LOAD_SHADER_ADDR, example_ampmod_load_words,
                     sizeof(example_ampmod_load_words) / sizeof(example_ampmod_load_words[0]));
    apu_load_shader(APU, AMPMOD_PROCESS_SHADER_ADDR, example_ampmod_process_words,
                     sizeof(example_ampmod_process_words) / sizeof(example_ampmod_process_words[0]));
    apu_load_shader(APU, DELAY_SHADER_ADDR, example_delay_words,
                     sizeof(example_delay_words) / sizeof(example_delay_words[0]));
    apu_load_shader(APU, KEYS_ADD_SHADER_ADDR, example_keys_add_words,
                     sizeof(example_keys_add_words) / sizeof(example_keys_add_words[0]));
    apu_load_shader(APU, MIX_SHADER_ADDR, example_mix_words,
                     sizeof(example_mix_words) / sizeof(example_mix_words[0]));

    // ir_preload_stage();

    synth_init_table();
    am_init_table();
    set_mode(0);

    //UART menu is gated by SW0
    // uint32_t sw0_prev = 0;

    // uint32_t mode_switches_prev = gpio_get_input(GPIO, 0xFE);

    while (1)
    {
        // in Off the grain stays waiting, and the next mode processes it
        if (grain_waiting && modes[current_mode].on_grain) {
            grain_waiting = 0;
            modes[current_mode].on_grain();
        }

        // uint32_t mode_switches = gpio_get_input(GPIO, 0xFE);
        // for (int i = 0; i < NUM_MODES; i++) {
        //     uint16_t mask = mode_switch_mask(i);
        //     if ((mode_switches & mask) && !(mode_switches_prev & mask)) {
        //         set_mode(i);
        //         break;
        //     }
        // }
        // mode_switches_prev = mode_switches;

        // uint32_t sw0 = gpio_get_input(GPIO, SW_00);

        // if (sw0) {
        //     if (!sw0_prev) {
        //         print_help();
        //         print_status();
        //     }

            if (XUartPs_IsReceiveData(STDIN_BASEADDRESS)) {
                char c = XUartPs_RecvByte(STDIN_BASEADDRESS);

                if (modes[current_mode].handle_key && modes[current_mode].handle_key(c)) {
                    // consumed
                } else if ((modes[current_mode].apply_number || entering_volume || entering_delay_time) &&
                    ((c >= '0' && c <= '9') || c == '.' || c == '+' || c == '-' ||
                     c == '\r' || c == '\n' || c == 0x08 || c == 0x7F)) {
                    if (c == '\r' || c == '\n') {
                        finalize_entry();
                    } else if (c == 0x08 || c == 0x7F) {
                        if (entry_buf_len > 0) {
                            entry_buf_len--;
                            printf("\b \b");
                        }
                    } else if (entry_buf_len < ENTRY_BUF_CAP - 1) {
                        entry_buf[entry_buf_len++] = c;
                        printf("%c", c);
                    }
                } else {
                    switch (c) {
                        case 'n': case 'N': set_mode(current_mode + 1); break;
                        case 'p': case 'P': set_mode(current_mode - 1); break;
                        case 'l': case 'L': list_modes(); break;
                        case 'v': case 'V':
                            entering_volume = 1;
                            entry_buf_len = 0;
                            printf("Volume (dB): ");
                            break;
                        case 'm': case 'M':
                            entering_delay_time = 1;
                            entry_buf_len = 0;
                            printf("Delay time (ms): ");
                            break;
                        case 'b': case 'B': toggle_am_bipolar(); break;
                        case '?': print_status(); break;
                        default: break;
                    }
                }
            }
        // } else {

        //     if (uart_has_data(UART)) {
        //         getchar(UART);
        //     }
        // }

        // sw0_prev = sw0;
    }
}
