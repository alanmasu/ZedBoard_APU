// SPDX-License-Identifier: GPL-2.0
/*
 * apu.c - Linux driver of the Audio Processing Unit (APU)
 *
 * Audio written to /dev/apu goes through a kfifo of 8 grains: at every grain
 * interrupt the driver takes one grain and runs example_mix, the shader of the
 * Mix mode of the ExampleApp, on it. The steps that follow are in
 * APU_Project/apu-driver.md of the tutorial repository.
 *
 * The APU has no version register yet (#58), so probe cannot check it.
 */

#include <linux/array_size.h>
#include <linux/bitfield.h>
#include <linux/bitops.h>
#include <linux/bits.h>
#include <linux/clk.h>
#include <linux/container_of.h>
#include <linux/fs.h>
#include <linux/interrupt.h>
#include <linux/io.h>
#include <linux/iopoll.h>
#include <linux/jiffies.h>
#include <linux/kfifo.h>
#include <linux/miscdevice.h>
#include <linux/mod_devicetable.h>
#include <linux/module.h>
#include <linux/moduleparam.h>
#include <linux/mutex.h>
#include <linux/platform_device.h>
#include <linux/poll.h>
#include <linux/string.h>
#include <linux/wait.h>
#include <linux/wordpart.h>

#include "apu.h"					/* sw/uapi/apu.h: the audio format shared with the applications */
#include "example_mix.h"			/* example_mix_words[] and the EXAMPLE_MIX_M_* positions */

/* Byte offsets in the window of the APU, as in sw/lib/apu/apu.h */
#define APU_STATUS 0x0				/* written by the APU, read by the CPU */
#define APU_CONTROL 0x4				/* written by the CPU, read by the APU in IDLE */
#define APU_SHADER_MEM 0x8			/* shader memory, one 32-bit word every 4 bytes */
#define APU_PARAM_LEFT 0x1000		/* param_mem of the left pass, 512 words */
#define APU_PARAM_RIGHT 0x1800		/* param_mem of the right pass, 512 words */

// Gives an unsigned long with only bit nr set
// macro: BIT(nr)
#define APU_STATUS_BUSY BIT(1)		/* 1 while a shader runs */
#define APU_STATUS_NEW_GRAIN BIT(2)	/* 1 when the codec has a grain ready */
#define APU_CONTROL_START BIT(0)	/* 1 asks the APU to run the shader at ADDRESS */
// Gives an unsigned long with bits h down to l set
// macro: GENMASK(h, l)
#define APU_CONTROL_ADDRESS GENMASK(10, 1)	/* start address of the shader, 0x7fe */
#define APU_CONTROL_STEREO BIT(16)	/* run the right pass after a LOAD too */

/* A grain of one channel: 256 samples, two in every word of param_mem */
#define APU_GRAIN_WORDS 128
#define APU_OPEN 0					/* bit of apu_device.flags: /dev/apu is open */
#define APU_TIMEOUT_US 1000			/* As SHADER_TIMEOUT_US of the ExampleApp: a shader lasts a few microseconds */

/* example_mix at address 0, with the rows of the Mix mode of the ExampleApp */
#define MIX_ADDRESS 0
#define MIX_IN_ROW_LEFT 0			/* where AUDIO_IN puts the Line In grain */
#define MIX_IN_ROW_RIGHT 128
#define MIX_GRAIN_ROW_LEFT 256		/* where LOAD puts the grain of /dev/apu */
#define MIX_GRAIN_ROW_RIGHT 384
#define MIX_LEN 128					/* words of a grain, as APU_GRAIN_WORDS */

/* Volume in dB, as the ear hears it: every dB is the same step across the whole range */
static int volume_db = -12;		/* default: -12 dB */
// Makes a global variable a parameter of the module, given to insmod as name=value
// macro: module_param(name, type, perm)
module_param(volume_db, int, 0444);	/* 0444: readable in /sys/module/apu/parameters */
// Stores the description of a parameter, shown by modinfo
// macro: MODULE_PARM_DESC(_parm, desc)
MODULE_PARM_DESC(volume_db, "Volume of the audio of /dev/apu in dB, from 0 down to -48 (default -12)");

