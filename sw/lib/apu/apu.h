#ifndef APU_H
#define APU_H
/*
 * Access to the APU from the ARM, bare metal: the functions of apu.h of the
 * original firmware, with the same names as hw/src/sim/common/apu.svh. The
 * APU is the BRAM behind apu_ctrl in the block design.
 */

#include <stdint.h>
#include "xparameters.h"

#define APU_SHADER_WORDS 1022
#define APU_PARAM_WORDS 512

/* The map of the APU, in 32-bit words */
typedef struct {
    volatile uint32_t status;
    volatile uint32_t control;
    volatile uint32_t shader_mem[APU_SHADER_WORDS];
    volatile uint32_t param_mem_left[APU_PARAM_WORDS];
    volatile uint32_t param_mem_right[APU_PARAM_WORDS];
} apu_t;

#define APU ((apu_t *) XPAR_APU_CTRL_BASEADDR)

/* Bits of the status and control words */
#define APU_STATUS_BUSY (1u << 1)
#define APU_STATUS_NEW_GRAIN (1u << 2)
#define APU_CONTROL_START (1u << 0)
/* The start address of the shader, in words from shader_mem[0], is in bits 10:1 */
#define APU_CONTROL_ADDR_SHIFT 1
/* After a LOAD, run the right-channel pass too, which loads the right grain: without it the shader runs on the left channel only */
#define APU_CONTROL_STEREO (1u << 16)

/* Writes a shader into shader_mem from addr: 0, or -1 if it does not fit */
int apu_load_shader(apu_t *apu, uint32_t addr, const uint32_t *words, uint32_t len);

/* Writes a parameter, one value for each channel: 0, or -1 if pos is outside param_mem */
int apu_set_param(apu_t *apu, uint32_t pos, uint32_t left, uint32_t right);

/* Waits until the APU is not busy, for at most timeout_us: 1 if idle, 0 if still busy */
int apu_wait_idle(apu_t *apu, uint32_t timeout_us);

/*
 * Starts the shader at addr with the handshake: wait until idle, set START,
 * wait until busy, clear START. 1 if the APU became busy within timeout_us.
 */
int apu_start_shader(apu_t *apu, uint32_t addr, uint32_t timeout_us);

/* apu_start_shader with flags in the control word, such as APU_CONTROL_STEREO */
int apu_start_shader_flags(apu_t *apu, uint32_t addr, uint32_t flags, uint32_t timeout_us);

#endif /* APU_H */
