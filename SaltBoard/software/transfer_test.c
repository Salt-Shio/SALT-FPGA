/*
 * transfer_test: on-board transfer test of SaltBoard (SALT-FPGA docs/SNN/Plan, PS-PL Plan Part 2 transfer on board).
 *
 * For each case file: write the N events into the input BRAM, let the player send them on time, let the AXI DMA
 * write them back to DDR (u-dma-buf buffer), and check that what came back is what was written.
 * The case file itself is the answer: no separate answer file.
 *
 * Case file (same format as SaltNET/scripts/board/gen_event_player_mem.py):
 *     cycles_per_us <k>
 *     count <N>
 *     event <16 hex digits>   x N
 * Case list: one case file name per line, relative to the directory of the list file
 * (written by SaltNET/scripts/board/gen_board_transfer_input.py).
 *
 * Usage (on the board, after load-salt-board.sh loaded the PL and u-dma-buf):
 *     sudo ./transfer_test [--inject flip|count|nodma] cases/board_transfer_cases.txt
 *   --inject (reverse tests, every case should FAIL):
 *     flip  : flip one bit of the expected word N/2 before comparing  -> that word FAILs
 *     count : write N - 1 to the GPIO instead of N (cases with N >= 2) -> length FAILs
 *     nodma : do not give the DMA its buffer (skip step 5)            -> 2 s timeout FAILs
 *
 * Output: one line per case, "<case> PASS" or "<case> FAIL", with details under a FAIL; last line "ALL PASS" or
 * "FAIL"; exit status 0 only for ALL PASS. A failing case writes what came back to received_<case>.bin
 * (in the current directory).
 *
 * Steps for one case (spec item 9):
 *   1 GPIO: reset the player, put N and k     2 write the N events into the input BRAM
 *   3 fill the first N * 8 bytes of the buffer with ones
 *   4 GPIO: release reset                     5 DMA: clear the done bit, write buffer address and size
 *   6 GPIO: start                             7 poll the DMA status until done (2 s limit)
 *   8 check length, every word, send_done
 */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <inttypes.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <time.h>
#include <unistd.h>

/* ---------------------------------------------------------------
 * Address map (SaltBoard/scripts/create_project.tcl)
 * --------------------------------------------------------------- */
#define BRAM_BASE 0xA0000000UL
#define BRAM_SIZE 0x4000UL          /* 2048 words of 64 bits */
#define GPIO_BASE 0xA0010000UL
#define DMA_BASE  0xA0020000UL
#define REG_MAP_SIZE 0x1000UL       /* registers used are all in the first page */

#define MAX_EVENTS 2047             /* N is 11 bits */
#define MAX_CYCLES_PER_US 255       /* k is 8 bits */

/* AXI GPIO (PG144): channel 1 data, channel 2 data */
#define GPIO_DATA  0x00
#define GPIO2_DATA 0x08

/* GPIO channel 1 bits (spec item 5) */
#define GPIO_RST_N        (1u << 0)
#define GPIO_START        (1u << 1)
#define GPIO_K_SHIFT      8
#define GPIO_N_SHIFT      16
/* GPIO channel 2 bits */
#define GPIO_SEND_DONE    (1u << 0)

/* AXI DMA S2MM, direct register mode (PG021) */
#define S2MM_DMACR  0x30
#define S2MM_DMASR  0x34
#define S2MM_DA     0x48
#define S2MM_LENGTH 0x58
#define DMACR_RS    (1u << 0)
#define DMACR_RESET (1u << 2)
#define DMASR_HALTED (1u << 0)
#define DMASR_ERRORS (7u << 4)      /* DMAIntErr, DMASlvErr, DMADecErr */
#define DMASR_IOC   (1u << 12)      /* done; write 1 to clear */
#define DMA_LENGTH_MAX ((1u << 26) - 1)  /* 26-bit length register */

/* u-dma-buf */
#define UDMABUF_DEV  "/dev/udmabuf0"
#define UDMABUF_PHYS "/sys/class/u-dma-buf/udmabuf0/phys_addr"
#define UDMABUF_SIZE "/sys/class/u-dma-buf/udmabuf0/size"

#define DONE_TIMEOUT_NS  2000000000LL   /* a sample takes at most 307 ms to send */
#define RESET_TIMEOUT_NS 100000000LL
#define FILLER 0xFFFFFFFFFFFFFFFFULL    /* step 3: a word the DMA did not write stays like this */

enum inject { INJECT_NONE, INJECT_FLIP, INJECT_COUNT, INJECT_NODMA };

