# Evidence — Falcon Accelerator Integration in GR-HEEP/X-HEEP

This directory contains curated simulation logs and metrics that validate the integration of a Post-Quantum Cryptography (PQC) Falcon accelerator into the GR-HEEP RISC-V SoC.

## Structure

```
evidence/
├── README.md                  # This file
├── MANIFEST_SHA256.txt        # SHA-256 integrity manifest
├── simulation/                # Falcon pipeline simulation evidence
│   ├── falcon_pipeline_uart.log
│   └── falcon_metrics_final.md
├── dma_obi/                   # DMA via OBI window evidence
│   ├── obi_64.log
│   ├── obi_256.log
│   ├── obi_512.log
│   └── obi_1024.log
└── dma_fifo/                  # DMA via HW FIFO evidence
    ├── fifo_64.log
    ├── fifo_256.log
    ├── fifo_512.log
    ├── fifo_1024.log
    └── fifo_pointwise_montgomery_1024.log
```

## Branches and Commits

| Branch | Commit | Description |
|--------|--------|-------------|
| `tfm-final` | (this branch) | Curated evidence for TFM delivery |
| `fifo-pointwise-montgomery` | `68470d5` | Final OBI vs FIFO comparison for Montgomery pointwise |
| `ntt-intt-dma-integration` | `49f6dbd` | Last complete DMA–OBI version with full NTT→iNTT pipeline |
| `main` | `377ad02` | Upstream GR-HEEP base |

**Note:** `ntt-intt-dma-integration` is the last version that contains a fully working DMA–OBI pipeline with NTT, pointwise, and iNTT stages validated. The `fifo-pointwise-montgomery` branch (base of this delivery) adds a fair OBI benchmark for the Montgomery pointwise comparison.

## Evidence: Falcon Pipeline (`simulation/`)

### `falcon_pipeline_uart.log`

Source: `uart0_last.log` from the Verilator simulation on the `fifo-pointwise-montgomery` branch.

Contains the NTT16 dummy mode test:

```
Falcon accelerator PQC_Falcon-like NTT16 test
Dummy mode input written: 0x12345678
Dummy result:   0xe8285978
Dummy expected: 0xe8285978
Dummy OK
```

**Result:** PASS — the accelerator correctly computes the dummy NTT16 transformation.

### `falcon_metrics_final.md`

Source: extracted from commit `922124a` on the `ntt-intt-dma-integration` branch (file does not exist on `main` or `fifo-pointwise-montgomery`).

Contains the full Falcon pipeline metrics:

| Stage | Cycles |
|-------|-------:|
| NTT1024(A) — `PIPE_NTTA_CYCLES` | 8,421 |
| NTT1024(B) — `PIPE_NTTB_CYCLES` | 8,419 |
| POINTWISE_MUL1024_MONTY — `PIPE_POINTWISE_MONTY_CYCLES` | 1,042 |
| iNTT1024 — `PIPE_INTT_CYCLES` | 8,610 |
| **Total pipeline — `PIPE_TOTAL_CYCLES`** | **256,002** |
| Accelerator compute — `PIPE_ACCEL_COMPUTE_CYCLES` | 26,492 |
| Data movement overhead — `PIPE_DATA_MOVEMENT_OVERHEAD_CYCLES` | 229,510 |

Checksums: `PIPE_CHECKSUM_DIRECT = 127`, `PIPE_CHECKSUM_CORRECTED_MINUS_4095 = 4422`.

Validation status: Dummy OK, NTT16 OK, PW16 OK, PW1024 OK, PM OK.

## Evidence: DMA via OBI Window (`dma_obi/`)

Logs `obi_64.log`, `obi_256.log`, `obi_512.log`, `obi_1024.log` contain Falcon DMA cycle benchmarks using the OBI data window.

Each log demonstrates bidirectional DMA transfer:

- **RAM → Falcon** (`DMA_RAM_TO_FALCON_*`)
- **Falcon → RAM** (`DMA_FALCON_TO_RAM_*`)
- **RAM → Falcon → RAM** (`DMA_RAM_FALCON_RAM_*`)

Key results for 1024 words (`obi_1024.log`):

