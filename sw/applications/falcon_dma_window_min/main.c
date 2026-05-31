#include <stdint.h>
#include <stdio.h>

#include "gr_heep.h"
#include "core_v_mini_mcu.h"
#include "x-heep.h"
#include "dma.h"
#include "csr.h"
#include "rv_plic.h"
#include "falcon.h"

#define NCOEFF 1024u
#define CHUNK_WORDS 1024u
#define FALCON_MODE_POINTWISE_MUL1024_MONTY_DMA 8u

static uint32_t buffer[CHUNK_WORDS] __attribute__((section(".xheep_data_interleaved"), aligned(4)));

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

static void wait_dma_done(void) {
    while (!dma_is_ready(0)) {
        CSR_CLEAR_BITS(CSR_REG_MSTATUS, 0x8);
        if (dma_is_ready(0) == 0) {
            wait_for_interrupt();
        }
        CSR_SET_BITS(CSR_REG_MSTATUS, 0x8);
    }
}

void dma_intr_handler_trans_done(uint8_t channel) {
    (void)channel;
}

void dma_intr_handler_window_done(uint8_t channel) {
    (void)channel;
}

static int run_dma_1d_word(uint32_t src_addr, uint32_t dst_addr, uint32_t nwords) {
    dma_target_t tgt_src = {0};
    dma_target_t tgt_dst = {0};
    dma_trans_t trans = {0};
    dma_config_flags_t res;

    tgt_src.ptr = (uint8_t *)src_addr;
    tgt_src.inc_d1_du = 1;
    tgt_src.inc_d2_du = 0;
    tgt_src.trig = DMA_TRIG_MEMORY;
    tgt_src.type = DMA_DATA_TYPE_WORD;
    tgt_src.env = NULL;

    tgt_dst.ptr = (uint8_t *)dst_addr;
    tgt_dst.inc_d1_du = 1;
    tgt_dst.inc_d2_du = 0;
    tgt_dst.trig = DMA_TRIG_MEMORY;
    tgt_dst.type = DMA_DATA_TYPE_WORD;
    tgt_dst.env = NULL;

    trans.src = &tgt_src;
    trans.dst = &tgt_dst;
    trans.src_addr = NULL;
    trans.src_type = DMA_DATA_TYPE_WORD;
    trans.dst_type = DMA_DATA_TYPE_WORD;
    trans.size_d1_du = nwords;
    trans.size_d2_du = 0;
    trans.mode = DMA_TRANS_MODE_SINGLE;
    trans.win_du = 0;
    trans.sign_ext = 0;
    trans.end = DMA_TRANS_END_INTR;
    trans.dim = DMA_DIM_CONF_1D;

    res = dma_validate_transaction(&trans, DMA_ENABLE_REALIGN, DMA_PERFORM_CHECKS_INTEGRITY);
    if (res != DMA_CONFIG_OK) {
        printf("DMA_VALIDATE_FAIL %u\n", (unsigned)res);
        return 10;
    }

    res = dma_load_transaction(&trans);
    if (res != DMA_CONFIG_OK) {
        printf("DMA_LOAD_FAIL %u\n", (unsigned)res);
        return 11;
    }

    res = dma_launch(&trans);
    if (res != DMA_CONFIG_OK) {
        printf("DMA_LAUNCH_FAIL %u\n", (unsigned)res);
        return 12;
    }

    wait_dma_done();

    return 0;
}

