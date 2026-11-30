# Repository Guidelines

## Project Structure & Module Organization

This is a Quartus II 13.1 FPGA project targeting the Cyclone III EP3C16F484C6.

- `README.md`: operating guide, board wiring, SD requirements, validation, and outstanding work.
- `top.v`: active top-level module; connects the switches and LEDs to the SD image loader and external SPI flash controller.
- `botao_led.v`: standalone switch-to-LED example.
- `led_blik.v`: defines the alternative `blink_led` module, using `CLOCK_50` and a counter to drive an LED.
- `Memory_copy.qpf` and `Memory_copy.qsf`: project revision, source list, device settings, and pin assignments.
- `output_files/`: compilation reports and programming outputs.
- `db/` and `incremental_db/`: generated Quartus databases.
- `simulation/modelsim/`: generated simulation netlists and timing files. Authored testbenches are in the repository root.

Edit source and project configuration, and regenerate tool outputs rather than editing them manually. Treat `.bak` files as backups, not authoritative sources.

## Build, Test, and Development Commands

Run from the repository root with Quartus II 13.1 installed:

```powershell
& 'C:\altera\13.1\quartus\bin64\quartus_sh.exe' --flow compile Memory_copy
```

This compiles the configured `Memory_copy` revision. Alternatively, open `Memory_copy.qpf` in Quartus and select **Processing > Start Compilation**. Review errors and warnings in `output_files/` before programming hardware.

For RTL simulation, configure the ModelSim-Altera executable location under Quartus **Tools > Options > EDA Tool Options**. The existing NativeLink report records a launch failure caused by an unset or missing executable path.

## Coding Style & Naming Conventions

Use four-space indentation and Verilog-compatible syntax. Match existing lowercase module names and preserve board signal names such as `CLOCK_50`, `SW0`, and `LEDG_0`. Use explicit signal widths, sized constants, nonblocking assignments in clocked logic, and continuous assignments for simple combinational connections. No formatter or linter configuration is present.

When changing the top-level module, update `TOP_LEVEL_ENTITY` and verify source entries and pin assignments in the Quartus settings.

## Testing Guidelines

The repository includes RTL testbenches for the top level, SD reader, and FAT image loader. See the README for commands. No coverage threshold is configured. Add simulation testbenches named `<module>_tb.v` for behavioral changes. Check both switch states for `botao_led`; check counter rollover and LED duty cycle for `blink_led`. Record simulation results and any board checks in the change description.

## Commit & Pull Request Guidelines

No Git metadata is available in this checkout, so historical commit conventions cannot be established. Use concise, imperative subjects such as `Fix LED counter rollover`. Describe the behavior changed, affected modules or pins, tool version, and build or simulation results. Link related issues when available and include waveforms when they clarify timing behavior.