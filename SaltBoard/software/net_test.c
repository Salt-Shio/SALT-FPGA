/*
 * net_test: on-board network test of SaltBoard (SALT-FPGA docs/SNN/Plan, PS-PL Plan Part 5 network on board, item 8).
 *
 * For each sample: write the N events into the input BRAM, let the player send them on time through the
 * microsecond-to-millisecond converter into the network SaltConvFCNet, let ResultSender hand every network update
 * (t, update number, n_out membrane values) and a trailer (update count, dropped count) to the AXI DMA, and compare
 * what the DMA wrote to DDR (u-dma-buf buffer) with the answer file.
 *
 * Files (SaltNET/scripts/board/gen_board_transfer_input.py and gen_board_net_answer.py write them):
 *   case list   : one sample per line, "<input file> <answer file>", relative to the directory of the list
 *   input file  : cycles_per_us <k> / count <N> / event <16 hex digits> x N (same format as transfer_test)
 *   answer file : neurons <n_out> / count <m> / update <t> <V_0> ... <V_{n_out-1}> x m; line n is update number n
 *
 * Records the DMA writes (spec of Part 4 result sender): 16-bit slots, little endian, a record is
 * ceil((3 + n_out) * 16 / 128) words of 16 bytes. Update: slot 0 t, slots 1-2 update number (low half first),
 * slot 3 + i V_i (signed), the rest 0. The last record is the trailer: slots 0-1 update count, slots 2-3 dropped count,
 * the rest 0.
 *
 * A sample FAILs when: the DMA does not finish within 2 s or reports an error; the received length is not a whole
 * number of records (at least one); a received update differs from the answer line of its number; an update number is
 * not larger than the one before or not below the update count; the trailer's update count differs from the answer's
 * line count; received + dropped differs from the update count; padding slots are not 0; GPIO channel 2 does not read
 * send_done 0 last_accepted 0 idle 1 within 10 ms after reset (the network clears its memory first, idle 0 meanwhile),
 * does not read 1 1 1 after the DMA finished, or idle never read 0 in the sample (read while waiting in steps 4 and 7).
 * These checks catch a bit stuck at 0 or 1 and idle swapped with another bit. They cannot tell send_done from
 * last_accepted: both turn 1 a few cycles apart.
 * Dropped updates are listed, not a failure: the update numbers let the comparison skip them.
 *
 * Usage (on the board, after load-salt-board.sh <wrap|saturate> loaded the PL and u-dma-buf):
 *     sudo ./net_test [--k <1..255>] [--inject flip|drop|lose|count|nodma] cases/net_cases_<wrap|saturate>.txt
 *   --k : play every sample with this k instead of the k in its input file (k = 1: as fast as the network takes
 *         events). The answer does not depend on k: the network sees the event times, not when they arrive.
 *   --inject (reverse tests; spec item 8):
 *     flip  : flip bit 0 of V_0 in the middle answer line before comparing  -> that update FAILs
 *     drop  : take out the middle received update and add 1 to the trailer's dropped count -> PASS, 1 dropped
 *     lose  : take out the middle received update, dropped count unchanged  -> count FAILs
 *     count : write floor(N / 2) to the GPIO instead of N                    -> update count FAILs
 *     nodma : do not give the DMA its buffer (skip step 5)                   -> 2 s timeout FAILs, GPIO channel 2 = 1 1 1
 *
 * Output: one line per sample, "<input> received <r> dropped <d> updates <u> answer <a> mismatched <m> PASS|FAIL",
 * with details under a FAIL; last line "ALL PASS" or "FAIL"; exit status 0 only for ALL PASS.
 * A failing sample writes what came back to received_<input>.bin (in the current directory).
 *
 * Steps for one sample (Part 2 item 9, changed in steps 3, 4 and 8):
 *   1 GPIO: reset, put N and k                2 write the N events into the input BRAM
 *   3 fill (answer lines + 1) records of the buffer with ones
 *   4 GPIO: release reset, wait until channel 2 reads 0 0 1 (10 ms limit)
 *   5 DMA: clear the done bit, write buffer address and size
 *   6 GPIO: start                             7 poll the DMA status until done (2 s limit)
 *   8 compare the records with the answer, check channel 2 reads 1 1 1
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

/* GPIO channel 1 bits (Part 2 item 5) */
#define GPIO_RST_N        (1u << 0)
#define GPIO_START        (1u << 1)
#define GPIO_K_SHIFT      8
#define GPIO_N_SHIFT      16
/* GPIO channel 2 bits (Part 5 item 5) */
#define GPIO_SEND_DONE     (1u << 0)
#define GPIO_LAST_ACCEPTED (1u << 1)
#define GPIO_IDLE          (1u << 2)
#define GPIO_CHAIN_BITS    (GPIO_SEND_DONE | GPIO_LAST_ACCEPTED | GPIO_IDLE)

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