/*
 * Gain in Q8.8 for every dB from 0 to -48: round(256 * 10^(-dB / 20)),
 * computed here because the kernel has no floating point. Below about
 * -30 dB the 8 fractional bits of Q8.8 make the steps coarse.
 */
static const u16 apu_db_to_gain[] = {
	256, 228, 203, 181, 162, 144, 128, 114,	/* 0 to -7 dB */
	102, 91, 81, 72, 64, 57, 51, 46,	/* -8 to -15 dB */
	41, 36, 32, 29, 26, 23, 20, 18,		/* -16 to -23 dB */
	16, 14, 13, 11, 10, 9, 8, 7,		/* -24 to -31 dB */
	6, 6, 5, 5, 4, 4, 3, 3,			/* -32 to -39 dB */
	3, 2, 2, 2, 2, 1, 1, 1,			/* -40 to -47 dB */
	1,					/* -48 dB */
};

//////////////////// private data of the device ////////////////////
/**
 * struct apu_device - state of one APU
 * @dev: the device, for the messages
 * @regs: the window of the APU, mapped in the kernel address space
 * @lock: keeps the grain run by hand at probe apart from the interrupt
 * @grain_volume: volume of the grain for example_mix, in Q8.8 (256 is 0 dB)
 * @interrupts: grain interrupts since probe
 * @timeouts: shaders that did not start or end within APU_TIMEOUT_US
 * @underruns: grains of silence sent while /dev/apu was open
 * @probe_jiffies: time of probe, to compute the rate of the interrupts
 * @misc: the misc device that creates /dev/apu. The name is ours, but it
 *        must be inside apu_device, not a pointer, so that container_of()
 *        finds apu_device from the address misc_register() was given
 * @flags: APU_OPEN while a process has /dev/apu open
 * @write_lock: keeps the writers of /dev/apu one at a time
 * @wait_queue: where write() and poll() wait for room in @audio_fifo
 * @audio_fifo: the audio written to /dev/apu, not yet played
 * @grain: the grain taken from @audio_fifo, frames of left and right samples
 */
