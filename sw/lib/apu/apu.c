#include "apu.h"
#include "xiltimer.h"

/* Microseconds from the global timer */
static uint64_t now_us(void)
{
    XTime ticks;
    XTime_GetTime(&ticks);
    return ticks / (COUNTS_PER_SECOND / 1000000);
}

int apu_load_shader(apu_t *apu, uint32_t addr, const uint32_t *words, uint32_t len)
{
    if (addr + len > APU_SHADER_WORDS) {
        return -1;
    }
    for (uint32_t i = 0; i < len; i++) {
        apu->shader_mem[addr + i] = words[i];
    }
    return 0;
}

int apu_set_param(apu_t *apu, uint32_t pos, uint32_t left, uint32_t right)
{
    if (pos >= APU_PARAM_WORDS) {
        return -1;
    }
    apu->param_mem_left[pos] = left;
    apu->param_mem_right[pos] = right;
    return 0;
}

int apu_wait_idle(apu_t *apu, uint32_t timeout_us)
{
    uint64_t deadline = now_us() + timeout_us;
    while ((apu->status & APU_STATUS_BUSY) != 0 && now_us() < deadline) {
    }
    return (apu->status & APU_STATUS_BUSY) == 0;
}

int apu_start_shader(apu_t *apu, uint32_t addr, uint32_t timeout_us)
{
    return apu_start_shader_flags(apu, addr, 0, timeout_us);
}

int apu_start_shader_flags(apu_t *apu, uint32_t addr, uint32_t flags, uint32_t timeout_us)
{
    uint64_t deadline;
    int ok;
    if (!apu_wait_idle(apu, timeout_us)) {
        return 0;
    }
    apu->control = (addr << APU_CONTROL_ADDR_SHIFT) | flags | APU_CONTROL_START;
    deadline = now_us() + timeout_us;
    while ((apu->status & APU_STATUS_BUSY) == 0 && now_us() < deadline) {
    }
    ok = (apu->status & APU_STATUS_BUSY) != 0;
    apu->control = (addr << APU_CONTROL_ADDR_SHIFT) | flags;
    return ok;
}
