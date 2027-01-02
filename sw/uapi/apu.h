/* SPDX-License-Identifier: GPL-2.0 */
/*
 * apu.h - interface between the APU driver and user space
 *
 * Audio is written to /dev/apu with write(): S16_LE, 48 kHz, two
 * interleaved channels, in multiples of APU_FRAME_BYTES. The driver in
 * sw/drivers/apu/ and the applications in sw/apps/ both include it, so
 * that the two sides cannot disagree on these numbers.
 */
#ifndef APU_H
#define APU_H

#define APU_SAMPLE_RATE 48000		/* frames per second of the codec */
#define APU_FRAME_BYTES 4		    /* one frame: left then right sample, S16_LE, 2 bytes each */
#define APU_GRAIN_FRAMES 256		/* frames the APU plays at every grain interrupt */
#define APU_GRAIN_BYTES (APU_GRAIN_FRAMES * APU_FRAME_BYTES)	/* 1024 */

#define APU_FIFO_GRAINS 8  /* Buffer of the driver between write() 
                               and the APU: 8 grains, 43 ms of audio */
#define APU_FIFO_BYTES (APU_FIFO_GRAINS * APU_GRAIN_BYTES)	/* 8192 */

#endif /* APU_H */
