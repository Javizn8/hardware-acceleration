# Programación de la Nexys A7-100T — FPGA-light final

## Descripción

Este directorio contiene el bitstream validado de la variante **FPGA-light final** del integrador de acelerador Falcon en GR-HEEP/X-HEEP, listo para programar directamente una placa **Nexys A7-100T** sin necesidad de regenerar el diseño en Vivado.

| Campo | Valor |
|-------|-------|
| Board | Nexys A7-100T |
| FPGA | Xilinx/AMD Artix-7 XC7A100T |
| Top module | `xilinx_gr_heep_wrapper` |
| Vivado | 2025.1 |
| Fecha de generación | 18/08/2026 15:04:22 |
| Validado por | Programación JTAG |

## Archivos

| Archivo | Descripción |
|---------|-------------|
| `falcon_gr_heep_final_light_nexys_a7_100t.bit` | Bitstream de programación |
| `program_nexys_a7.tcl` | Script TCL autocontenido para programación por lotes |
| `README.md` | Este archivo |

## Identidad del bitstream

| Campo | Valor |
|-------|-------|
| Nombre | `falcon_gr_heep_final_light_nexys_a7_100t.bit` |
| Tamaño | 3,825,923 bytes |
| SHA-256 | `2703784df4c9215ae28b8904c96b4179f8f377e8d5b3aa6ed847dccb03ef093f` |

Verificar la integridad del archivo:

```bash
sha256sum falcon_gr_heep_final_light_nexys_a7_100t.bit
```

El resultado debe ser exactamente:
```
2703784df4c9215ae28b8904c96b4179f8f377e8d5b3aa6ed847dccb03ef093f
```

## Programación manual con Vivado Hardware Manager

1. Conectar y encender la Nexys A7-100T.
2. Conectar el cable USB-JTAG integrado (conector micro-USB).
3. Abrir Vivado 2025.1.
4. Abrir **Hardware Manager**.
5. Seleccionar **Open Target → Auto Connect**.
6. Seleccionar el dispositivo `xc7a100t_0`.
7. Elegir **Program Device**.
8. Seleccionar `falcon_gr_heep_final_light_nexys_a7_100t.bit` de este directorio.
9. Ejecutar **Program**.

## Programación mediante script TCL

Desde la línea de comandos, ejecutar:

```bash
vivado -mode batch -source program_nexys_a7.tcl
```

En Windows (PowerShell):

```powershell
vivado.bat -mode batch -source program_nexys_a7.tcl
```

El script detecta automáticamente el dispositivo `xc7a100t` conectado por JTAG y carga el bitstream sin necesidad de configurar rutas adicionales.

## Contenido de la aplicación integrada

El bitstream contiene el SoC completo de GR-HEEP/X-HEEP con:

- **CPU RISC-V** (CV32E40X) ejecutando la aplicación de validación.
- **Acelerador Falcon** en variante FPGA-light:
  - NTT/iNTT HLS deshabilitados (`ENABLE_HLS_NTT=0`, `ENABLE_HLS_INTT=0`).
  - Pointwise ligero con datapath XOR (`ENABLE_LIGHT_POINTWISE=1`).
  - DSP eliminados (`ENABLE_FPGA_ULTRALIGHT=1`).
  - Block RAM para `pointwise_mem_q` e `obi_window_mem_q`.
- **Controlador DMA** integrado.
- **Interfaz OBI** del acelerador.
- **Registros de control/estado** e interrupción.

## Salida esperada

La aplicación de validación transmite resultados por el **UART** integrado del SoC. La velocidad de baudios y el puerto COM dependen de la configuración del proyecto y del sistema operativo del host. Consultar la documentación del proyecto para la configuración exacta del UART.

## Advertencias

- **No seleccionar un dispositivo diferente de `xc7a100t`**. Este bitstream es exclusivo para la Nexys A7-100T.
- El bitstream fue generado con **Vivado 2025.1**. Versiones anteriores pueden no ser compatibles.
- Este bitstream **valida la integración física** SoC RISC-V, DMA, OBI y acelerador FPGA-light.
- La **funcionalidad criptográfica completa** de Falcon se validó en simulación. La variante FPGA-light reemplaza las operaciones pesadas (NTT/iNTT/multiplicación modular) para permitir su implementación en la placa con los recursos disponibles.

## Verificación posterior a la programación

Tras programar la placa, conectar un terminal serie a 115200 baudios (o la velocidad configurada en el proyecto) para observar la salida de la aplicación de validación. La salida exacta depende de la aplicación compilada en el bitstream.
