// SPDX-License-Identifier: GPL-2.0
/*
 * apu.c - Linux driver of the Audio Processing Unit (APU)
 *
 * At every grain interrupt the driver runs example_mix, the shader of the
 * Mix mode of the ExampleApp, with a test tone that it generates in place
 * of the grain of an application. The steps that follow are in
 * APU_Project/apu-driver.md of the tutorial repository.
 *
 * The APU has no version register yet (#58), so probe cannot check it.
 */

#include <linux/bitfield.h>
#include <linux/bits.h>
#include <linux/clk.h>
#include <linux/fixp-arith.h>
#include <linux/interrupt.h>
#include <linux/io.h>
#include <linux/iopoll.h>
#include <linux/jiffies.h>
#include <linux/mod_devicetable.h>
#include <linux/module.h>
#include <linux/moduleparam.h>
#include <linux/mutex.h>
#include <linux/platform_device.h>
#include <linux/wordpart.h>

#include "example_mix.h"	/* example_mix_words[] and the EXAMPLE_MIX_M_* positions */

/* Byte offsets in the window of the APU, as in sw/lib/apu/apu.h */
#define APU_STATUS 0x0		/* written by the APU, read by the CPU */
#define APU_CONTROL 0x4		/* written by the CPU, read by the APU in IDLE */
#define APU_SHADER_MEM 0x8	/* shader memory, one 32-bit word every 4 bytes */
#define APU_PARAM_LEFT 0x1000	/* param_mem of the left pass, 512 words */
#define APU_PARAM_RIGHT 0x1800	/* param_mem of the right pass, 512 words */

// Gives an unsigned long with only bit nr set
// macro: BIT(nr)
#define APU_STATUS_BUSY BIT(1)		/* 1 while a shader runs */
#define APU_STATUS_NEW_GRAIN BIT(2)	/* 1 when the codec has a grain ready */
#define APU_CONTROL_START BIT(0)	/* 1 asks the APU to run the shader at ADDRESS */
// Gives an unsigned long with bits h down to l set
// macro: GENMASK(h, l)
#define APU_CONTROL_ADDRESS GENMASK(10, 1)	/* start address of the shader, 0x7fe */
#define APU_CONTROL_STEREO BIT(16)	/* run the right pass after a LOAD too */

#define APU_SAMPLE_RATE 48000		/* samples per second of the codec */
/* A grain of one channel: 256 samples, two in every word of param_mem */
#define APU_GRAIN_WORDS 128
/* As SHADER_TIMEOUT_US of the ExampleApp: a shader lasts a few microseconds */
#define APU_TIMEOUT_US 1000

/* example_mix at address 0, with the rows of the Mix mode of the ExampleApp */
#define MIX_ADDRESS 0
#define MIX_IN_ROW_LEFT 0			/* where AUDIO_IN puts the Line In grain */
#define MIX_IN_ROW_RIGHT 128
#define MIX_TONE_ROW_LEFT 256		/* where LOAD puts the grain of the tone */
#define MIX_TONE_ROW_RIGHT 384
#define MIX_LEN 128					/* words of a grain, as APU_GRAIN_WORDS */

static unsigned int tone_hz = 440; 	/* default: an A at 440 Hz */
// Makes a global variable a parameter of the module, given to insmod as name=value
// macro: module_param(name, type, perm)
module_param(tone_hz, uint, 0444);	/* 0444: readable in /sys/module/apu/parameters */
// Stores the description of a parameter, shown by modinfo
// macro: MODULE_PARM_DESC(_parm, desc)
MODULE_PARM_DESC(tone_hz, "Frequency of the test tone in Hz, 0 for silence, at most 20000 (default 440)");

static unsigned int volume = 50;	/* default: half, -6 dB */
module_param(volume, uint, 0444);
MODULE_PARM_DESC(volume, "Volume of the test tone in percent, at most 100 (default 50)");

/**
 * struct apu_device - state of one APU
 * @dev: the device, for the messages
 * @regs: the window of the APU, mapped in the kernel address space
 * @lock: keeps the grain run by hand at probe apart from the interrupt
 * @gain: volume of the tone for example_mix, in Q8.8 (256 is 0 dB)
 * @phase: phase of the tone, in 1/APU_SAMPLE_RATE of a turn
 * @interrupts: grain interrupts since probe
 * @timeouts: shaders that did not start or end within APU_TIMEOUT_US
 * @probe_jiffies: time of probe, to compute the rate of the interrupts
 */
