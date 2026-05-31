#include <stdint.h>
#include <stdio.h>

#include "gr_heep.h"
#include "core_v_mini_mcu.h"
#include "x-heep.h"
#include "dma.h"
#include "csr.h"
#include "rv_plic.h"
#include "falcon.h"

#define NWORDS 64u
#define FALCON_MODE_POINTWISE_MUL1024_MONTY_DMA 8u

static uint32_t src_a[NWORDS] __attribute__((aligned(4)));
static uint32_t src_b[NWORDS] __attribute__((aligned(4)));
static uint32_t dst_c[NWORDS] __attribute__((aligned(4)));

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

static uint32_t verify_result(const uint32_t *a, const uint32_t *b, const uint32_t *c) {
    uint32_t errors = 0;

    for (uint32_t i = 0; i < NWORDS; i++) {
        uint32_t expected = mq_montymul_ref(a[i], b[i]);
        uint32_t got = c[i];

        if (got != expected) {
            if (errors < 8u) {
                printf("MISMATCH i=%u a=%u b=%u got=0x%08x expected=0x%08x\n",
                       i, a[i], b[i], got, expected);
            }
            errors++;
        }
    }

    return errors;
}

int main(void) {
    uint32_t falcon_base = (uint32_t)FALCON_ACCELERATOR_START_ADDRESS;
    uint32_t errors_cpu = 0;
    uint32_t errors_dma = 0;

    uint32_t t0, t1;

    uint32_t cpu_load_cycles;
    uint32_t cpu_compute_cycles;
    uint32_t cpu_read_cycles;
    uint32_t cpu_total_cycles;

    uint32_t dma_load_a_cycles;
    uint32_t dma_load_b_cycles;
    uint32_t dma_compute_cycles;
    uint32_t dma_read_c_cycles;
    uint32_t dma_total_cycles;

    int ret;

    enable_mcycle_counter();

    printf("POINTWISE_CPU_VS_DMA_BENCH_START\n");
    printf("FALCON_BASE 0x%08x\n", falcon_base);
    printf("NWORDS %u\n", (unsigned)NWORDS);

    for (uint32_t i = 0; i < NWORDS; i++) {
        src_a[i] = 3u + i;
        src_b[i] = 7u + (2u * i);
        dst_c[i] = 0u;
    }

    // ---------------------------------------------------------------------
    // Baseline: CPU register-by-register load/read + existing pointwise mode
    // ---------------------------------------------------------------------
    falcon_clear();
    falcon_set_mode(FALCON_MODE_POINTWISE_MUL1024_MONTY);

    t0 = read_mcycle32();

    for (uint32_t i = 0; i < NWORDS; i++) {
        falcon_write_coeff(i, src_a[i]);
        falcon_write_coeff(1024u + i, src_b[i]);
    }

    t1 = read_mcycle32();
    cpu_load_cycles = t1 - t0;

    t0 = read_mcycle32();

    falcon_start();
    falcon_wait_done();

    t1 = read_mcycle32();
    cpu_compute_cycles = t1 - t0;

    t0 = read_mcycle32();

    for (uint32_t i = 0; i < NWORDS; i++) {
        dst_c[i] = falcon_read_coeff(i);
    }

    t1 = read_mcycle32();
    cpu_read_cycles = t1 - t0;

    cpu_total_cycles = cpu_load_cycles + cpu_compute_cycles + cpu_read_cycles;

    errors_cpu = verify_result(src_a, src_b, dst_c);
    printf("CPU_POINTWISE_ERRORS %u\n", errors_cpu);
    printf("CPU_FALCON_OUTPUT 0x%08x\n", falcon_get_output());

    // Clear destination before DMA flow
    for (uint32_t i = 0; i < NWORDS; i++) {
        dst_c[i] = 0u;
    }

    // ---------------------------------------------------------------------
    // DMA flow: DMA A/B -> OBI window -> DMA-aware pointwise -> DMA C -> RAM
    // ---------------------------------------------------------------------
    dma_init(NULL);

    t0 = read_mcycle32();
    ret = run_dma_1d_word((uint32_t)src_a, falcon_base + 4u * 0u, NWORDS);
    t1 = read_mcycle32();
    dma_load_a_cycles = t1 - t0;
    if (ret != 0) {
        printf("DMA_A_FAILED %d\n", ret);
        return ret;
    }

    t0 = read_mcycle32();
    ret = run_dma_1d_word((uint32_t)src_b, falcon_base + 4u * 1024u, NWORDS);
    t1 = read_mcycle32();
    dma_load_b_cycles = t1 - t0;
    if (ret != 0) {
        printf("DMA_B_FAILED %d\n", ret);
        return 20 + ret;
    }

    falcon_clear();
    falcon_set_mode(FALCON_MODE_POINTWISE_MUL1024_MONTY_DMA);

    t0 = read_mcycle32();

    falcon_start();
    falcon_wait_done();

    t1 = read_mcycle32();
    dma_compute_cycles = t1 - t0;

    printf("DMA_FALCON_OUTPUT 0x%08x\n", falcon_get_output());

    t0 = read_mcycle32();
    ret = run_dma_1d_word(falcon_base + 4u * 0u, (uint32_t)dst_c, NWORDS);
    t1 = read_mcycle32();
    dma_read_c_cycles = t1 - t0;
    if (ret != 0) {
        printf("DMA_C_FAILED %d\n", ret);
        return 40 + ret;
    }

    dma_total_cycles = dma_load_a_cycles + dma_load_b_cycles + dma_compute_cycles + dma_read_c_cycles;

    errors_dma = verify_result(src_a, src_b, dst_c);

    printf("DMA_POINTWISE_ERRORS %u\n", errors_dma);

    printf("CPU_LOAD_AB_CYCLES %u\n", (unsigned)cpu_load_cycles);
    printf("CPU_COMPUTE_CYCLES %u\n", (unsigned)cpu_compute_cycles);
    printf("CPU_READ_C_CYCLES %u\n", (unsigned)cpu_read_cycles);
    printf("CPU_TOTAL_CYCLES %u\n", (unsigned)cpu_total_cycles);

    printf("DMA_LOAD_A_CYCLES %u\n", (unsigned)dma_load_a_cycles);
    printf("DMA_LOAD_B_CYCLES %u\n", (unsigned)dma_load_b_cycles);
    printf("DMA_COMPUTE_CYCLES %u\n", (unsigned)dma_compute_cycles);
    printf("DMA_READ_C_CYCLES %u\n", (unsigned)dma_read_c_cycles);
    printf("DMA_TOTAL_CYCLES %u\n", (unsigned)dma_total_cycles);

    printf("POINTWISE_CPU_VS_DMA_BENCH_ERRORS %u\n", errors_cpu + errors_dma);

    return (errors_cpu + errors_dma) ? 1 : 0;
}
