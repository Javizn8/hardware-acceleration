#include <stdint.h>
#include <stdio.h>

#include "gr_heep.h"
#include "falcon.h"

#define NCOEFF 1024u

static inline void enable_mcycle_counter(void) {
    asm volatile ("csrci mcountinhibit, 1" ::: "memory");
}

static inline uint32_t read_mcycle32(void) {
    uint32_t value;
    asm volatile ("csrr %0, mcycle" : "=r"(value));
    return value;
}

static inline uint32_t mod_q(uint32_t x) {
    return x % 12289u;
}

static inline uint32_t coeff_a(uint32_t i) {
    return 3u + i;
}

static inline uint32_t coeff_b(uint32_t i) {
    return 7u + (2u * i);
}

static inline uint32_t mq_montymul_ref(uint32_t x, uint32_t y) {
    uint64_t t = (uint64_t)mod_q(x) * (uint64_t)mod_q(y);
    uint64_t m = ((t * 12287u) & 0xFFFFu) * 12289u;
    uint64_t u = (t + m) >> 16;

    if (u >= 12289u) {
        u -= 12289u;
    }

    return (uint32_t)u;
}

int main(void) {
    uint32_t errors = 0;
    uint32_t checksum = 0;

    uint32_t t0;
    uint32_t t1;

    uint32_t load_ab_cycles;
    uint32_t compute_cycles;
    uint32_t read_verify_cycles;
    uint32_t total_cycles;

    enable_mcycle_counter();

    printf("POINTWISE_CPU_1024_MMIO_START\n");
    printf("NCOEFF %u\n", (unsigned)NCOEFF);

    falcon_clear();
    falcon_set_mode(FALCON_MODE_POINTWISE_MUL1024_MONTY);

    // ------------------------------------------------------------
    // CPU/MMIO load A and B into pointwise_mem_q
    // ------------------------------------------------------------
    t0 = read_mcycle32();

    for (uint32_t i = 0; i < NCOEFF; i++) {
        falcon_write_coeff(i, coeff_a(i));
        falcon_write_coeff(1024u + i, coeff_b(i));
    }

    t1 = read_mcycle32();
    load_ab_cycles = t1 - t0;

    // ------------------------------------------------------------
    // Compute pointwise Montgomery
    // ------------------------------------------------------------
    t0 = read_mcycle32();

    falcon_start();
    falcon_wait_done();

    t1 = read_mcycle32();
    compute_cycles = t1 - t0;

    printf("FALCON_OUTPUT 0x%08x\n", falcon_get_output());

    // ------------------------------------------------------------
    // CPU/MMIO read C and verify
    // ------------------------------------------------------------
    t0 = read_mcycle32();

    for (uint32_t i = 0; i < NCOEFF; i++) {
        uint32_t got = falcon_read_coeff(i);
        uint32_t expected = mq_montymul_ref(coeff_a(i), coeff_b(i));

        checksum ^= got;

        if (got != expected) {
            if (errors < 8u) {
                printf("MISMATCH i=%u got=0x%08x expected=0x%08x\n",
                       i, got, expected);
            }
            errors++;
        }
    }

    t1 = read_mcycle32();
    read_verify_cycles = t1 - t0;

    total_cycles = load_ab_cycles + compute_cycles + read_verify_cycles;

    printf("CPU_LOAD_AB_CYCLES %u\n", (unsigned)load_ab_cycles);
    printf("CPU_COMPUTE_CYCLES %u\n", (unsigned)compute_cycles);
    printf("CPU_READ_VERIFY_CYCLES %u\n", (unsigned)read_verify_cycles);
    printf("CPU_TOTAL_CYCLES %u\n", (unsigned)total_cycles);
    printf("CPU_CHECKSUM 0x%08x\n", checksum);
    printf("POINTWISE_CPU_1024_MMIO_ERRORS %u\n", errors);

    return errors ? 1 : 0;
}
