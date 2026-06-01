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

#define FALCON_MODE_NTT_HLS_DMA                  9u
#define FALCON_MODE_INTT_HLS_DMA                 10u
#define FALCON_MODE_POINTWISE_MUL1024_MONTY_DMA  8u

static uint32_t buffer_a[NCOEFF]
    __attribute__((section(".xheep_data_interleaved"), aligned(4)));

static uint32_t buffer_b[NCOEFF]
    __attribute__((section(".xheep_data_interleaved"), aligned(4)));

static uint32_t buffer_c[NCOEFF]
    __attribute__((section(".xheep_data_interleaved"), aligned(4)));

static inline void enable_mcycle_counter(void) {
    asm volatile ("csrci mcountinhibit, 1" ::: "memory");
}

static inline uint32_t read_mcycle32(void) {
    uint32_t value;
    asm volatile ("csrr %0, mcycle" : "=r"(value));
    return value;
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

static void falcon_run_mode_base(uint32_t mode, uint32_t base_words) {
    falcon_clear();
    falcon_set_mode(mode);
    falcon_set_input(base_words);
    falcon_start();
    falcon_wait_done();
}

static uint32_t coeff_a(uint32_t i) {
    return (3u + i) & 0xFFFFu;
}

static uint32_t coeff_b(uint32_t i) {
    return (7u + (2u * i)) & 0xFFFFu;
}

int main(void) {
    const uint32_t falcon_base = (uint32_t)FALCON_ACCELERATOR_START_ADDRESS;
    const uint32_t falcon_base_a = falcon_base + (0u * 4u);
    const uint32_t falcon_base_b = falcon_base + (1024u * 4u);

    uint32_t t0, t1;
    uint32_t load_a_cycles;
    uint32_t ntt_a_cycles;
    uint32_t load_b_cycles;
    uint32_t ntt_b_cycles;
    uint32_t pointwise_cycles;
    uint32_t intt_cycles;
    uint32_t read_c_cycles;
    uint32_t total_cycles;
    uint32_t checksum = 0;
    int ret;

    enable_mcycle_counter();

    printf("FALCON_FULL_DMA_PIPELINE_START\n");
    printf("FALCON_BASE 0x%08x\n", falcon_base);
    printf("NCOEFF %u\n", (unsigned)NCOEFF);

    dma_init(NULL);

    for (uint32_t i = 0; i < NCOEFF; i++) {
        buffer_a[i] = coeff_a(i);
        buffer_b[i] = coeff_b(i);
        buffer_c[i] = 0;
    }

    uint32_t total_start = read_mcycle32();

    t0 = read_mcycle32();
    ret = run_dma_1d_word((uint32_t)buffer_a, falcon_base_a, NCOEFF);
    t1 = read_mcycle32();
    load_a_cycles = t1 - t0;
    if (ret != 0) {
        printf("DMA_LOAD_A_FAILED %d\n", ret);
        return ret;
    }

    t0 = read_mcycle32();
    falcon_run_mode_base(FALCON_MODE_NTT_HLS_DMA, 0u);
    t1 = read_mcycle32();
    ntt_a_cycles = t1 - t0;
    printf("NTT_A_OUTPUT 0x%08x\n", falcon_get_output());

    t0 = read_mcycle32();
    ret = run_dma_1d_word((uint32_t)buffer_b, falcon_base_b, NCOEFF);
    t1 = read_mcycle32();
    load_b_cycles = t1 - t0;
    if (ret != 0) {
        printf("DMA_LOAD_B_FAILED %d\n", ret);
        return 20 + ret;
    }

    t0 = read_mcycle32();
    falcon_run_mode_base(FALCON_MODE_NTT_HLS_DMA, 1024u);
    t1 = read_mcycle32();
    ntt_b_cycles = t1 - t0;
    printf("NTT_B_OUTPUT 0x%08x\n", falcon_get_output());

    t0 = read_mcycle32();
    falcon_run_mode_base(FALCON_MODE_POINTWISE_MUL1024_MONTY_DMA, 0u);
    t1 = read_mcycle32();
    pointwise_cycles = t1 - t0;
    printf("POINTWISE_OUTPUT 0x%08x\n", falcon_get_output());

    t0 = read_mcycle32();
    falcon_run_mode_base(FALCON_MODE_INTT_HLS_DMA, 0u);
    t1 = read_mcycle32();
    intt_cycles = t1 - t0;
    printf("INTT_OUTPUT 0x%08x\n", falcon_get_output());

    t0 = read_mcycle32();
    ret = run_dma_1d_word(falcon_base_a, (uint32_t)buffer_c, NCOEFF);
    t1 = read_mcycle32();
    read_c_cycles = t1 - t0;
    if (ret != 0) {
        printf("DMA_READ_C_FAILED %d\n", ret);
        return 40 + ret;
    }

    uint32_t total_end = read_mcycle32();
    total_cycles = total_end - total_start;

    for (uint32_t i = 0; i < NCOEFF; i++) {
        checksum ^= buffer_c[i];
    }

    printf("C0 0x%08x\n", buffer_c[0]);
    printf("C1 0x%08x\n", buffer_c[1]);
    printf("C2 0x%08x\n", buffer_c[2]);
    printf("C3 0x%08x\n", buffer_c[3]);
    printf("C1023 0x%08x\n", buffer_c[1023]);

    printf("DMA_LOAD_A_CYCLES %u\n", (unsigned)load_a_cycles);
    printf("NTT_A_CYCLES %u\n", (unsigned)ntt_a_cycles);
    printf("DMA_LOAD_B_CYCLES %u\n", (unsigned)load_b_cycles);
    printf("NTT_B_CYCLES %u\n", (unsigned)ntt_b_cycles);
    printf("POINTWISE_CYCLES %u\n", (unsigned)pointwise_cycles);
    printf("INTT_CYCLES %u\n", (unsigned)intt_cycles);
    printf("DMA_READ_C_CYCLES %u\n", (unsigned)read_c_cycles);
    printf("TOTAL_CYCLES %u\n", (unsigned)total_cycles);
    printf("CHECKSUM 0x%08x\n", checksum);
    printf("FALCON_FULL_DMA_PIPELINE_DONE\n");

    return 0;
}