struct apu_device {
	struct device *dev;
	void __iomem *regs;
	struct mutex lock; /* protects the memories of the APU during a grain */
	u32 gain;
	u32 phase;
	u32 interrupts;
	u32 timeouts;
	unsigned long probe_jiffies;
};

/**
 * apu_set_param() - write a parameter for the two channels of a shader
 * @apu: the APU
 * @position: position in param_mem
 * @left: value for the pass of the left channel
 * @right: value for the pass of the right channel
 */
static void apu_set_param(struct apu_device *apu, u32 position, u32 left, u32 right)
{
	/* Every position is a 32-bit word, so its byte offset is 4 * position */
	// Writes a 32-bit register, ordered after the accesses before it
	// macro: writel(v, c)
	writel(left, apu->regs + APU_PARAM_LEFT + 4 * position);
	writel(right, apu->regs + APU_PARAM_RIGHT + 4 * position);
}

/**
 * apu_wait_idle() - wait until no shader runs
 * @apu: the APU
 *
 * Return: 0 when the APU is idle, -ETIMEDOUT after APU_TIMEOUT_US.
 */
static int apu_wait_idle(struct apu_device *apu)
{
	u32 status;

	/*
	 * Read STATUS until BUSY = 0, without sleeping (delay 0) because a
	 * shader lasts a few microseconds; give up after APU_TIMEOUT_US.
	 */
	// Reads addr into val until cond is true, sleeping delay_us between reads. 0 on success, -ETIMEDOUT after timeout_us
	// macro: readl_poll_timeout(addr, val, cond, delay_us, timeout_us)
	return readl_poll_timeout(apu->regs + APU_STATUS, status,
				  !(status & APU_STATUS_BUSY), 0, APU_TIMEOUT_US);
}

/**
 * apu_start_shader() - start a shader, as apu_start_shader_flags() of sw/lib/apu
 * @apu: the APU
 * @address: start address of the shader in the shader memory
 * @flags: other bits of the control word, such as APU_CONTROL_STEREO
 *
 * Sets START, waits until the APU is busy, then clears START.
 *
 * Return: 0 on success, -ETIMEDOUT if the APU does not become idle first
 * or busy after START.
 */
static int apu_start_shader(struct apu_device *apu, u32 address, u32 flags)
{
	u32 control;
	u32 status;
	int ret;

	/* Wait for the APU to be idle, since START is read only in that state */
	ret = apu_wait_idle(apu);
	if (ret)
		return ret;	/* still busy after 1 ms: leave the running shader alone */

	// Shifts val into the bits of mask, for a field of a register
	// macro: FIELD_PREP(_mask, _val)
	control = FIELD_PREP(APU_CONTROL_ADDRESS, address) | flags;	    /* control[10:1] = address, the other bits set by flags */
	writel(control | APU_CONTROL_START, apu->regs + APU_CONTROL);	/* control[0] = START: the APU leaves IDLE */

	/* Wait for BUSY = 1: the APU has read START and the shader is running */
	ret = readl_poll_timeout(apu->regs + APU_STATUS, status,
				 status & APU_STATUS_BUSY, 0, APU_TIMEOUT_US);
	/*
	 * Clear START, otherwise the APU runs the shader again as soon as it is
	 * back in IDLE. Clearing it before BUSY = 1 could lose the start.
	 */
	writel(control, apu->regs + APU_CONTROL);

	return ret;	/* 0, or -ETIMEDOUT if BUSY never went to 1 */
}

/**
 * apu_next_sample() - compute the next sample of the test tone
 * @apu: the APU
 *
 * Return: the sample, at half of the full scale.
 */
