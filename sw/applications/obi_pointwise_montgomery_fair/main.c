#include <stdint.h>
#include <stdio.h>

#include "gr_heep.h"
#include "core_v_mini_mcu.h"
#include "x-heep.h"
#include "dma.h"
#include "falcon.h"

#define NCOEFF          1024u
#define FALCON_Q        12289u
#define FALCON_Q0I      12287u
#define DMA_TIMEOUT     10000000u

#define FALCON_MODE_POINTWISE_MUL1024_MONTY_DMA 8u

static uint32_t buffer_a[NCOEFF]
    __attribute__((section(".xheep_data_interleaved"), aligned(4)));

static uint32_t buffer_b[NCOEFF]
    __attribute__((section(".xheep_data_interleaved"), aligned(4)));

static uint32_t buffer_c[NCOEFF]
    __attribute__((section(".xheep_data_interleaved"), aligned(4)));

static inline void enable_mcycle_counter(void)
{
    asm volatile("csrci mcountinhibit, 1" ::: "memory");
}

static inline uint32_t read_mcycle32(void)
{
    uint32_t value;
    asm volatile("csrr %0, mcycle" : "=r"(value));
    return value;
}

static uint32_t mq_montymul32(uint32_t x, uint32_t y)
{
    uint64_t t;
    uint64_t m;
    uint64_t u;

    x %= FALCON_Q;
    y %= FALCON_Q;

    t = (uint64_t)x * (uint64_t)y;
    m = ((t * FALCON_Q0I) & 0xFFFFu) * FALCON_Q;
    u = (t + m) >> 16;

    if (u >= FALCON_Q) {
        u -= FALCON_Q;
    }

    return (uint32_t)u;
}

static uint32_t coeff_a(uint32_t i)
{
    return (i + 1u) % FALCON_Q;
}

static uint32_t coeff_b(uint32_t i)
{
    return ((3u * i) + 7u) % FALCON_Q;
}

static int wait_dma_ready_poll(void)
{
    uint32_t guard = 0;

    while (!dma_is_ready(0)) {
        guard++;

        if (guard > DMA_TIMEOUT) {
            return -1;
        }
    }

    return 0;
}

void dma_intr_handler_trans_done(uint8_t channel)
{
    (void)channel;
}

void dma_intr_handler_window_done(uint8_t channel)
{
    (void)channel;
}

static int run_dma_1d_word(
    uint32_t src_addr,
    uint32_t dst_addr,
    uint32_t nwords
)
{
    dma_target_t tgt_src = {0};
    dma_target_t tgt_dst = {0};
    dma_trans_t trans = {0};
    dma_config_flags_t flags;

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
    trans.channel = 0;
    trans.hw_fifo_en = 0;

    flags = dma_validate_transaction(
        &trans,
        DMA_ENABLE_REALIGN,
        DMA_PERFORM_CHECKS_INTEGRITY
    );

    if (flags != DMA_CONFIG_OK) {
        printf("DMA_VALIDATE_FAIL %u\n", (unsigned)flags);
        return 10;
    }

    flags = dma_load_transaction(&trans);

    if (flags != DMA_CONFIG_OK) {
        printf("DMA_LOAD_FAIL %u\n", (unsigned)flags);
        return 11;
    }

    flags = dma_launch(&trans);

    if (flags != DMA_CONFIG_OK) {
        printf("DMA_LAUNCH_FAIL %u\n", (unsigned)flags);
        return 12;
    }

    if (wait_dma_ready_poll() != 0) {
        printf("DMA_TIMEOUT\n");
        return 13;
    }

    return 0;
}

static void run_pointwise(void)
{
    falcon_clear();
    falcon_set_mode(FALCON_MODE_POINTWISE_MUL1024_MONTY_DMA);
    falcon_set_input(0u);
    falcon_start();
    falcon_wait_done();
}