struct board {
	volatile uint32_t *bram;    /* 32-bit accesses: M_AXI_HPM0_FPD is 32 bits wide */
	volatile uint32_t *gpio;
	volatile uint32_t *dma;
	volatile uint64_t *buffer;  /* u-dma-buf, opened with O_SYNC (not cached) */
	uint64_t buffer_phys;
	uint64_t buffer_size;
};

struct test_case {
	unsigned cycles_per_us;
	unsigned count;
	uint64_t events[MAX_EVENTS];
};

/* ---------------------------------------------------------------
 * Small helpers
 * --------------------------------------------------------------- */
static int64_t now_ns(void)
{
	struct timespec ts;
	clock_gettime(CLOCK_MONOTONIC, &ts);
	return (int64_t)ts.tv_sec * 1000000000LL + ts.tv_nsec;
}

static uint32_t reg_read(volatile uint32_t *base, unsigned offset)
{
	return base[offset / 4];
}

static void reg_write(volatile uint32_t *base, unsigned offset, uint32_t value)
{
	base[offset / 4] = value;
}

static void *map_physical(int fd, unsigned long phys, unsigned long size)
{
	void *p = mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, (off_t)phys);
	if (p == MAP_FAILED) {
		fprintf(stderr, "mmap 0x%lx (%lu bytes): %s\n", phys, size, strerror(errno));
		return NULL;
	}
	return p;
}

static bool read_sysfs_number(const char *path, const char *format, unsigned long long *value)
{
	FILE *fp = fopen(path, "r");
	if (!fp) {
		fprintf(stderr, "%s: %s (is u-dma-buf loaded?)\n", path, strerror(errno));
		return false;
	}
	bool ok = fscanf(fp, format, value) == 1;
	fclose(fp);
	if (!ok) {
		fprintf(stderr, "%s: cannot parse\n", path);
	}
	return ok;
}

/* ---------------------------------------------------------------
 * Board setup (once)
 * --------------------------------------------------------------- */
static bool board_open(struct board *b)
{
	int mem_fd = open("/dev/mem", O_RDWR | O_SYNC);
	if (mem_fd < 0) {
		fprintf(stderr, "open /dev/mem: %s (run with sudo)\n", strerror(errno));
		return false;
	}
	b->bram = map_physical(mem_fd, BRAM_BASE, BRAM_SIZE);
	b->gpio = map_physical(mem_fd, GPIO_BASE, REG_MAP_SIZE);
	b->dma = map_physical(mem_fd, DMA_BASE, REG_MAP_SIZE);
	close(mem_fd);
	if (!b->bram || !b->gpio || !b->dma) {
		return false;
	}

	unsigned long long phys, size;
	if (!read_sysfs_number(UDMABUF_PHYS, "%llx", &phys) || !read_sysfs_number(UDMABUF_SIZE, "%llu", &size)) {
		return false;
	}
	if (phys + size > (1ULL << 32)) {
		fprintf(stderr, "u-dma-buf at 0x%llx (%llu bytes) is not below 4 GB; the DMA address is 32 bits\n", phys, size);
		return false;
	}
	b->buffer_phys = phys;
	b->buffer_size = size > DMA_LENGTH_MAX ? DMA_LENGTH_MAX : size;

	int buf_fd = open(UDMABUF_DEV, O_RDWR | O_SYNC);
	if (buf_fd < 0) {
		fprintf(stderr, "open %s: %s\n", UDMABUF_DEV, strerror(errno));
		return false;
	}
	b->buffer = mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_SHARED, buf_fd, 0);
	close(buf_fd);
	if (b->buffer == MAP_FAILED) {
		fprintf(stderr, "mmap %s: %s\n", UDMABUF_DEV, strerror(errno));
		return false;
	}
	return true;
}

/* Soft reset of the DMA (clears what an earlier run or a failed case left), then RS = 1 */
static bool dma_reset_and_run(struct board *b)
{
	reg_write(b->dma, S2MM_DMACR, DMACR_RESET);
	int64_t start = now_ns();
	while (reg_read(b->dma, S2MM_DMACR) & DMACR_RESET) {
		if (now_ns() - start > RESET_TIMEOUT_NS) {
			fprintf(stderr, "DMA reset did not finish, DMACR 0x%08x\n", reg_read(b->dma, S2MM_DMACR));
			return false;
		}
	}
	reg_write(b->dma, S2MM_DMACR, DMACR_RS);
	start = now_ns();
	while (reg_read(b->dma, S2MM_DMASR) & DMASR_HALTED) {
		if (now_ns() - start > RESET_TIMEOUT_NS) {
			fprintf(stderr, "DMA did not leave halted, DMASR 0x%08x\n", reg_read(b->dma, S2MM_DMASR));
			return false;
		}
	}
	return true;
}

/* ---------------------------------------------------------------
 * Case files
 * --------------------------------------------------------------- */
