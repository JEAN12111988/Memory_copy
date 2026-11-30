onerror {quit -code 1}
vlib jedec_sim_work
vmap work jedec_sim_work
vlog SPI.v flash_controller.v sd_reader.v sd_image_loader.v sd_flash_workflow.v led_blink.v top.v top_tb.v
vsim work.top_tb
run -all
quit -code 0