/* ResultSender records (Part 4) */
#define SLOT_BITS     16
#define WORD_BYTES    16            /* one 128-bit stream word */
#define SLOTS_PER_U64 4
#define MAX_NEURONS   64

#define DONE_TIMEOUT_NS  2000000000LL   /* a sample takes at most 307 ms to send */
#define RESET_TIMEOUT_NS 100000000LL
#define CLEAR_TIMEOUT_NS 10000000LL     /* step 4: after reset the network clears its neuron memory, one address a cycle */
#define FILLER 0xFFFFFFFFFFFFFFFFULL    /* step 3: a word the DMA did not write stays like this */

enum inject { INJECT_NONE, INJECT_FLIP, INJECT_DROP, INJECT_LOSE, INJECT_COUNT, INJECT_NODMA };

struct board {
	volatile uint32_t *bram;    /* 32-bit accesses: M_AXI_HPM0_FPD is 32 bits wide */
	volatile uint32_t *gpio;
	volatile uint32_t *dma;
	volatile uint64_t *buffer;  /* u-dma-buf, opened with O_SYNC (not cached) */
	uint64_t buffer_phys;
	uint64_t buffer_size;
};

struct input_file {
	unsigned cycles_per_us;
	unsigned count;
	uint64_t events[MAX_EVENTS];
};

struct answer_file {
	unsigned neurons;
	unsigned count;
	int32_t *times;       /* times[n]: t of update n */
	int32_t *membranes;   /* membranes[n * neurons + i]: V_i of update n */
};

/* One received update record */
struct update_record {
	uint32_t number;
	int32_t time;
	int32_t membranes[MAX_NEURONS];
	bool padding_zero;
};