static bool read_case(const char *path, struct test_case *c)
{
	FILE *fp = fopen(path, "r");
	if (!fp) {
		fprintf(stderr, "%s: %s\n", path, strerror(errno));
		return false;
	}
	bool ok = fscanf(fp, " cycles_per_us %u", &c->cycles_per_us) == 1 && fscanf(fp, " count %u", &c->count) == 1;
	if (ok && (c->cycles_per_us < 1 || c->cycles_per_us > MAX_CYCLES_PER_US || c->count < 1 || c->count > MAX_EVENTS)) {
		fprintf(stderr, "%s: k = %u or N = %u out of range\n", path, c->cycles_per_us, c->count);
		ok = false;
	}
	for (unsigned i = 0; ok && i < c->count; i++) {
		if (fscanf(fp, " event %" SCNx64, &c->events[i]) != 1) {
			fprintf(stderr, "%s: event %u missing\n", path, i);
			ok = false;
		}
	}
	fclose(fp);
	return ok;
}

static void save_received(const struct board *b, const char *case_name, size_t bytes)
{
	char path[512];
	snprintf(path, sizeof path, "received_%s.bin", case_name);
	FILE *fp = fopen(path, "wb");
	if (!fp) {
		fprintf(stderr, "    cannot write %s: %s\n", path, strerror(errno));
		return;
	}
	for (size_t i = 0; i < bytes / 8; i++) {
		uint64_t word = b->buffer[i];
		fwrite(&word, sizeof word, 1, fp);
	}
	fclose(fp);
	printf("    received data saved to %s (%zu bytes)\n", path, bytes);
}

/* ---------------------------------------------------------------
 * One case
 * --------------------------------------------------------------- */
static bool run_case(struct board *b, const char *case_name, const struct test_case *c, enum inject inject)
{
	unsigned gpio_count = c->count;
	if (inject == INJECT_COUNT && c->count >= 2) {
		gpio_count = c->count - 1;
	}
	uint32_t fields = ((uint32_t)gpio_count << GPIO_N_SHIFT) | ((uint32_t)c->cycles_per_us << GPIO_K_SHIFT);
	size_t expected_bytes = (size_t)c->count * 8;

	/* 1 reset the player, N and k */
	reg_write(b->gpio, GPIO_DATA, fields);

	/* 2 events into the input BRAM, low 32 bits first */
	for (unsigned i = 0; i < c->count; i++) {
		b->bram[2 * i] = (uint32_t)c->events[i];
		b->bram[2 * i + 1] = (uint32_t)(c->events[i] >> 32);
	}

	/* 3 fill the part of the buffer this case should write */
	for (unsigned i = 0; i < c->count; i++) {
		b->buffer[i] = FILLER;
	}
	__sync_synchronize();

	/* 4 release reset */
	reg_write(b->gpio, GPIO_DATA, fields | GPIO_RST_N);

	/* 5 DMA ready before the player starts. The done bit is cleared even with nodma, so a done bit left by the
	 * previous case is not taken as this case finishing. */
	reg_write(b->dma, S2MM_DMASR, DMASR_IOC);
	if (inject != INJECT_NODMA) {
		reg_write(b->dma, S2MM_DA, (uint32_t)b->buffer_phys);
		reg_write(b->dma, S2MM_LENGTH, (uint32_t)b->buffer_size);
	}

	/* 6 start: 0 -> 1 */
	reg_write(b->gpio, GPIO_DATA, fields | GPIO_RST_N | GPIO_START);

	/* 7 wait for done or an error */
	int64_t start = now_ns();
	uint32_t status;
	bool timed_out = false;
	for (;;) {
		status = reg_read(b->dma, S2MM_DMASR);
		if (status & (DMASR_IOC | DMASR_ERRORS)) {
			break;
		}
		if (now_ns() - start > DONE_TIMEOUT_NS) {
			timed_out = true;
			break;
		}
	}
	__sync_synchronize();

	/* 8 check */
	bool send_done = reg_read(b->gpio, GPIO2_DATA) & GPIO_SEND_DONE;
	uint32_t received_bytes = reg_read(b->dma, S2MM_LENGTH);
	bool pass = true;
	char reason[256] = "";

	if (timed_out || (status & DMASR_ERRORS) || !(status & DMASR_IOC)) {
		pass = false;
		snprintf(reason, sizeof reason, "%s: DMASR 0x%08x, send_done %d",
		         timed_out ? "DMA not done after 2 s" : "DMA error", status, send_done);
	} else if (received_bytes != expected_bytes) {
		pass = false;
		snprintf(reason, sizeof reason, "length: received %u bytes, expected %zu (N = %u)",
		         received_bytes, expected_bytes, c->count);
	} else if (!send_done) {
		pass = false;
		snprintf(reason, sizeof reason, "send_done is 0 after the DMA finished");
	}

	unsigned first_bad = c->count;
	unsigned bad_count = 0;
	unsigned flip_index = c->count / 2;
	for (unsigned i = 0; i < c->count; i++) {
		uint64_t expected = c->events[i];
		if (inject == INJECT_FLIP && i == flip_index) {
			expected ^= 1;
		}
		if (b->buffer[i] != expected) {
			if (bad_count == 0) {
				first_bad = i;
			}
			bad_count++;
		}
	}
	if (bad_count > 0 && pass) {
		pass = false;
		snprintf(reason, sizeof reason, "data: %u of %u words differ", bad_count, c->count);
	}

	printf("%s %s\n", case_name, pass ? "PASS" : "FAIL");
	if (!pass) {
		printf("    %s\n", reason);
		if (bad_count > 0) {
			uint64_t expected = c->events[first_bad] ^ (inject == INJECT_FLIP && first_bad == flip_index ? 1 : 0);
			uint64_t bram_word = ((uint64_t)b->bram[2 * first_bad + 1] << 32) | b->bram[2 * first_bad];
			printf("    first different word %u: expected %016" PRIx64 ", received %016" PRIx64
			       ", input BRAM holds %016" PRIx64 "\n",
			       first_bad, expected, (uint64_t)b->buffer[first_bad], bram_word);
		}
		size_t save_bytes = expected_bytes;
		if (received_bytes > save_bytes && received_bytes <= b->buffer_size) {
			save_bytes = received_bytes;
		}
		save_received(b, case_name, save_bytes);
	}

	/* the next case starts from reset; a failed case also resets the DMA so leftovers do not reach the next one */
	reg_write(b->gpio, GPIO_DATA, fields);
	if (!pass && !dma_reset_and_run(b)) {
		fprintf(stderr, "cannot reset the DMA after a failed case\n");
	}
	return pass;
}

