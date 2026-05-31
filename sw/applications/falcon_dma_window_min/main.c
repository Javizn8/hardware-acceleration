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

static inline uint32_t mod_q(uint32_t x) {
    return x % 12289u;
}

static inline uint32_t mq_montymul_ref(uint32_t x, uint32_t y) {
    // Software reference equivalent to the RTL mq_montymul32.
    // RTL:
    //   t = mod_q(x) * mod_q(y)
    //   m = ((t * FALCON_Q0I) & 0xFFFF) * FALCON_Q
    //   u = (t + m) >> 16
    //   if (u >= FALCON_Q) u -= FALCON_Q
    uint64_t t = (uint64_t)mod_q(x) * (uint64_t)mod_q(y);
    uint64_t m = ((t * 12287u) & 0xFFFFu) * 12289u;
    uint64_t u = (t + m) >> 16;

    if (u >= 12289u) {
        u -= 12289u;
    }

    return (uint32_t)u;
}

static inline void mmio_write32(uint32_t addr, uint32_t value) {
    asm volatile ("sw %0, 0(%1)" :: "r"(value), "r"(addr) : "memory");
}

static inline uint32_t mmio_read32(uint32_t addr) {
    uint32_t value;
    asm volatile ("lw %0, 0(%1)" : "=r"(value) : "r"(addr) : "memory");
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
    printf("DMA_VALIDATE %u\n", (unsigned)res);
    if (res != DMA_CONFIG_OK) return 10;

    res = dma_load_transaction(&trans);
    printf("DMA_LOAD %u\n", (unsigned)res);
    if (res != DMA_CONFIG_OK) return 11;

    res = dma_launch(&trans);
    printf("DMA_LAUNCH %u\n", (unsigned)res);
    if (res != DMA_CONFIG_OK) return 12;

    wait_dma_done();

    printf("DMA_DONE\n");

    return 0;
}

static void falcon_start_mode(uint32_t mode) {
    falcon_clear();
    falcon_set_mode(mode);
    falcon_start();
}


int main(void) {
    uint32_t base = (uint32_t)FALCON_ACCELERATOR_START_ADDRESS;
    uint32_t errors = 0;
    int ret;

    printf("DMA_POINTWISE_MONTY_START\n");
    printf("FALCON_BASE 0x%08x\n", base);
    printf("NWORDS %u\n", (unsigned)NWORDS);

    for (uint32_t i = 0; i < NWORDS; i++) {
        // Keep values small and positive for simple modular reference.
        src_a[i] = 3u + i;
        src_b[i] = 7u + (2u * i);
        dst_c[i] = 0u;
    }

    dma_init(NULL);

    printf("DMA_A_TO_WINDOW\n");
    ret = run_dma_1d_word((uint32_t)src_a, base + 4u * 0u, NWORDS);
    if (ret != 0) {
        printf("DMA_A_FAILED %d\n", ret);
        return ret;
    }

    printf("DMA_B_TO_WINDOW\n");
    ret = run_dma_1d_word((uint32_t)src_b, base + 4u * 1024u, NWORDS);
    if (ret != 0) {
        printf("DMA_B_FAILED %d\n", ret);
        return 20 + ret;
    }

    printf("START_POINTWISE_DMA_MODE\n");
    falcon_start_mode(FALCON_MODE_POINTWISE_MUL1024_MONTY_DMA);

    falcon_wait_done();

    printf("POINTWISE_DONE\n");
    printf("FALCON_OUTPUT 0x%08x\n", falcon_get_output());

    printf("DMA_C_TO_RAM\n");
    ret = run_dma_1d_word(base + 4u * 0u, (uint32_t)dst_c, NWORDS);
    if (ret != 0) {
        printf("DMA_C_FAILED %d\n", ret);
        return 40 + ret;
    }

    for (uint32_t i = 0; i < NWORDS; i++) {
        uint32_t expected = mq_montymul_ref(src_a[i], src_b[i]);
        uint32_t got = dst_c[i];

        if (got != expected) {
            if (errors < 8u) {
                printf("POINTWISE_MISMATCH i=%u a=%u b=%u got=0x%08x expected=0x%08x\n",
                       i, src_a[i], src_b[i], got, expected);
            }
            errors++;
        }
    }

    printf("DMA_POINTWISE_MONTY_ERRORS %u\n", errors);

    return errors ? 1 : 0;
}
