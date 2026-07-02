#include <stdio.h>
#include <stdint.h>

#include "dma.h"
#include "hart.h"

#define TRANSACTION_SIZE 1024u
#define DMA_POLL_TIMEOUT 10000000u

#define FALCON_Q   12289u
#define FALCON_Q0I 12287u

static uint32_t input_data[TRANSACTION_SIZE]
    __attribute__((section(".xheep_data_interleaved"), aligned(4)));

static uint32_t output_data[TRANSACTION_SIZE]
    __attribute__((section(".xheep_data_interleaved"), aligned(4)));

static inline void enable_mcycle_counter(void) {
    asm volatile ("csrw 0x320, zero");
}

static inline uint32_t read_mcycle32(void) {
    uint32_t value;
    asm volatile ("csrr %0, mcycle" : "=r"(value));
    return value;
}

static uint32_t mod_q(uint32_t value) {
    return value % FALCON_Q;
}

static uint32_t mq_montymul32(uint32_t x, uint32_t y) {
    uint64_t t;
    uint64_t m;
    uint64_t u;

    t = (uint64_t)mod_q(x) * (uint64_t)mod_q(y);
    m = ((t * FALCON_Q0I) & 0xFFFFu) * FALCON_Q;
    u = (t + m) >> 16;

    if (u >= FALCON_Q) {
        u -= FALCON_Q;
    }

    return (uint32_t)u;
}

static uint32_t pack_operands(uint32_t a, uint32_t b) {
    return ((b & 0xFFFFu) << 16) | (a & 0xFFFFu);
}

static int wait_dma_ready_poll(void) {
    uint32_t guard = 0;

    while (!dma_is_ready(0)) {
        guard++;

        if (guard > DMA_POLL_TIMEOUT) {
            return -1;
        }
    }

    return 0;
}

int main(void) {
    printf("FIFO_POINTWISE_MONTGOMERY_START\n");
    printf("DMA_HW_FIFO_MODE %d\n", DMA_HW_FIFO_MODE);
    printf("NCOEFF %u\n", (unsigned)TRANSACTION_SIZE);

    enable_mcycle_counter();

    for (uint32_t i = 0; i < TRANSACTION_SIZE; i++) {
        /*
         * Deterministic operands within Falcon's modulus.
         * Both fit in 16 bits and therefore can be packed together.
         */
        uint32_t a = (i + 1u) % FALCON_Q;
        uint32_t b = ((3u * i) + 7u) % FALCON_Q;

        input_data[i] = pack_operands(a, b);
        output_data[i] = 0u;
    }

    dma_init(NULL);

    static dma_target_t src_target = {
        .ptr = (uint8_t *)input_data,
        .inc_d1_du = 1,
        .type = DMA_DATA_TYPE_WORD,
        .trig = DMA_TRIG_MEMORY,
    };

    static dma_target_t dst_target = {
        .ptr = (uint8_t *)output_data,
        .inc_d1_du = 1,
        .type = DMA_DATA_TYPE_WORD,
        .trig = DMA_TRIG_MEMORY,
    };

    static dma_trans_t trans = {
        .src = &src_target,
        .dst = &dst_target,
        .size_d1_du = TRANSACTION_SIZE,
        .dim = DMA_DIM_CONF_1D,
        .src_type = DMA_DATA_TYPE_WORD,
        .dst_type = DMA_DATA_TYPE_WORD,
        .mode = DMA_TRANS_MODE_SINGLE,
        .end = DMA_TRANS_END_INTR,
        .channel = 0,
#if DMA_HW_FIFO_MODE
        .hw_fifo_en = 1,
#endif
    };

#if DMA_HW_FIFO_MODE
    printf("TRANS_HW_FIFO_EN %u\n", trans.hw_fifo_en);
#endif

    dma_config_flags_t res;

    uint32_t t0 = read_mcycle32();

    res = dma_validate_transaction(
        &trans,
        DMA_ENABLE_REALIGN,
        DMA_PERFORM_CHECKS_INTEGRITY
    );

    uint32_t t_validate = read_mcycle32();

    printf("DMA_VALIDATE_FLAGS %u\n", (unsigned)res);

    if (res & DMA_CONFIG_CRITICAL_ERROR) {
        printf("FIFO_POINTWISE_VALIDATE_FAIL\n");
        return 1;
    }

    res = dma_load_transaction(&trans);

    uint32_t t_load = read_mcycle32();

    printf("DMA_LOAD_FLAGS %u\n", (unsigned)res);

    if (res & DMA_CONFIG_CRITICAL_ERROR) {
        printf("FIFO_POINTWISE_LOAD_FAIL\n");
        return 2;
    }

    res = dma_launch(&trans);

    if (res == DMA_CONFIG_OK) {
        if (wait_dma_ready_poll() != 0) {
            printf("DMA_TIMEOUT\n");
            return 3;
        }
    }

    uint32_t t_done = read_mcycle32();

    printf("DMA_LAUNCH_FLAGS %u\n", (unsigned)res);

    if (res & DMA_CONFIG_CRITICAL_ERROR) {
        printf("FIFO_POINTWISE_LAUNCH_FAIL\n");
        return 3;
    }

    uint32_t errors = 0u;
    uint32_t checksum = 0u;
    uint32_t expected_checksum = 0u;

    for (uint32_t i = 0; i < TRANSACTION_SIZE; i++) {
        uint32_t a = (i + 1u) % FALCON_Q;
        uint32_t b = ((3u * i) + 7u) % FALCON_Q;
        uint32_t expected = mq_montymul32(a, b);

        checksum ^= output_data[i];
        expected_checksum ^= expected;

        if (output_data[i] != expected) {
            if (errors < 8u) {
                printf(
                    "MISMATCH i=%u got=0x%08x expected=0x%08x input=0x%08x\n",
                    (unsigned)i,
                    output_data[i],
                    expected,
                    input_data[i]
                );
            }

            errors++;
        }
    }

    printf("OUT0 0x%08x\n", output_data[0]);
    printf("OUT1 0x%08x\n", output_data[1]);
    printf("OUT31 0x%08x\n", output_data[31]);
    printf("OUT1023 0x%08x\n", output_data[1023]);

    printf("CHECKSUM 0x%08x\n", checksum);
    printf("EXPECTED_CHECKSUM 0x%08x\n", expected_checksum);
    printf("ERRORS %u\n", (unsigned)errors);

    printf("CYCLES_VALIDATE %u\n", (unsigned)(t_validate - t0));
    printf("CYCLES_LOAD %u\n", (unsigned)(t_load - t_validate));
    printf("CYCLES_LAUNCH_WAIT %u\n", (unsigned)(t_done - t_load));
    printf("CYCLES_TOTAL %u\n", (unsigned)(t_done - t0));

    if (errors == 0u) {
        printf("FIFO_POINTWISE_MONTGOMERY_PASS\n");
        return 0;
    }

    printf("FIFO_POINTWISE_MONTGOMERY_FAIL\n");
    return 4;
}