struct apu_device {
	struct device *dev;
	void __iomem *regs;
	struct mutex lock;
	u32 grain_volume;
	u32 interrupts;
	u32 timeouts;
	u32 underruns;
	unsigned long probe_jiffies;
	struct miscdevice misc;
	unsigned long flags;
	struct mutex write_lock;
	wait_queue_head_t wait_queue;
	// Declares a kfifo of size elements of type, with its buffer inside
	// macro: DECLARE_KFIFO(fifo, type, size)
	DECLARE_KFIFO(audio_fifo, u8, APU_FIFO_BYTES);	/* 8192 from sw/uapi/apu.h: a size not a power of 2 stops the build */
	s16 grain[APU_GRAIN_FRAMES * 2];	/*Note: 1 KiB is too big for the kernel stack */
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

//////////////////// interrupt handling ////////////////////
/**
 * apu_take_grain() - take the next grain from the kfifo, or silence
 * @apu: the APU
 *
 * Fills apu->grain and wakes up the writers waiting for room.
 */
static void apu_take_grain(struct apu_device *apu)
{
	unsigned int len;
	bool open;

	// Gives the number of bytes in the kfifo
	// macro: kfifo_len(fifo)
	len = kfifo_len(&apu->audio_fifo);
	// Tells whether bit nr of addr is set
	// macro: test_bit(nr, addr)
	open = test_bit(APU_OPEN, &apu->flags);

	if (len >= APU_GRAIN_BYTES) {
		/* A whole grain is there: take it; (u8 *) since the kfifo wants the type of its elements */
		// Takes at most n bytes out of the kfifo and returns how many it took
		// macro: kfifo_out(fifo, buf, n)
		len = kfifo_out(&apu->audio_fifo, (u8 *)apu->grain, APU_GRAIN_BYTES);
	} else if (len > 0 && !open) {
		/* The file is closed: play the last piece, completed with silence */
		len = kfifo_out(&apu->audio_fifo, (u8 *)apu->grain, len);
	} else {
		/* Nothing to play: silence, an underrun if a process is writing */
		len = 0;
		if (open)
			apu->underruns++;
	}

	/* Silence after the len bytes taken, the whole grain when len is 0 */
	// Fills n bytes from s with the byte c
	// void *memset(void *, int, __kernel_size_t);
	memset((u8 *)apu->grain + len, 0, APU_GRAIN_BYTES - len);

	/* Room in the kfifo: wake up write() and poll() */
	// Wakes up the processes waiting on the queue with wait_event_interruptible()
	// macro: wake_up_interruptible(x)
	wake_up_interruptible(&apu->wait_queue);
}

/**
 * apu_write_grain() - write apu->grain where the LOAD of example_mix reads it
 * @apu: the APU
 *
 * Positions 0-127 of param_mem: the left samples in param_left, the right
 * ones in param_right, two samples in every word with the first in the low
 * 16 bits.
 */
static void apu_write_grain(struct apu_device *apu)
{
	const s16 *frame;
	u32 left;
	u32 right;
	int i;

	for (i = 0; i < APU_GRAIN_WORDS; i++) {	/* 128 words, 2 frames each */
		frame = &apu->grain[4 * i];	/* L0 R0 L1 R1 of this word */
		/* Keep only the 16 bits of each sample: -1 becomes 0xffff, not 0xffffffff */
		// Gives the low 16 bits of n
		// macro: lower_16_bits(n)
		/* (u32): a u16 shifted by 16 would become a negative int */
		left = lower_16_bits(frame[0]) | ((u32)lower_16_bits(frame[2]) << 16);	/* L0 in 15:0, L1 in 31:16 */
		right = lower_16_bits(frame[1]) | ((u32)lower_16_bits(frame[3]) << 16);	/* R0 in 15:0, R1 in 31:16 */
		apu_set_param(apu, i, left, right);
	}
}

/**
 * apu_run_example_mix() - run example_mix once, with a grain of /dev/apu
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
	apu_set_param(apu, EXAMPLE_MIX_M_FILE_START, MIX_GRAIN_ROW_LEFT, MIX_GRAIN_ROW_RIGHT);
	apu_set_param(apu, EXAMPLE_MIX_M_LEN, MIX_LEN, MIX_LEN);
	apu_set_param(apu, EXAMPLE_MIX_M_IN_VOLUME, 0, 0);	/* Line In muted: only /dev/apu is heard */
	apu_set_param(apu, EXAMPLE_MIX_M_FILE_VOLUME, apu->grain_volume, apu->grain_volume);	/* the grain at the volume of insmod */
	apu_take_grain(apu);	/* from the kfifo, or silence */
	apu_write_grain(apu);	/* the 256 frames of this grain */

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

//////////////////// misc device definitions ////////////////////
/**
 * apu_open() - open /dev/apu, for one process at a time
 * @inode: the inode of /dev/apu
 * @file: the open file
 *
 * Return: 0 on success, -EBUSY if another process has it open.
 */
static int apu_open(struct inode *inode, struct file *file)
{
	/* The misc core sets private_data to the misc device, which is inside apu_device */
	// Gives the ptr to the structure of <type> that holds <member> at the address <ptr>
	// macro: container_of(ptr, type, member)
	struct apu_device *apu = container_of(file->private_data, struct apu_device, misc);

	/* Set APU_OPEN and get its old value in one step, so two open() cannot both win */
	// Sets bit nr of p and tells whether it was already set, atomically
	// macro: test_and_set_bit(nr, p)
	if (test_and_set_bit(APU_OPEN, &apu->flags))
		return -EBUSY;

	/* A stream: no file position, so write() ignores ppos */
	// Marks the file as a stream, without a position and without lseek(). Always 0
	// int stream_open(struct inode *inode, struct file *filp);
	return stream_open(inode, file);
}

/**
 * apu_release() - close /dev/apu
 * @inode: the inode of /dev/apu
 * @file: the open file
 *
 * The audio left in the kfifo is played to the end by the interrupt.
 *
 * Return: 0.
 */
static int apu_release(struct inode *inode, struct file *file)
{
	struct apu_device *apu = container_of(file->private_data, struct apu_device, misc);

	/* Another process can open it now; the interrupt plays the rest */
	// Clears bit nr of p, atomically
	// macro: clear_bit(nr, p)
	clear_bit(APU_OPEN, &apu->flags);

	return 0;
}

/**
 * apu_write() - put audio into the kfifo
 * @file: the open file
 * @buf: the audio in user space, S16_LE frames
 * @count: bytes of audio, must be a multiple of APU_FRAME_BYTES
 * @ppos: position in the file, unused: /dev/apu is a stream
 *
 * Sleeps while the kfifo is full, unless the file is open with O_NONBLOCK.
 *
 * Return: the bytes taken, which can be fewer than @count, or a negative
 * error code: -EINVAL for a broken frame, -EAGAIN when full with
 * O_NONBLOCK, -ERESTARTSYS when a signal arrives while sleeping, -EFAULT
 * for a bad @buf.
 */
static ssize_t apu_write(struct file *file, const char __user *buf, size_t count, loff_t *ppos)
{
	struct apu_device *apu = container_of(file->private_data, struct apu_device, misc);
	unsigned int copied;
	int ret;

	if (count % APU_FRAME_BYTES)
		return -EINVAL;	/* a frame split between two writes */
	if (count == 0)
		return 0;	/* nothing to wait for */

	/* One writer of the kfifo at a time, since it needs no lock only with one writer */
	// Takes the mutex, sleeping until it is free or a signal arrives. 0 on success, -EINTR on a signal
	// int mutex_lock_interruptible(struct mutex *lock);
	if (mutex_lock_interruptible(&apu->write_lock))
		return -ERESTARTSYS;	/* the signal first, then the write again */

	// Gives the number of free bytes in the kfifo
	// macro: kfifo_avail(fifo)
	if (kfifo_avail(&apu->audio_fifo) < APU_FRAME_BYTES) { /* If there isn't space for a frame */
		/* Full: without O_NONBLOCK sleep until the interrupt takes a grain */
		if (file->f_flags & O_NONBLOCK) {
			ret = -EAGAIN;
			goto unlock;
		}
		// Sleeps until condition is true or a signal arrives. 0 on success, -ERESTARTSYS on a signal
		// macro: wait_event_interruptible(wq_head, condition)
		ret = wait_event_interruptible(apu->wait_queue,
					       kfifo_avail(&apu->audio_fifo) >= APU_FRAME_BYTES);
		if (ret) /* On error goto unlock*/
			goto unlock;
	}

	/*
	 * Copy as much as fits. The kfifo only ever moves multiples of 4 bytes,
	 * so the free room and the bytes copied are whole frames too.
	 */
	// Copies at most len bytes from user space into the kfifo, the count in *copied. 0 on success, -EFAULT on a bad address
	// macro: kfifo_from_user(fifo, from, len, copied)
	ret = kfifo_from_user(&apu->audio_fifo, buf, count, &copied);
	if (!ret)
		ret = copied;	/* bytes taken: write() returns them */

unlock:
	mutex_unlock(&apu->write_lock);
	return ret;
}

/**
 * apu_poll() - tell whether write() would take audio without sleeping
 * @file: the open file
 * @wait: the poll table of poll() or select()
 *
 * Return: EPOLLOUT | EPOLLWRNORM when the kfifo has room for a frame, 0
 * otherwise.
 */
static __poll_t apu_poll(struct file *file, poll_table *wait)
{
	struct apu_device *apu = container_of(file->private_data, struct apu_device, misc);

	/* Add the queue woken by the interrupt, so poll() wakes up when a grain goes */
	// Adds the wait queue to those poll() sleeps on
	// void poll_wait(struct file *filp, wait_queue_head_t *wait_address, poll_table *p);
	poll_wait(file, &apu->wait_queue, wait);

	if (kfifo_avail(&apu->audio_fifo) >= APU_FRAME_BYTES)
		return EPOLLOUT | EPOLLWRNORM;	/* writable */
	return 0;	/* full: poll() sleeps */
}

/* The functions the kernel calls for the system calls on /dev/apu */
static const struct file_operations apu_fops = {
	.owner = THIS_MODULE,	/* rmmod refused while /dev/apu is open */
	.open = apu_open,
	.release = apu_release,
	.write = apu_write,
	.poll = apu_poll,
};

//////////////////// platform driver ////////////////////
/**
 * apu_probe() - take the APU described by a node of the device tree
 * @pdev: the platform device the kernel created from the node
 *
 * Maps the window of the APU, keeps its clock on, writes example_mix into
 * the shader memory, requests the grain interrupt, runs the first grain by
 * hand if one is already waiting and creates /dev/apu. The resources taken
 * with devm_*() are released by the kernel after remove(); misc_register()
 * has no devm_ version, so remove() deletes /dev/apu by hand.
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
	// Gives the number of elements of an array, 49 here
	// macro: ARRAY_SIZE(arr)
	if (volume_db > 0 || -volume_db >= (int)ARRAY_SIZE(apu_db_to_gain))
		return dev_err_probe(dev, -EINVAL, "volume_db %d out of 0 to -48\n", volume_db);

	/* Allocate the state of this APU, all fields at zero (empty counters, no flags) */
	// Allocates kernel memory filled with zeros, freed automatically when the device is removed. NULL on error
	// void *devm_kzalloc(struct device *dev, size_t size, gfp_t gfp);
	apu = devm_kzalloc(dev, sizeof(*apu), GFP_KERNEL);
	if (!apu)
		return -ENOMEM;
	apu->dev = dev;
	apu->grain_volume = apu_db_to_gain[-volume_db];	/* dB to Q8.8: -12 dB gives 64 */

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
	ret = devm_mutex_init(dev, &apu->write_lock);
	if (ret)
		return ret;