| Metric | Value |
|--------|------:|
| `CPU_RAM_FALCON_RAM_CYCLES` | 15,376 |
| `DMA_RAM_FALCON_RAM_TOTAL_CYCLES` | 3,858 |
| `FALCON_DMA_CYCLE_BENCH_ERRORS` | 0 |
| `CHECKSUM` | 0x00000400 (correct) |

**Result:** All four sizes pass with zero errors. Scalability is demonstrated across 64→1024 words.

**Note:** No log containing `OBI_POINTWISE_MONTGOMERY_START` / `DMA_HW_FIFO_MODE 0` was found in any branch. The OBI pointwise Montgomery test was implemented (commit `68470d5`, source file `obi_pointwise_montgomery_fair/main.c`) but never executed to produce a log capture.

## Evidence: DMA via HW FIFO (`dma_fifo/`)

Logs `fifo_64.log`, `fifo_256.log`, `fifo_512.log`, `fifo_1024.log` contain DMA benchmarks using the hardware FIFO.

### Scalability Results

| Words | `CYCLES_VALIDATE` | `CYCLES_LOAD` | `CYCLES_LAUNCH_WAIT` | `CYCLES_TOTAL` | Result |
|------:|------------------:|--------------:|----------------------:|---------------:|--------|
| 64 | 177 | 6,703 | 6,083 | 12,963 | PASS |
| 256 | 176 | 6,682 | 6,182 | 13,040 | PASS |
| 512 | 177 | 6,704 | 6,436 | 13,317 | PASS |
| 1024 | 177 | 6,694 | 6,926 | 13,797 | PASS |

### `fifo_pointwise_montgomery_1024.log` — Pointwise Montgomery via FIFO

This is the key comparison log for the OBI vs FIFO architectural evaluation.

| Metric | Value | Interpretation |
|--------|------:|----------------|
| `CYCLES_LAUNCH_WAIT` | **11,992** | Intervalo launch + wait hardware. Utilizado para la comparación arquitectónica OBI vs FIFO. |
| `CYCLES_TOTAL` | **25,254** | Ejecución completa del benchmark: validate (174) + load (13,088) + launch_wait (11,992). Incluye preparación y validación software. |
| `CHECKSUM` | 0x00000cef | Coincide con `EXPECTED_CHECKSUM`. |
| `ERRORS` | 0 | Sin errores. |
| Result | **PASS** | `FIFO_POINTWISE_MONTGOMERY_PASS` |

**Why two cycle counts?**

- **11,992 cycles (CYCLES_LAUNCH_WAIT):** This measures only the hardware launch and wait phase, excluding software overhead. It is the metric used for fair architectural comparison between OBI window and HW FIFO implementations.
- **25,254 cycles (CYCLES_TOTAL):** This is the full benchmark including software preparation (validate), data loading, and the launch/wait phase. It represents end-to-end performance.

## Relation to TFM Tables

These logs correspond to the following results in the TFM document:

- **Table: Falcon Pipeline Metrics** → `falcon_metrics_final.md`
- **Table: DMA OBI Scalability** → `obi_64/256/512/1024.log`
- **Table: DMA FIFO Scalability** → `fifo_64/256/512/1024.log`
- **Table: OBI vs FIFO Pointwise Montgomery** → `fifo_pointwise_montgomery_1024.log` (FIFO column) + `FALCON_DMA_CYCLE_BENCH` from OBI logs (OBI column)

## Pending Evidence

| Item | Status | Notes |
|------|--------|-------|
| OBI Pointwise Montgomery (`DMA_HW_FIFO_MODE 0`) | **Not found** | Source code exists in `fifo-pointwise-montgomery` branch (`obi_pointwise_montgomery_fair/main.c`) but no execution log was captured. Logs are not tracked in git (`.gitignore`). |
| 32-word DMA tests | **Not found** | No `obi_32.log` or `fifo_32.log` exists in any branch. |
| INTT individual validation | Pending | `falcon_metrics_final.md` shows `INTT OK: -` (not yet validated standalone). |
| Full pipeline with real Falcon coefficients | Pending | Current pipeline metrics use HLS-simulated data. |

## Repository

- **Fork:** https://github.com/Javizn8/hardware-acceleration
- **Upstream:** https://github.com/x-heep/GR-HEEP
- **Delivery branch:** `tfm-final`