int main(void) {
    uint32_t falcon_base = (uint32_t)FALCON_ACCELERATOR_START_ADDRESS;
    uint32_t errors = 0;
    uint32_t checksum = 0;

    uint32_t t0, t1;
    uint32_t load_a_cycles;
    uint32_t load_b_cycles;
    uint32_t compute_cycles;
    uint32_t read_c_cycles;
    uint32_t total_cycles;
    int ret;

    enable_mcycle_counter();

    printf("POINTWISE_DMA_1024_CHUNK_OPT_START\n");
    printf("FALCON_BASE 0x%08x\n", falcon_base);
    printf("NCOEFF %u\n", (unsigned)NCOEFF);
    printf("CHUNK_WORDS %u\n", (unsigned)CHUNK_WORDS);

    dma_init(NULL);

    // Load A by chunks
    t0 = read_mcycle32();

    for (uint32_t base_i = 0; base_i < NCOEFF; base_i += CHUNK_WORDS) {
        for (uint32_t j = 0; j < CHUNK_WORDS; j++) {
            buffer[j] = coeff_a(base_i + j);
        }

        ret = run_dma_1d_word((uint32_t)buffer,
                              falcon_base + 4u * base_i,
                              CHUNK_WORDS);
        if (ret != 0) {
            printf("DMA_LOAD_A_FAILED chunk=%u ret=%d\n", base_i, ret);
            return ret;
        }
    }

    t1 = read_mcycle32();
    load_a_cycles = t1 - t0;

    // Load B by chunks
    t0 = read_mcycle32();

    for (uint32_t base_i = 0; base_i < NCOEFF; base_i += CHUNK_WORDS) {
        for (uint32_t j = 0; j < CHUNK_WORDS; j++) {
            buffer[j] = coeff_b(base_i + j);
        }

        ret = run_dma_1d_word((uint32_t)buffer,
                              falcon_base + 4u * (1024u + base_i),
                              CHUNK_WORDS);
        if (ret != 0) {
            printf("DMA_LOAD_B_FAILED chunk=%u ret=%d\n", base_i, ret);
            return 20 + ret;
        }
    }

    t1 = read_mcycle32();
    load_b_cycles = t1 - t0;

    // Compute full pointwise
    falcon_clear();
    falcon_set_mode(FALCON_MODE_POINTWISE_MUL1024_MONTY_DMA);

    t0 = read_mcycle32();
    falcon_start();
    falcon_wait_done();
    t1 = read_mcycle32();
    compute_cycles = t1 - t0;

    printf("FALCON_OUTPUT 0x%08x\n", falcon_get_output());

    // Read C by chunks and verify
    t0 = read_mcycle32();

    for (uint32_t base_i = 0; base_i < NCOEFF; base_i += CHUNK_WORDS) {
        ret = run_dma_1d_word(falcon_base + 4u * base_i,
                              (uint32_t)buffer,
                              CHUNK_WORDS);
        if (ret != 0) {
            printf("DMA_READ_C_FAILED chunk=%u ret=%d\n", base_i, ret);
            return 40 + ret;
        }

        for (uint32_t j = 0; j < CHUNK_WORDS; j++) {
            uint32_t i = base_i + j;
            uint32_t expected = mq_montymul_ref(coeff_a(i), coeff_b(i));
            uint32_t got = buffer[j];

            checksum ^= got;

            if (got != expected) {
                if (errors < 8u) {
                    printf("MISMATCH i=%u got=0x%08x expected=0x%08x\n",
                           i, got, expected);
                }
                errors++;
            }
        }
    }

    t1 = read_mcycle32();
    read_c_cycles = t1 - t0;

    total_cycles = load_a_cycles + load_b_cycles + compute_cycles + read_c_cycles;

    printf("LOAD_A_CYCLES %u\n", (unsigned)load_a_cycles);
    printf("LOAD_B_CYCLES %u\n", (unsigned)load_b_cycles);
    printf("COMPUTE_CYCLES %u\n", (unsigned)compute_cycles);
    printf("READ_C_CYCLES %u\n", (unsigned)read_c_cycles);
    printf("TOTAL_CYCLES %u\n", (unsigned)total_cycles);
    printf("CHECKSUM 0x%08x\n", checksum);
    printf("POINTWISE_DMA_1024_CHUNK_OPT_ERRORS %u\n", errors);

    return errors ? 1 : 0;
}