	/* The kfifo and its queue, empty, before the interrupt that reads them */
	// Initializes a kfifo declared with DECLARE_KFIFO(), empty
	// macro: INIT_KFIFO(fifo)
	INIT_KFIFO(apu->audio_fifo);
	// Initializes a wait queue, empty
	// macro: init_waitqueue_head(wq_head)
	init_waitqueue_head(&apu->wait_queue);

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

	/* Last, when everything it uses is ready: from here a process can open it */
	apu->misc.minor = MISC_DYNAMIC_MINOR;	/* any free minor of the misc major, 10 */
	apu->misc.name = "apu";			/* /dev/apu, created by devtmpfs */
	apu->misc.fops = &apu_fops;
	apu->misc.parent = dev;			/* /sys/class/misc/apu links to the APU */
	// Registers a misc device and creates its node in /dev. Negative on error
	// int misc_register(struct miscdevice *misc);
	ret = misc_register(&apu->misc);
	if (ret)
		return dev_err_probe(dev, ret, "cannot register /dev/apu\n");

	// Prints an information message prefixed with the name of the driver and of the device
	// macro: dev_info(dev, fmt, ...)
	dev_info(dev, "/dev/apu ready, volume %d dB, IRQ %d\n", volume_db, irq);

	return 0;
}

/**
 * apu_remove() - release the APU
 * @pdev: the platform device of the APU
 *
 * Removes /dev/apu and prints the counters. devm releases the IRQ, the
 * mutexes, the mapping and the clock afterwards.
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

	/* First, so that no process opens it while the rest goes away */
	// Removes a misc device registered with misc_register() and its node in /dev
	// void misc_deregister(struct miscdevice *misc);
	misc_deregister(&apu->misc);

	/* About 187.5 interrupts per second are expected: 48000 / 256 */
	dev_info(&pdev->dev, "removed: %u interrupts in %u ms, %u timeouts, %u underruns\n",
		 apu->interrupts, elapsed_ms, apu->timeouts, apu->underruns);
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