static s16 apu_next_sample(struct apu_device *apu)
{
	s32 sine;

	/*
	 * Sine of the phase, with a turn of APU_SAMPLE_RATE steps: the kernel
	 * has no floating point, so the angle and the result are integers.
	 */
	// Computes the sine of an angle given in 1/twopi of a turn, from -0x7fffffff to 0x7fffffff
	// s32 fixp_sin32_rad(u32 radians, u32 twopi);
	sine = fixp_sin32_rad(apu->phase, APU_SAMPLE_RATE);

	/*
	 * Advance the phase by tone_hz steps: after APU_SAMPLE_RATE samples,
	 * one second, it has made tone_hz turns. Subtract a whole turn when it
	 * passes one, so that it stays below APU_SAMPLE_RATE.
	 */
	apu->phase += tone_hz;
	if (apu->phase >= APU_SAMPLE_RATE)
		apu->phase -= APU_SAMPLE_RATE;

	/* 31 bits of sine down to 14: from -16384 to 16383, half of the 16-bit scale */
	return sine >> 17;
}

/**
 * apu_write_tone() - write a grain of the test tone where the LOAD reads it
 * @apu: the APU
 *
 * Positions 0-127 of param_mem, two samples in every word with the first
 * in the low 16 bits, the same tone for both channels.
 */
static void apu_write_tone(struct apu_device *apu)
{
	u32 first;
	u32 second;
	u32 word;
	int i;

	for (i = 0; i < APU_GRAIN_WORDS; i++) {	/* 128 words, 256 samples */
		/* Keep only the 16 bits of each sample: -1 becomes 0xffff, not 0xffffffff */
		// Gives the low 16 bits of n
		// macro: lower_16_bits(n)
		first = lower_16_bits(apu_next_sample(apu));
		second = lower_16_bits(apu_next_sample(apu));
		word = first | (second << 16);	/* first sample in bits 15:0, second in 31:16 */
		apu_set_param(apu, i, word, word);	/* the same tone left and right */
	}
}

/**
 * apu_run_example_mix() - run example_mix once, with a grain of the test tone
 * @apu: the APU
 *
 * Writes all the parameters at every grain, as the driver will do with
 * the stages of a sequence. The Line In is muted.
 */
static void apu_run_example_mix(struct apu_device *apu)
{
	int ret;

	/* Take the lock, so that the interrupt and probe never write the memories together */
	// Takes the mutex, sleeping until it is free
	// void mutex_lock(struct mutex *lock);
	mutex_lock(&apu->lock);

	/* Rows of the two grains and their length, as in the Mix mode of the ExampleApp */
	apu_set_param(apu, EXAMPLE_MIX_M_IN_START, MIX_IN_ROW_LEFT, MIX_IN_ROW_RIGHT);
	apu_set_param(apu, EXAMPLE_MIX_M_FILE_START, MIX_TONE_ROW_LEFT, MIX_TONE_ROW_RIGHT);
	apu_set_param(apu, EXAMPLE_MIX_M_LEN, MIX_LEN, MIX_LEN);
	apu_set_param(apu, EXAMPLE_MIX_M_IN_VOLUME, 0, 0);	/* Line In muted: only the tone is heard */
	apu_set_param(apu, EXAMPLE_MIX_M_FILE_VOLUME, apu->gain, apu->gain);	/* the tone at the volume of insmod */
	apu_write_tone(apu);	/* the 256 samples of this grain */

	/* Start the shader with STEREO, since without it the LOAD skips the right channel */
	ret = apu_start_shader(apu, MIX_ADDRESS, APU_CONTROL_STEREO);
	if (!ret)
		ret = apu_wait_idle(apu);	/* started: wait for its end before releasing the lock */
	if (ret) {
		apu->timeouts++;	/* counted, and printed at remove */
		// Prints a warning prefixed with the name of the device, at most a few times in a row
		// macro: dev_warn_ratelimited(dev, fmt, ...)
		dev_warn_ratelimited(apu->dev, "shader timeout\n");
	}

	// Releases the mutex taken by mutex_lock()
	// void mutex_unlock(struct mutex *lock);
	mutex_unlock(&apu->lock);
}

/**
 * apu_irq_thread() - run a grain for every grain interrupt
 * @irq: the Linux IRQ number
 * @data: the APU, given to devm_request_threaded_irq()
 *
 * It runs in a kernel thread, so it may sleep on the mutex.
 *
 * Return: IRQ_HANDLED.
 */