/* ---------------------------------------------------------------
 * main
 * --------------------------------------------------------------- */
static void usage(const char *program)
{
	fprintf(stderr, "usage: sudo %s [--inject flip|count|nodma] <case list>\n", program);
}

int main(int argc, char **argv)
{
	enum inject inject = INJECT_NONE;
	int arg = 1;
	if (arg + 1 < argc && strcmp(argv[arg], "--inject") == 0) {
		const char *mode = argv[arg + 1];
		if (strcmp(mode, "flip") == 0) {
			inject = INJECT_FLIP;
		} else if (strcmp(mode, "count") == 0) {
			inject = INJECT_COUNT;
		} else if (strcmp(mode, "nodma") == 0) {
			inject = INJECT_NODMA;
		} else {
			usage(argv[0]);
			return 2;
		}
		arg += 2;
	}
	if (arg + 1 != argc) {
		usage(argv[0]);
		return 2;
	}
	const char *list_path = argv[arg];

	/* case files are relative to the directory of the list */
	char list_dir[512];
	snprintf(list_dir, sizeof list_dir, "%s", list_path);
	char *slash = strrchr(list_dir, '/');
	if (slash) {
		slash[1] = '\0';
	} else {
		list_dir[0] = '\0';
	}

	FILE *list = fopen(list_path, "r");
	if (!list) {
		fprintf(stderr, "%s: %s\n", list_path, strerror(errno));
		return 2;
	}

	struct board board;
	if (!board_open(&board) || !dma_reset_and_run(&board)) {
		fclose(list);
		return 2;
	}

	static struct test_case test_case;
	char name[256];
	unsigned total = 0;
	unsigned failed = 0;
	while (fscanf(list, "%255s", name) == 1) {
		char path[1024];
		snprintf(path, sizeof path, "%s%s", list_dir, name);
		total++;
		if (!read_case(path, &test_case)) {
			printf("%s FAIL\n    cannot read the case file\n", name);
			failed++;
			continue;
		}
		if ((size_t)test_case.count * 8 > board.buffer_size) {
			printf("%s FAIL\n    N * 8 = %u bytes does not fit the %" PRIu64 "-byte buffer\n",
			       name, test_case.count * 8, board.buffer_size);
			failed++;
			continue;
		}
		if (!run_case(&board, name, &test_case, inject)) {
			failed++;
		}
	}
	fclose(list);

	if (total == 0) {
		printf("FAIL\n    no case in %s\n", list_path);
		return 1;
	}
	if (failed == 0) {
		printf("ALL PASS (%u cases)\n", total);
		return 0;
	}
	printf("FAIL (%u of %u cases)\n", failed, total);
	return 1;
}
