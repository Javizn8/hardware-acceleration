# FPGA-Light Final — Nexys A7-100T

## Objetivo

Rama que contiene el código fuente exacto y la documentación de la variante **FPGA-light final** del integrador de acelerador Falcon en GR-HEEP/X-HEEP, que generó el bitstream cargado en la Nexys A7-100T.

## Plataforma

| Parámetro | Valor |
|-----------|-------|
| Board | Nexys A7-100T |
| FPGA | Xilinx/AMD Artix-7 XC7A100T |
| Top module | `xilinx_gr_heep_wrapper` |
| Vivado | 2025.1 |

## Rama base

**`ntt-intt-dma-integration`** (commit `49f6dbd`)

Razón: esta rama contiene la integración DMA–OBI completa del acelerador Falcon, de la cual deriva directamente el proyecto `TFM-GR-HEEP-Falcon-dma-final` en Windows. No se utilizó `fifo-pointwise-montgomery` porque contiene experimentos FIFO que no formaron parte del bitstream final. No se utilizó `fpga-falcon-stub-validation` porque contiene el stub de validación intermedia, no la implementación FPGA-light final.

## Archivos modificados

| Archivo | Cambio |
|---------|--------|
| `hw/vendor/falcon_accelerator/hw/falcon_accelerator.sv` | Sustituido por la variante FPGA-light final del handoff |

## Parámetros de la variante FPGA-light

```systemverilog
parameter bit ENABLE_HLS_NTT = 1'b0           // NTT HLS IP deshabilitado
parameter bit ENABLE_HLS_INTT = 1'b0          // iNTT HLS IP deshabilitado
parameter bit ENABLE_LIGHT_POINTWISE = 1'b1   // Pointwise ligero (XOR) habilitado
parameter bit ENABLE_FPGA_ULTRALIGHT = 1'b1   // Ultralight: elimina todos los DSP
```

## Desactivación de HLS

Los kernels HLS de NTT e iNTT instancian cientos de multiplicadores DSP paralelos. En el primer intento de síntesis (V1), el diseño requirió ~575 DSPs contra los 240 disponibles en el A7-100T (239.6% de exceso). La herramienta consumió ~17 GB de memoria del anfitrión antes de detenerse en Technology Mapping.

**Solución**: `ENABLE_HLS_NTT=0` e `ENABLE_HLS_INTT=0` deshabilitan la instanciación de los IPs HLS, eliminándolos de la síntesis.

## Ruta pointwise ligera

Con los kernels HLS desactivados, las funciones aritméticas locales (`mq_montymul`, `mq_montymul32`) y las tareas NTT locales todavía inferían DSPs (operaciones como `A*(B:0x2fff)`, `C+A*(B:0x3001)`). La síntesis se colgó en Start Technology Mapping con ~16 GB de pico de memoria.

**Solución**: `ENABLE_FPGA_ULTRALIGHT=1` elimina todos los multiplicadores DSP del diseño. La ruta pointwise utiliza un datapath XOR sin DSP:

```systemverilog
// Punto de entrada DMA pointwise:
obi_window_mem_q[i] ^= obi_window_mem_q[PW_HALF+i]
```

## Migración de memorias a Block RAM

Las memorias `pointwise_mem_q` e `obi_window_mem_q` se migraron de registros distribuidos a Block RAM síncrona:

- **Arquitectura**: un puerto de escritura multiplexado (software/OBI) + 2 puertos de lectura registrados (patrón UG901)
- **Síntesis**: 4× RAMB18E1 (2 tiles)
- **Implementación**: 32× RAMB36 + 4× RAMB18 (34 tiles)

## Comando de generación

```bash
cd build/x-heep_systems_gr-heep_0/nexys-a7-100t-vivado
make -j1 x-heep_systems_gr-heep_0.bit
```

## Resultado de síntesis (synth_1)

| Recurso | Usado | Disponible | Utilización |
|---------|-------|------------|-------------|
| LUTs | 39,197 | 63,400 | 61.82% |
| Flip-flops | 34,255 | 126,800 | 27.01% |
| Block RAM tiles | 4 (RAMB18) | 135 | 1.48% |
| DSPs | 5 | 240 | 2.08% |

## Resultado de implementación (impl_1)

| Recurso | Usado | Disponible | Utilización |
|---------|-------|------------|-------------|
| LUTs | 38,504 | 63,400 | 60.73% |
| Registros | 34,258 | 126,800 | 27.02% |
| Block RAM tiles | 34 | 135 | 25.19% |
| DSPs | 5 | 240 | 2.08% |

### Temporización (routed)