static irqreturn_t apu_irq_thread(int irq, void *data)
{
	struct apu_device *apu = data;	/* the pointer given at request time */

	apu->interrupts++;	/* counted, and printed at remove */
	apu_run_example_mix(apu);

	return IRQ_HANDLED;	/* the interrupt was ours */
}

/**
 * apu_probe() - take the APU described by a node of the device tree
 * @pdev: the platform device the kernel created from the node
 *
 * Maps the window of the APU, keeps its clock on, writes example_mix into
 * the shader memory, requests the grain interrupt and runs the first grain
 * by hand if one is already waiting. Everything is released by devm when
 * the driver is removed.
 *
 * Return: 0 on success, a negative error code otherwise.
 */
static int apu_probe(struct platform_device *pdev)
{
	struct device *dev = &pdev->dev;	/* the generic device inside the platform device */
	struct apu_device *apu;
	struct clk *clk;
	int irq;
	int ret;
	int i;

	/* Refuse the parameters out of range, so that insmod fails with a message */
	// Prints the error message, except for -EPROBE_DEFER, and returns err
	// int dev_err_probe(const struct device *dev, int err, const char *fmt, ...);
	if (tone_hz > 20000)
		return dev_err_probe(dev, -EINVAL, "tone_hz %u above 20000\n", tone_hz);
	if (volume > 100)
		return dev_err_probe(dev, -EINVAL, "volume %u above 100\n", volume);

	/* Allocate the state of this APU, all fields at zero (phase 0, no interrupts) */
	// Allocates kernel memory filled with zeros, freed automatically when the device is removed. NULL on error
	// void *devm_kzalloc(struct device *dev, size_t size, gfp_t gfp);
	apu = devm_kzalloc(dev, sizeof(*apu), GFP_KERNEL);
	if (!apu)
		return -ENOMEM;
	apu->dev = dev;
	apu->gain = volume * 256 / 100;	/* percent to Q8.8: 50 gives 128, half */

	/* Map the window of the APU from the reg property of the node: 8 KiB at 0x40000000 */
	// Reserves memory region index of the device and maps it, unmapped automatically when the device is removed. ERR_PTR() on error
	// void __iomem *devm_platform_ioremap_resource(struct platform_device *pdev,
	//                                              unsigned int index);
	apu->regs = devm_platform_ioremap_resource(pdev, 0);
	// Tells whether a pointer holds an error code instead of an address
	// bool IS_ERR(const void *ptr);
	// Returns the negative error code held by a pointer
	// long PTR_ERR(const void *ptr);
	if (IS_ERR(apu->regs))
		return PTR_ERR(apu->regs);

	/* Keep the clock of the PL on, since without a user Linux may turn it off at boot */
	// Gets the clock id of the device and turns it on, turned off automatically when the device is removed. ERR_PTR() on error
	// struct clk *devm_clk_get_enabled(struct device *dev, const char *id);
	clk = devm_clk_get_enabled(dev, NULL);	/* NULL: the only clock of the node */
	if (IS_ERR(clk))
		return dev_err_probe(dev, PTR_ERR(clk), "cannot enable the clock\n");

	/* Initialize the lock before the interrupt, which is its first user */
	// Initializes a mutex, destroyed automatically when the device is removed. Negative on error
	// macro: devm_mutex_init(dev, mutex)
	ret = devm_mutex_init(dev, &apu->lock);
	if (ret)
		return ret;

	/* Copy example_mix into the shader memory, at MIX_ADDRESS: 28 words */
	for (i = 0; i < EXAMPLE_MIX_LEN; i++)
		writel(example_mix_words[i], apu->regs + APU_SHADER_MEM + 4 * (MIX_ADDRESS + i));

	/* Store the state in the device, so that remove can find it */
	// Stores a pointer to the private data of the driver in the device
	// void platform_set_drvdata(struct platform_device *pdev, void *data);
	platform_set_drvdata(pdev, apu);

	/* Get the Linux number of the grain interrupt, from the interrupts property */
	// Converts interrupt number num of the device in the device tree to the Linux IRQ number. Negative on error
	// int platform_get_irq(struct platform_device *dev, unsigned int num);
	irq = platform_get_irq(pdev, 0);
	if (irq < 0)
		return irq;

	/*
	 * Install apu_irq_thread for the interrupt. It runs in a thread because
	 * it takes a mutex and polls the APU; no handler in interrupt context
	 * (NULL), and IRQF_ONESHOT keeps the line masked until the thread ends.
	 */
	// Installs thread_fn to run in a kernel thread for the IRQ, removed automatically when the device is removed. Negative on error
	// int devm_request_threaded_irq(struct device *dev, unsigned int irq,
	//                               irq_handler_t handler, irq_handler_t thread_fn,
	//                               unsigned long irqflags, const char *devname,
	//                               void *dev_id);
	// Returns the name of the device, here the label shown in /proc/interrupts
	// const char *dev_name(const struct device *dev);
	ret = devm_request_threaded_irq(dev, irq, NULL, apu_irq_thread, IRQF_ONESHOT,
					dev_name(dev), apu);
	if (ret)
		return dev_err_probe(dev, ret, "cannot request the IRQ\n");

	apu->probe_jiffies = jiffies;	/* ticks since boot, for the rate printed at remove */

	/*
	 * Run the first grain by hand if one is already waiting. The interrupt
	 * comes on the rising edge of NEW_GRAIN, which falls only when an
	 * AUDIO_IN reads the grain: with NEW_GRAIN already at 1 no edge would
	 * ever come.
	 */
	// Reads a 32-bit register, ordered after the accesses before it
	// macro: readl(addr)
	if (readl(apu->regs + APU_STATUS) & APU_STATUS_NEW_GRAIN)
		apu_run_example_mix(apu);

	// Prints an information message prefixed with the name of the driver and of the device
	// macro: dev_info(dev, fmt, ...)
	dev_info(dev, "tone %u Hz, volume %u%%, IRQ %d\n", tone_hz, volume, irq);

	return 0;
}