int main(void)
{
    const uint32_t falcon_base =
        (uint32_t)FALCON_ACCELERATOR_START_ADDRESS;

    const uint32_t falcon_base_a =
        falcon_base + (0u * sizeof(uint32_t));

    const uint32_t falcon_base_b =
        falcon_base + (1024u * sizeof(uint32_t));

    uint32_t dma_a_cycles;
    uint32_t dma_b_cycles;
    uint32_t kernel_cycles;
    uint32_t dma_c_cycles;
    uint32_t end_to_end_cycles;

    uint32_t checksum = 0;
    uint32_t expected_checksum = 0;
    uint32_t errors = 0;

    uint32_t t0;
    uint32_t t1;
    uint32_t total_start;
    uint32_t total_end;

    int ret;

    enable_mcycle_counter();
    dma_init(NULL);

    printf("OBI_POINTWISE_MONTGOMERY_START\n");
    printf("DMA_HW_FIFO_MODE 0\n");
    printf("NCOEFF %u\n", (unsigned)NCOEFF);

    /*
     * Preparación de datos fuera de la medida end-to-end.
     */
    for (uint32_t i = 0; i < NCOEFF; i++) {
        buffer_a[i] = coeff_a(i);
        buffer_b[i] = coeff_b(i);
        buffer_c[i] = 0;
    }

    /*
     * Inicio del intervalo comparable:
     * DMA A + DMA B + kernel + DMA C.
     */
    total_start = read_mcycle32();

    t0 = read_mcycle32();
    ret = run_dma_1d_word(
        (uint32_t)buffer_a,
        falcon_base_a,
        NCOEFF
    );
    t1 = read_mcycle32();
    dma_a_cycles = t1 - t0;

    if (ret != 0) {
        printf("DMA_A_FAILED %d\n", ret);
        return ret;
    }

    t0 = read_mcycle32();
    ret = run_dma_1d_word(
        (uint32_t)buffer_b,
        falcon_base_b,
        NCOEFF
    );
    t1 = read_mcycle32();
    dma_b_cycles = t1 - t0;

    if (ret != 0) {
        printf("DMA_B_FAILED %d\n", ret);
        return 20 + ret;
    }

    t0 = read_mcycle32();
    run_pointwise();
    t1 = read_mcycle32();
    kernel_cycles = t1 - t0;

    t0 = read_mcycle32();
    ret = run_dma_1d_word(
        falcon_base_a,
        (uint32_t)buffer_c,
        NCOEFF
    );
    t1 = read_mcycle32();
    dma_c_cycles = t1 - t0;

    if (ret != 0) {
        printf("DMA_C_FAILED %d\n", ret);
        return 40 + ret;
    }

    total_end = read_mcycle32();
    end_to_end_cycles = total_end - total_start;

    printf("POINTWISE_OUTPUT 0x%08x\n", falcon_get_output());

    /*
     * Validación fuera del intervalo end-to-end.
     */
    for (uint32_t i = 0; i < NCOEFF; i++) {
        uint32_t expected =
            mq_montymul32(coeff_a(i), coeff_b(i));

        checksum ^= buffer_c[i];
        expected_checksum ^= expected;

        if (buffer_c[i] != expected) {
            if (errors < 8u) {
                printf(
                    "MISMATCH %u GOT 0x%08x EXPECTED 0x%08x\n",
                    (unsigned)i,
                    (unsigned)buffer_c[i],
                    (unsigned)expected
                );
            }

            errors++;
        }
    }

    printf("OUT0 0x%08x\n", buffer_c[0]);
    printf("OUT1 0x%08x\n", buffer_c[1]);
    printf("OUT31 0x%08x\n", buffer_c[31]);
    printf("OUT1023 0x%08x\n", buffer_c[1023]);

    printf("CYCLES_DMA_A %u\n", (unsigned)dma_a_cycles);
    printf("CYCLES_DMA_B %u\n", (unsigned)dma_b_cycles);
    printf("CYCLES_KERNEL %u\n", (unsigned)kernel_cycles);
    printf("CYCLES_DMA_C %u\n", (unsigned)dma_c_cycles);
    printf(
        "CYCLES_END_TO_END %u\n",
        (unsigned)end_to_end_cycles
    );

    printf("CHECKSUM 0x%08x\n", checksum);
    printf(
        "EXPECTED_CHECKSUM 0x%08x\n",
        expected_checksum
    );
    printf("ERRORS %u\n", (unsigned)errors);

    if ((errors == 0u) &&
        (checksum == expected_checksum)) {
        printf("OBI_POINTWISE_MONTGOMERY_PASS\n");
        return 0;
    }

    printf("OBI_POINTWISE_MONTGOMERY_FAIL\n");
    return 1;
}
