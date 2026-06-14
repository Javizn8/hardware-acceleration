#include <stdio.h>
#include "dma.h"
#include "hart.h"

/* =====================================================================
 * EXAMPLE 1: SINGLE CHANNEL CONFIGURATION
 * =====================================================================
 * 
 * One DMA channel handles both:
 * - Input: Memory → Accelerator Input FIFO
 * - Output: Accelerator Output FIFO → Memory
 * 
 * Best for: Simple applications, area-constrained designs
 */

// Define source and destination memory regions (must be globally declared)
static uint32_t input_data[32];      // Input to accelerator
static uint32_t output_data[32];     // Output from accelerator
static const uint32_t TRANSACTION_SIZE = 32; // 32 words

/**
 * Single Channel Example: Basic accelerator usage
 * The DMA reads from input_data, pushes to accelerator input FIFO,
 * accelerator processes, DMA pops from output FIFO and writes to output_data
 */
void main(void) {
    printf("SINGLE_CHANNEL_DMA_TEST_START\n");
    for (int i = 0; i < 32; i++) {
        input_data[i] = i + 1; // Initialize input data (1 to 32)
        output_data[i] = 0;    // Clear output data
    }
    
    dma_init(NULL);  // Initialize DMA subsystem
    
    // ===== STEP 1: Define DMA Targets =====
    
    // Source target: input memory region
    static dma_target_t src_target = {
        .ptr = (uint8_t *)input_data,
        .inc_d1_du = 1,              // Increment by 1 data unit (word) after each read
        .type = DMA_DATA_TYPE_WORD,  // 32-bit words
        .trig = DMA_TRIG_MEMORY,     // Reading from memory
    };
    
    // Destination target: output memory region
    static dma_target_t dst_target = {
        .ptr = (uint8_t *)output_data,
        .inc_d1_du = 1,              // Increment by 1 data unit after each write
        .type = DMA_DATA_TYPE_WORD,
        .trig = DMA_TRIG_MEMORY,     // Writing to memory
    };
    
    // ===== STEP 2: Create Transaction =====
    static dma_trans_t trans = {
        .src = &src_target,
        .dst = &dst_target,
        .size_d1_du = TRANSACTION_SIZE,      // Transfer 64 words
        .dim = DMA_DIM_CONF_1D,              // 1D transaction
        .src_type = DMA_DATA_TYPE_WORD,
        .dst_type = DMA_DATA_TYPE_WORD,
        .mode = DMA_TRANS_MODE_SINGLE,       // Single transfer (not circular)
        .end = DMA_TRANS_END_INTR_WAIT,      // Wait for interrupt
        .channel = 0,                        // Use channel 0
        #if DMA_HW_FIFO_MODE
        .hw_fifo_en = 1,                     // Enable HW FIFO mode for accelerator
        #endif
    };
    
    // ===== STEP 3: Validate Transaction =====
    dma_config_flags_t res = dma_validate_transaction(
        &trans,
        DMA_ENABLE_REALIGN,           // Allow realignment if needed
        DMA_PERFORM_CHECKS_INTEGRITY  // Perform full integrity checks
    );
    
    if (res & DMA_CONFIG_CRITICAL_ERROR) {
        // Handle error
        return;
    }
    
    // ===== STEP 4: Load Transaction =====
    res = dma_load_transaction(&trans);
    
    if (res & DMA_CONFIG_CRITICAL_ERROR) {
        // Handle error
        return;
    }
    
    // ===== STEP 5: Launch Transaction =====
    // The single channel will:
    // 1. Read from input_data
    // 2. Push data to accelerator's input FIFO
    // 3. Accelerator processes data
    // 4. Pop results from accelerator's output FIFO
    // 5. Write to output_data
    res = dma_launch(&trans);
    
    // The program waits here until the transaction completes
    // (due to DMA_TRANS_END_INTR_WAIT)
}