/**
 * apu_remove() - release the APU
 * @pdev: the platform device of the APU
 *
 * Prints how many grain interrupts arrived and in how long. devm releases
 * the IRQ, the mutex, the mapping and the clock afterwards.
 */
static void apu_remove(struct platform_device *pdev)
{
	/* The state stored by probe */
	// Returns the pointer to the private data of the driver stored in the device
	// void *platform_get_drvdata(const struct platform_device *pdev);
	struct apu_device *apu = platform_get_drvdata(pdev);
	/* Ticks since probe, in ms: 10 ms per tick with CONFIG_HZ=100 */
	// Converts a number of jiffies to milliseconds
	// unsigned int jiffies_to_msecs(const unsigned long j);
	unsigned int elapsed_ms = jiffies_to_msecs(jiffies - apu->probe_jiffies);

	/* About 187.5 interrupts per second are expected: 48000 / 256 */
	dev_info(&pdev->dev, "removed: %u interrupts in %u ms, %u timeouts\n",
		 apu->interrupts, elapsed_ms, apu->timeouts);
}

/* The nodes of the device tree this driver takes, by their compatible string */
static const struct of_device_id apu_of_match[] = {
	{ .compatible = "xlnx,APU-0.1" },
	{ }	/* empty entry: end of the table */
};

// Exports the table of the devices the module handles, so that it can be loaded automatically
// macro: MODULE_DEVICE_TABLE(type, name)
MODULE_DEVICE_TABLE(of, apu_of_match);

/* The functions the kernel calls when a matching node appears or goes away */
static struct platform_driver apu_driver = {
	.probe = apu_probe,
	.remove = apu_remove,
	.driver = {
		.name = "apu",	/* name in /sys/bus/platform/drivers */
		.of_match_table = apu_of_match,
	},
};

// Defines the init and exit functions of the module, which register and unregister the platform driver
// macro: module_platform_driver(__platform_driver)
module_platform_driver(apu_driver);

// Stores the description of the module, shown by modinfo
// macro: MODULE_DESCRIPTION(_description)
MODULE_DESCRIPTION("Audio Processing Unit driver");
// Stores the license of the module; without a GPL-compatible one the kernel refuses the GPL-only symbols
// macro: MODULE_LICENSE(_license)
MODULE_LICENSE("GPL");