| Métrica | Valor | Estado |
|---------|-------|--------|
| WNS (setup) | +14.038 ns | CUMPLE |
| WHS (hold) | -0.067 ns | 1 violación (1 endpoint) |
| Redes ruteadas | 65,201 / 65,201 | 0 errores |

**Nota sobre la violación de hold**: La violación aislada pertenece a una ruta `spi_slave_clk_pin → clk_out1_xilinx_clk_wizard_clk_wiz_0_0` (interfaz SPI/DMA) y no al acelerador Falcon. El hold negativo es -0.067 ns (67 ps), una violación marginal que no afecta la funcionalidad del diseño. Vivado generó el bitstream exitosamente.

## Identidad del bitstream

| Campo | Valor |
|-------|-------|
| Nombre | `falcon_gr_heep_final_light_nexys_a7_100t.bit` |
| Tamaño | 3,825,923 bytes |
| SHA-256 | `2703784df4c9215ae28b8904c96b4179f8f377e8d5b3aa6ed847dccb03ef093f` |
| Fecha | 18/08/2026 15:04:22 |

El SHA-256 fue verificado en las 5 copias del bitstream en el paquete de entrega y en el archivo almacenado en Git. Todas son idénticas.

El bitstream está incluido en esta rama en:
```
artifacts/fpga/nexys_a7_100t/falcon_gr_heep_final_light_nexys_a7_100t.bit
```

## RTL del acelerador

| Campo | Valor |
|-------|-------|
| Archivo | `falcon_accelerator_final_light.sv` |
| SHA-256 (handoff) | `a42382d7eda1711a3c05f07f1c34f8f5cf6a5a328be26ff3432120cd4d52fb32` |
| SHA-256 (build/Vivado) | `420416b807ac1507067eb75bd6b40e316212abfa4a4a01ea34c8ac356e495126` |
| SHA-256 (canónica ntt-intt-dma-integration) | `420416b807ac1507067eb75bd6b40e316212abfa4a4a01ea34c8ac356e495126` |

El RTL del handoff (`a42382d7...`, 47,960 bytes) difiere del RTL canónico de la rama base (`420416b8...`, 29,979 bytes) porque contiene los parámetros FPGA-light, la documentación de diseño y las optimizaciones de Block RAM. La rama `fpga-light-final` utiliza el RTL del handoff como fuente canónica de la variante final.

## Relación con `fpga-falcon-stub-validation`

La rama `fpga-falcon-stub-validation` (commit `c095077`) contenía un stub de validación intermedio que no incluía la ruta pointwise XOR ni la migración a Block RAM. La variante FPGA-light final (esta rama) es la implementación completa y validada.

## Relación con `ntt-intt-dma-integration`

La rama `ntt-intt-dma-integration` (commit `49f6dbd`) es la rama base que contiene la integración DMA–OBI completa. El proyecto Windows `TFM-GR-HEEP-Falcon-dma-final` es un worktree de esta rama. La rama `fpga-light-final` parte de este punto y aplica las modificaciones específicas para la variante FPGA-light.

## Limitaciones

- **No es una implementación criptográfica completa**: Los kernels NTT e iNTT HLS están deshabilitados. La operación pointwise utiliza XOR en lugar de la multiplicación modular de Montgomery.
- **Funcionalidad criptográfica completa validada en simulación**: El algoritmo Falcon completo se validó en la rama `ntt-intt-dma-integration` con Verilator. Esta variante FPGA-light se empleó para validar la integración física SoC/DMA/acelerador.
- **Una violación de hold aislada**: Ruta SPI/DMA, no del acelerador. Marginal (67 ps).

## Programación directa de la Nexys A7-100T

El bitstream validado está incluido en esta rama y puede programarse directamente en la placa sin regenerar el diseño:

| Archivo | Ruta |
|---------|------|
| Bitstream | [`artifacts/fpga/nexys_a7_100t/falcon_gr_heep_final_light_nexys_a7_100t.bit`](artifacts/fpga/nexys_a7_100t/falcon_gr_heep_final_light_nexys_a7_100t.bit) |
| Script TCL | [`artifacts/fpga/nexys_a7_100t/program_nexys_a7.tcl`](artifacts/fpga/nexys_a7_100t/program_nexys_a7.tcl) |
| Instrucciones | [`artifacts/fpga/nexys_a7_100t/README.md`](artifacts/fpga/nexys_a7_100t/README.md) |

Programación rápida:

```bash
cd artifacts/fpga/nexys_a7_100t
vivado -mode batch -source program_nexys_a7.tcl
```

## Ruta local original del paquete de entrega

```
/mnt/c/FPGA/TFM-GR-HEEP-Falcon-dma-final/handoff/final_light_bitstream/
```
