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
#define FALCON_MODE_INTT_HLS_DMA 10u

static uint32_t buffer[NCOEFF]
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

int main(void) {
    uint32_t falcon_base = (uint32_t)FALCON_ACCELERATOR_START_ADDRESS;
    uint32_t checksum = 0;
    uint32_t t0, t1;
    uint32_t dma_in_cycles;
    uint32_t compute_cycles;
    uint32_t dma_out_cycles;
    int ret;

    enable_mcycle_counter();

    printf("INTT_HLS_DMA_WINDOW_TEST_START\n");
    printf("FALCON_BASE 0x%08x\n", falcon_base);
    printf("NCOEFF %u\n", (unsigned)NCOEFF);

    dma_init(NULL);

    for (uint32_t i = 0; i < NCOEFF; i++) {
        buffer[i] = i & 0xFFFFu;
    }

    t0 = read_mcycle32();
    ret = run_dma_1d_word((uint32_t)buffer, falcon_base, NCOEFF);
    t1 = read_mcycle32();
    dma_in_cycles = t1 - t0;

    if (ret != 0) {
        printf("DMA_IN_FAILED %d\n", ret);
        return ret;
    }

    falcon_clear();
    falcon_set_mode(FALCON_MODE_INTT_HLS_DMA);

    t0 = read_mcycle32();
    falcon_start();
    falcon_wait_done();
    t1 = read_mcycle32();
    compute_cycles = t1 - t0;

    printf("FALCON_OUTPUT 0x%08x\n", falcon_get_output());

    t0 = read_mcycle32();
    ret = run_dma_1d_word(falcon_base, (uint32_t)buffer, NCOEFF);
    t1 = read_mcycle32();
    dma_out_cycles = t1 - t0;

    if (ret != 0) {
        printf("DMA_OUT_FAILED %d\n", ret);
        return 20 + ret;
    }

    for (uint32_t i = 0; i < NCOEFF; i++) {
        checksum ^= buffer[i];
    }

    printf("OUT0 0x%08x\n", buffer[0]);
    printf("OUT1 0x%08x\n", buffer[1]);
    printf("OUT2 0x%08x\n", buffer[2]);
    printf("OUT3 0x%08x\n", buffer[3]);
    printf("OUT1023 0x%08x\n", buffer[1023]);

    printf("DMA_IN_CYCLES %u\n", (unsigned)dma_in_cycles);
    printf("INTT_HLS_DMA_CYCLES %u\n", (unsigned)compute_cycles);
    printf("DMA_OUT_CYCLES %u\n", (unsigned)dma_out_cycles);
    printf("TOTAL_CYCLES %u\n", (unsigned)(dma_in_cycles + compute_cycles + dma_out_cycles));
    printf("CHECKSUM 0x%08x\n", checksum);
    printf("INTT_HLS_DMA_WINDOW_TEST_DONE\n");

    return 0;
}
