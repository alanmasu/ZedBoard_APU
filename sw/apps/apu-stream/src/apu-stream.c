// SPDX-License-Identifier: GPL-2.0
/*
 * apu-stream.c - play a raw file on /dev/apu with O_NONBLOCK and poll()
 *
 * Usage: apu-stream FILE.raw
 *
 * FILE.raw is S16_LE, 48 kHz, stereo. /dev/apu is opened with O_NONBLOCK,
 * and one poll() waits both for room in the buffer of the driver and for
 * a command on stdin: "p" and Enter pauses or resumes, "q" and Enter quits.
 * During a pause the driver plays silence and counts underruns: the
 * program prints when every pause starts and ends, and at the end the
 * underruns the pauses should give.
 */

#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <stdio.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

#include "apu.h"	/* sw/uapi/apu.h: the audio format shared with the driver */

/*
 * Bytes read from the file at a time: 4 grains, half the buffer of the
 * driver. Any multiple of APU_FRAME_BYTES works; a bigger chunk only means
 * fewer read() calls.
 */
#define CHUNK_BYTES (4 * APU_GRAIN_BYTES)
/*
 * Grain interrupts per second: 48000 frames per second / 256 frames per
 * grain. During a pause the driver sends one grain of silence, and counts
 * one underrun, at every interrupt, so the expected underruns are the
 * seconds of pause times this, minus the APU_FIFO_GRAINS still in the
 * buffer of the driver at every pause, which are played first.
 */
#define GRAINS_PER_SECOND ((double)APU_SAMPLE_RATE / APU_GRAIN_FRAMES)	/* 187.5 */

/* Positions in poll_list */
#define POLL_STDIN 0
#define POLL_APU 1

/* Seconds since an arbitrary start, not changed by the date of the board */
static double now(void)
{
	struct timespec ts;

	clock_gettime(CLOCK_MONOTONIC, &ts);	/* MONOTONIC: never goes back, unlike the date */
	return ts.tv_sec + ts.tv_nsec / 1e9;
}

int main(int argc, char **argv)
{
	char chunk[CHUNK_BYTES];		/* the piece of the file being written */
	char line[16];					/* a command from stdin */
	struct pollfd poll_list[2];		/* what poll() waits for: stdin and /dev/apu */
	unsigned long written = 0;		/* bytes taken by the driver */
	unsigned long eagains = 0;		/* EAGAIN after POLLOUT: must stay 0 */
	unsigned long prefill = 0;		/* bytes written before the first EAGAIN */
	double start;					/* time of the end of the prefill */
	double pause_start = 0;			/* time of the last "p" that paused */
	double paused_total = 0;		/* seconds spent paused */
	int pauses = 0;		/* how many times "p" paused */
	double t;			/* time value to count pauses */
	ssize_t len = 0;	/* bytes in chunk */
	ssize_t off = 0;	/* bytes of chunk already written */
	ssize_t n;			/* result of the last read() or write(): bytes, or -1 on error */
	int paused = 0;		/* 1 after a "p" that paused: nothing is written to /dev/apu */
	int raw_file;		/* file descriptors, as open() gives them */
	int apu_dev;

	if (argc != 2) {
		fprintf(stderr, "usage: %s FILE.raw\n", argv[0]);
		return 1;
	}
	/*
	 * NOTE: open(), not fopen(): poll() and O_NONBLOCK work on file descriptors,
	 * the numbers of the kernel, while a FILE * of stdio adds its own buffer
	 * on top of one.
	 */
	raw_file = open(argv[1], O_RDONLY);
	if (raw_file < 0) {
		perror(argv[1]);
		return 1;
	}
	apu_dev = open("/dev/apu", O_WRONLY | O_NONBLOCK);	/* write() gives EAGAIN instead of sleeping */
	if (apu_dev < 0) {
		perror("/dev/apu");	/* a second process gets "Device or resource busy" */
		return 1;
	}

	/* Fill the buffer of the driver without poll(): the first EAGAIN says it is full */
	for (;;) {
		if (off == len) {			/* chunk all written: read the next one */
			len = read(raw_file, chunk, sizeof(chunk));
			len -= len % APU_FRAME_BYTES;	/* whole frames only, as the driver wants */
			off = 0;
			if (len <= 0)
				break;			/* end of the file, or a read error */
		}
		n = write(apu_dev, chunk + off, len - off);	/* the driver takes what fits */
		if (n < 0) {
			if (errno == EAGAIN)
				break;			/* full: the prefill is over */
			perror("write");
			return 1;
		}
		off += n;
		prefill += n;
	}
	printf("buffer full after %lu bytes (the driver has %d)\n", prefill, APU_FIFO_BYTES);
	start = now();
	written = prefill;

	poll_list[POLL_STDIN].fd = STDIN_FILENO;
	poll_list[POLL_STDIN].events = POLLIN;		/* a line typed on the keyboard */
	poll_list[POLL_APU].fd = apu_dev;
	poll_list[POLL_APU].events = 0;
	while (len > 0) {							/* until the end of the file */

		/* Paused: do not ask for POLLOUT on apu_dev, so poll() waits for stdin only */
		poll_list[POLL_APU].events = paused ? 0 : POLLOUT;
		if (poll(poll_list, 2, -1) < 0) {	/* -1: no timeout */
			perror("poll");
			return 1;
		}

		if (poll_list[POLL_STDIN].revents & POLLIN) {
			n = read(STDIN_FILENO, line, sizeof(line) - 1);
			if (n <= 0) {
				poll_list[POLL_STDIN].fd = -1;	/* stdin closed: poll() ignores it from now on */
			} else if (line[0] == 'q') {
				break;
			} else if (line[0] == 'p') {
				paused = !paused;
				t = now();
				if (paused) {
					pause_start = t;
					pauses++;
					printf("paused at %.3f s\n", t - start);
				} else {
					paused_total += t - pause_start;
					printf("playing at %.3f s, paused for %.3f s\n",
					       t - start, t - pause_start);
				}
			}
		}

		if (poll_list[POLL_APU].revents & POLLOUT) {
			/* poll() said there is space in the buffer of the driver, so this write must not give EAGAIN */
			n = write(apu_dev, chunk + off, len - off);
			if (n < 0) {
				if (errno != EAGAIN) {
					perror("write");
					return 1;
				}
				eagains++;		/* poll() was wrong: counted and printed */
			} else {
				off += n;
				written += n;
			}
			if (off == len) {		/* chunk all written: read the next one */
				len = read(raw_file, chunk, sizeof(chunk));
				len -= len % APU_FRAME_BYTES;
				off = 0;
			}
		}
	}

	if (paused)
		paused_total += now() - pause_start;	/* quit while paused */

	printf("%lu bytes written, %lu EAGAIN after POLLOUT (expected 0)\n", written, eagains);
	/* The first grain after open(), before the first write(), is one more underrun in dmesg */
	printf("paused %d times for %.3f s in all: about %.0f underruns from the pauses\n",
	       pauses, paused_total, paused_total * GRAINS_PER_SECOND - pauses * APU_FIFO_GRAINS);
	close(apu_dev);		/* the driver plays what is left in its buffer */
	close(raw_file);
	return 0;
}