/* What step 8 found for one sample */
struct sample_result {
	bool pass;
	unsigned received;
	unsigned long long dropped;
	unsigned long long updates;
	unsigned mismatched;
	char reason[512];
	char first_mismatch[512];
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

/* Bytes of one record: ceil((3 + n_out) slots * 16 bits / 128) words of 16 bytes */
static size_t record_bytes(unsigned neurons)
{
	unsigned slots = 3 + neurons;
	return (size_t)((slots * SLOT_BITS + WORD_BYTES * 8 - 1) / (WORD_BYTES * 8)) * WORD_BYTES;
}

/* Slot of a record in the buffer: the DMA writes the low byte of a word at the lower address */
static uint16_t buffer_slot(const volatile uint64_t *buffer, size_t record_offset, unsigned slot)
{
	uint64_t word = buffer[record_offset / 8 + slot / SLOTS_PER_U64];
	return (uint16_t)(word >> (SLOT_BITS * (slot % SLOTS_PER_U64)));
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

/* Soft reset of the DMA (clears what an earlier run or a failed sample left), then RS = 1 */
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
 * Input and answer files
 * --------------------------------------------------------------- */
static bool read_input(const char *path, struct input_file *in)
{
	FILE *fp = fopen(path, "r");
	if (!fp) {
		fprintf(stderr, "%s: %s\n", path, strerror(errno));
		return false;
	}
	bool ok = fscanf(fp, " cycles_per_us %u", &in->cycles_per_us) == 1 && fscanf(fp, " count %u", &in->count) == 1;
	if (ok && (in->cycles_per_us < 1 || in->cycles_per_us > MAX_CYCLES_PER_US || in->count < 1 || in->count > MAX_EVENTS)) {
		fprintf(stderr, "%s: k = %u or N = %u out of range\n", path, in->cycles_per_us, in->count);
		ok = false;
	}
	for (unsigned i = 0; ok && i < in->count; i++) {
		if (fscanf(fp, " event %" SCNx64, &in->events[i]) != 1) {
			fprintf(stderr, "%s: event %u missing\n", path, i);
			ok = false;
		}
	}
	fclose(fp);
	return ok;
}

static void free_answer(struct answer_file *a)
{
	free(a->times);
	free(a->membranes);
	a->times = NULL;
	a->membranes = NULL;
}

static bool read_answer(const char *path, struct answer_file *a)
{
	FILE *fp = fopen(path, "r");
	if (!fp) {
		fprintf(stderr, "%s: %s\n", path, strerror(errno));
		return false;
	}
	bool ok = fscanf(fp, " neurons %u", &a->neurons) == 1 && fscanf(fp, " count %u", &a->count) == 1;
	if (ok && (a->neurons < 1 || a->neurons > MAX_NEURONS)) {
		fprintf(stderr, "%s: neurons = %u out of 1..%d\n", path, a->neurons, MAX_NEURONS);
		ok = false;
	}
	if (ok) {
		a->times = calloc(a->count + 1, sizeof *a->times);
		a->membranes = calloc((size_t)(a->count + 1) * a->neurons, sizeof *a->membranes);
		if (!a->times || !a->membranes) {
			fprintf(stderr, "%s: out of memory for %u updates\n", path, a->count);
			ok = false;
		}
	}
	for (unsigned n = 0; ok && n < a->count; n++) {
		if (fscanf(fp, " update %" SCNd32, &a->times[n]) != 1) {
			fprintf(stderr, "%s: update %u missing\n", path, n);
			ok = false;
		}
		for (unsigned i = 0; ok && i < a->neurons; i++) {
			if (fscanf(fp, " %" SCNd32, &a->membranes[(size_t)n * a->neurons + i]) != 1) {
				fprintf(stderr, "%s: update %u, V_%u missing\n", path, n, i);
				ok = false;
			}
		}
	}
	fclose(fp);
	if (!ok) {
		free_answer(a);
	}
	return ok;
}

static void save_received(const struct board *b, const char *input_name, size_t bytes)
{
	char path[512];
	snprintf(path, sizeof path, "received_%s.bin", input_name);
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

/* Where the chain stopped, from GPIO channel 2 (spec item 5) */
static const char *stuck_stage(uint32_t status)
{
	if (!(status & GPIO_SEND_DONE)) {
		return "the player did not send all events (the network kept refusing)";
	}
	if (!(status & GPIO_LAST_ACCEPTED)) {
		return "the last event did not reach the network (stuck in the microsecond-to-millisecond converter)";
	}
	if (!(status & GPIO_IDLE)) {
		return "the network kept computing";
	}
	return "the network finished: stuck in ResultSender or the DMA";
}

/* "send_done <0|1> last_accepted <0|1> idle <0|1>" */
static void describe_chain(uint32_t status, char *out, size_t size)
{
	snprintf(out, size, "send_done %d last_accepted %d idle %d", !!(status & GPIO_SEND_DONE),
	         !!(status & GPIO_LAST_ACCEPTED), !!(status & GPIO_IDLE));
}

/* Step 4: after reset release, wait until channel 2 reads 0 0 1 (memory cleared, nothing sent yet).
 * Returns false on timeout; *status is the last read. Sets *saw_busy when a read had idle 0. */
static bool wait_chain_cleared(const struct board *b, uint32_t *status, bool *saw_busy)
{
	int64_t start = now_ns();
	for (;;) {
		*status = reg_read(b->gpio, GPIO2_DATA) & GPIO_CHAIN_BITS;
		if (!(*status & GPIO_IDLE)) {
			*saw_busy = true;
		}
		if (*status == GPIO_IDLE) {
			return true;
		}
		if (now_ns() - start > CLEAR_TIMEOUT_NS) {
			return false;
		}
	}
}

/* ---------------------------------------------------------------
 * Step 8: compare the records the DMA wrote with the answer (rules in the file header)
 * --------------------------------------------------------------- */
/* V_i of answer line number; --inject flip changes bit 0 of V_0 in the middle line */
static int32_t expected_membrane(const struct answer_file *a, uint32_t number, unsigned i, enum inject inject)
{
	int32_t expected = a->membranes[(size_t)number * a->neurons + i];
	if (inject == INJECT_FLIP && number == a->count / 2 && i == 0) {
		expected ^= 1;
	}
	return expected;
}

/* Received update record n of the buffer */
static void read_update_record(const volatile uint64_t *buffer, size_t one_record, unsigned neurons, unsigned n,
                               struct update_record *rec)
{
	size_t offset = (size_t)n * one_record;
	unsigned slots_per_record = (unsigned)(one_record * 8 / SLOT_BITS);
	rec->time = buffer_slot(buffer, offset, 0);
	rec->number = buffer_slot(buffer, offset, 1) | ((uint32_t)buffer_slot(buffer, offset, 2) << 16);
	for (unsigned i = 0; i < neurons; i++) {
		rec->membranes[i] = (int16_t)buffer_slot(buffer, offset, 3 + i);
	}
	rec->padding_zero = true;
	for (unsigned slot = 3 + neurons; slot < slots_per_record; slot++) {
		rec->padding_zero &= buffer_slot(buffer, offset, slot) == 0;
	}
}

/* "first mismatch" line: the received record and, when its number is in the answer, the answer line */
static void describe_mismatch(const struct answer_file *a, enum inject inject, unsigned n, long long previous_number,
                              const struct update_record *rec, char *text, size_t size)
{
	size_t len = 0;
	len += snprintf(text + len, size - len, "first mismatch: record %u, update number %" PRIu32 " (previous %lld), t %" PRId32
	                ", V", n, rec->number, previous_number, rec->time);
	for (unsigned i = 0; i < a->neurons && len < size; i++) {
		len += snprintf(text + len, size - len, " %" PRId32, rec->membranes[i]);
	}
	if (rec->number < a->count && len < size) {
		len += snprintf(text + len, size - len, "; answer t %" PRId32 ", V", a->times[rec->number]);
		for (unsigned i = 0; i < a->neurons && len < size; i++) {
			len += snprintf(text + len, size - len, " %" PRId32, expected_membrane(a, rec->number, i, inject));
		}
	}
	if (!rec->padding_zero && len < size) {
		snprintf(text + len, size - len, "; padding slots not 0");
	}
}

static void compare_records(const volatile uint64_t *buffer, uint32_t received_bytes, uint64_t buffer_size,
                            const struct answer_file *a, enum inject inject, struct sample_result *r)
{
	size_t one_record = record_bytes(a->neurons);
	if (received_bytes < one_record || received_bytes % one_record != 0 || received_bytes > buffer_size) {
		r->pass = false;
		snprintf(r->reason, sizeof r->reason, "length: received %u bytes, not a whole number of %zu-byte records",
		         received_bytes, one_record);
		return;
	}

	/* the last record is the trailer */
	unsigned record_count = received_bytes / one_record;
	unsigned slots_per_record = (unsigned)(one_record * 8 / SLOT_BITS);
	size_t trailer_offset = (size_t)(record_count - 1) * one_record;
	r->updates = buffer_slot(buffer, trailer_offset, 0) | ((unsigned long long)buffer_slot(buffer, trailer_offset, 1) << 16);
	r->dropped = buffer_slot(buffer, trailer_offset, 2) | ((unsigned long long)buffer_slot(buffer, trailer_offset, 3) << 16);
	bool trailer_padding_zero = true;
	for (unsigned slot = 4; slot < slots_per_record; slot++) {
		trailer_padding_zero &= buffer_slot(buffer, trailer_offset, slot) == 0;
	}

	/* received updates, in the order they came; --inject drop and lose take out the middle one */
	struct update_record *records = calloc(record_count, sizeof *records);
	if (!records) {
		fprintf(stderr, "out of memory for %u records\n", record_count);
		exit(2);
	}
	r->received = record_count - 1;
	for (unsigned n = 0; n < r->received; n++) {
		read_update_record(buffer, one_record, a->neurons, n, &records[n]);
	}
	if ((inject == INJECT_DROP || inject == INJECT_LOSE) && r->received > 0) {
		unsigned taken = r->received / 2;
		memmove(&records[taken], &records[taken + 1], (r->received - taken - 1) * sizeof *records);
		r->received--;
		if (inject == INJECT_DROP) {
			r->dropped++;
		}
	}

	/* every received update against the answer line of its number */
	long long previous_number = -1;
	for (unsigned n = 0; n < r->received; n++) {
		const struct update_record *rec = &records[n];
		bool record_ok = rec->padding_zero && (long long)rec->number > previous_number && rec->number < r->updates
		                 && rec->number < a->count && rec->time == (a->times[rec->number] & 0xFFFF);
		for (unsigned i = 0; record_ok && i < a->neurons; i++) {
			record_ok = rec->membranes[i] == expected_membrane(a, rec->number, i, inject);
		}
		if (!record_ok) {
			if (r->mismatched == 0) {
				describe_mismatch(a, inject, n, previous_number, rec, r->first_mismatch, sizeof r->first_mismatch);
			}
			r->mismatched++;
		}
		previous_number = rec->number;
	}
	free(records);

	if (r->mismatched > 0) {
		r->pass = false;
		snprintf(r->reason, sizeof r->reason, "%u of %u received updates differ from the answer", r->mismatched,
		         r->received);
	} else if (r->updates != a->count) {
		r->pass = false;
		snprintf(r->reason, sizeof r->reason, "update count %llu, answer has %u lines", r->updates, a->count);
	} else if (r->received + r->dropped != r->updates) {
		r->pass = false;
		snprintf(r->reason, sizeof r->reason, "received %u + dropped %llu != update count %llu", r->received, r->dropped,
		         r->updates);
	} else if (!trailer_padding_zero) {
		r->pass = false;
		snprintf(r->reason, sizeof r->reason, "trailer padding slots not 0");
	}
}

/* ---------------------------------------------------------------
 * One sample
 * --------------------------------------------------------------- */
static bool run_sample(struct board *b, const char *input_name, const struct input_file *in,
                       const struct answer_file *a, unsigned cycles_per_us, enum inject inject)
{
	unsigned gpio_count = inject == INJECT_COUNT ? in->count / 2 : in->count;
	uint32_t fields = ((uint32_t)gpio_count << GPIO_N_SHIFT) | ((uint32_t)cycles_per_us << GPIO_K_SHIFT);
	size_t one_record = record_bytes(a->neurons);
	size_t filled_bytes = (size_t)(a->count + 1) * one_record;

	/* 1 reset, N and k */
	reg_write(b->gpio, GPIO_DATA, fields);

	/* 2 events into the input BRAM, low 32 bits first */
	for (unsigned i = 0; i < in->count; i++) {
		b->bram[2 * i] = (uint32_t)in->events[i];
		b->bram[2 * i + 1] = (uint32_t)(in->events[i] >> 32);
	}

	/* 3 fill the part of the buffer this sample should write */
	for (size_t i = 0; i < filled_bytes / 8; i++) {
		b->buffer[i] = FILLER;
	}
	__sync_synchronize();

	/* 4 release reset, wait until the network has cleared its memory and nothing has been sent: channel 2 reads 0 0 1 */
	reg_write(b->gpio, GPIO_DATA, fields | GPIO_RST_N);
	uint32_t cleared_status;
	bool saw_busy = false;   /* idle read 0 at least once (clearing or computing): the idle bit is not stuck at 1 */
	bool cleared = wait_chain_cleared(b, &cleared_status, &saw_busy);

	struct sample_result result = {.pass = true};
	char chain_text[64];
	char chain_problem[160] = "";
	uint32_t received_bytes = 0;

	if (!cleared) {
		describe_chain(cleared_status, chain_text, sizeof chain_text);
		result.pass = false;
		snprintf(result.reason, sizeof result.reason, "GPIO channel 2 not 0 0 1 within %lld ms after reset: %s",
		         CLEAR_TIMEOUT_NS / 1000000, chain_text);
	} else {
		/* 5 DMA ready before the player starts: the network output cannot wait. The done bit is cleared even with
		 * nodma, so a done bit left by the previous sample is not taken as this sample finishing. */
		reg_write(b->dma, S2MM_DMASR, DMASR_IOC);
		if (inject != INJECT_NODMA) {
			reg_write(b->dma, S2MM_DA, (uint32_t)b->buffer_phys);
			reg_write(b->dma, S2MM_LENGTH, (uint32_t)b->buffer_size);
		}

		/* 6 start: 0 -> 1 */
		reg_write(b->gpio, GPIO_DATA, fields | GPIO_RST_N | GPIO_START);

		/* 7 wait for done or an error, watching for idle 0 on the way */
		int64_t start = now_ns();
		uint32_t status;
		bool timed_out = false;
		for (;;) {
			if (!(reg_read(b->gpio, GPIO2_DATA) & GPIO_IDLE)) {
				saw_busy = true;
			}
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

		/* 8 compare; the trailer goes out only after sample_done, so channel 2 must read 1 1 1 by now */
		uint32_t chain_status = reg_read(b->gpio, GPIO2_DATA) & GPIO_CHAIN_BITS;
		received_bytes = reg_read(b->dma, S2MM_LENGTH);
		describe_chain(chain_status, chain_text, sizeof chain_text);

		if (timed_out || (status & DMASR_ERRORS) || !(status & DMASR_IOC)) {
			result.pass = false;
			snprintf(result.reason, sizeof result.reason, "%s: DMASR 0x%08x, GPIO channel 2 %s: %s",
			         timed_out ? "DMA not done after 2 s" : "DMA error", status, chain_text, stuck_stage(chain_status));
		} else {
			compare_records(b->buffer, received_bytes, b->buffer_size, a, inject, &result);
			if (chain_status != GPIO_CHAIN_BITS) {
				result.pass = false;
				snprintf(chain_problem, sizeof chain_problem, "GPIO channel 2 after the DMA finished: %s, expected 1 1 1",
				         chain_text);
			} else if (!saw_busy) {
				result.pass = false;
				snprintf(chain_problem, sizeof chain_problem,
				         "GPIO channel 2 idle never read 0 (not while clearing after reset, not while computing)");
			}
		}
	}

	printf("%s received %u dropped %llu updates %llu answer %u mismatched %u %s\n", input_name, result.received,
	       result.dropped, result.updates, a->count, result.mismatched, result.pass ? "PASS" : "FAIL");
	if (!result.pass) {
		if (result.reason[0]) {
			printf("    %s\n", result.reason);
		}
		if (result.first_mismatch[0]) {
			printf("    %s\n", result.first_mismatch);
		}
		if (chain_problem[0]) {
			printf("    %s\n", chain_problem);
		}
		if (cleared) {
			size_t save_bytes = filled_bytes;
			if (received_bytes > save_bytes && received_bytes <= b->buffer_size) {
				save_bytes = received_bytes;
			}
			save_received(b, input_name, save_bytes);
		}
	}

	/* the next sample starts from reset; a failed sample also resets the DMA so leftovers do not reach the next one */
	reg_write(b->gpio, GPIO_DATA, fields);
	if (!result.pass && !dma_reset_and_run(b)) {
		fprintf(stderr, "cannot reset the DMA after a failed sample\n");
	}
	return result.pass;
}

/* ---------------------------------------------------------------
 * main
 * --------------------------------------------------------------- */
static void usage(const char *program)
{
	fprintf(stderr, "usage: sudo %s [--k <1..255>] [--inject flip|drop|lose|count|nodma] <case list>\n", program);
}

int main(int argc, char **argv)
{
	static const struct {
		const char *name;
		enum inject inject;
	} injects[] = {
		{"flip", INJECT_FLIP}, {"drop", INJECT_DROP}, {"lose", INJECT_LOSE}, {"count", INJECT_COUNT}, {"nodma", INJECT_NODMA},
	};
	enum inject inject = INJECT_NONE;
	unsigned cycles_per_us_override = 0;   /* 0: use the k of each input file */
	int arg = 1;
	while (arg + 1 < argc && strncmp(argv[arg], "--", 2) == 0) {
		bool known = false;
		if (strcmp(argv[arg], "--inject") == 0 && inject == INJECT_NONE) {
			for (size_t i = 0; i < sizeof injects / sizeof injects[0]; i++) {
				if (strcmp(argv[arg + 1], injects[i].name) == 0) {
					inject = injects[i].inject;
					known = true;
				}
			}
		} else if (strcmp(argv[arg], "--k") == 0 && cycles_per_us_override == 0) {
			char *end;
			unsigned long k = strtoul(argv[arg + 1], &end, 10);
			if (*argv[arg + 1] != '\0' && *end == '\0' && k >= 1 && k <= MAX_CYCLES_PER_US) {
				cycles_per_us_override = (unsigned)k;
				known = true;
			}
		}
		if (!known) {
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

	/* input and answer files are relative to the directory of the list */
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

	static struct input_file input;
	char input_name[256];
	char answer_name[256];
	unsigned total = 0;
	unsigned failed = 0;
	while (fscanf(list, "%255s %255s", input_name, answer_name) == 2) {
		char path[1024];
		struct answer_file answer = {0};
		total++;
		snprintf(path, sizeof path, "%s%s", list_dir, input_name);
		bool input_ok = read_input(path, &input);
		snprintf(path, sizeof path, "%s%s", list_dir, answer_name);
		if (!input_ok || !read_answer(path, &answer)) {
			printf("%s FAIL\n    cannot read the input or the answer file\n", input_name);
			failed++;
			continue;
		}
		if ((size_t)(answer.count + 1) * record_bytes(answer.neurons) > board.buffer_size) {
			printf("%s FAIL\n    %u updates do not fit the %" PRIu64 "-byte buffer\n", input_name, answer.count,
			       board.buffer_size);
			failed++;
		} else if (!run_sample(&board, input_name, &input, &answer,
		                       cycles_per_us_override ? cycles_per_us_override : input.cycles_per_us, inject)) {
			failed++;
		}
		free_answer(&answer);
	}
	fclose(list);

	if (total == 0) {
		printf("FAIL\n    no sample in %s\n", list_path);
		return 1;
	}
	if (failed == 0) {
		printf("ALL PASS (%u samples)\n", total);
		return 0;
	}
	printf("FAIL (%u of %u samples)\n", failed, total);
	return 1;
}
