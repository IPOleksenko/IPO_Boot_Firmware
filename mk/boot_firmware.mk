# =============================================================================
#                 BOOT FIRMWARE BUILD RULES
# =============================================================================

# All source files that init.asm %includes
INIT_SRCS := $(SRC)/init.asm \
             $(SRC)/payload_call.asm \
             $(SRC)/car.asm \
             $(SRC)/chipset.asm \
             $(SRC)/mrc_440fx.asm \
             $(SRC)/smbus.asm \
             $(SRC)/mrc_q35.asm \
             $(SRC)/pic.asm \
             $(SRC)/pit.asm \
             $(INC)/contract.inc

boot_firmware: $(BOOT_FIRMWARE_BIN) $(BOOT_FIRMWARE_TMPL)

$(BUILD)/init.bin: $(INIT_SRCS)
	@mkdir -p $(BUILD)
	$(ASM) $(ASM_FLAGS) $(SRC)/init.asm -o $@

$(BUILD)/reset.bin: $(SRC)/reset.asm $(INC)/contract.inc
	@mkdir -p $(BUILD)
	$(ASM) $(ASM_FLAGS) $(SRC)/reset.asm -o $@

$(BUILD)/stub_bios.bin: $(TESTS)/stub_bios.bin.asm $(INC)/contract.inc
	@mkdir -p $(BUILD)
	$(ASM) $(ASM_FLAGS) $(TESTS)/stub_bios.bin.asm -o $@

# Standalone testable ROM: Boot_Firmware + embedded internal stub payload
$(BOOT_FIRMWARE_BIN): $(BUILD)/init.bin $(BUILD)/reset.bin $(BUILD)/stub_bios.bin $(TOOLS)/build_rom.sh
	$(TOOLS)/build_rom.sh $(ROMSIZE) $(FW_OFFSET) $(BUILD)/stub_bios.bin $(INIT_OFFSET) $(BUILD)/init.bin $(BUILD)/reset.bin $@

# Template ROM: Boot_Firmware with empty (0xFF) BIOS slot (for external integration)
$(BOOT_FIRMWARE_TMPL): $(BUILD)/init.bin $(BUILD)/reset.bin $(TOOLS)/build_rom.sh
	$(TOOLS)/build_rom.sh $(ROMSIZE) $(FW_OFFSET) "" $(INIT_OFFSET) $(BUILD)/init.bin $(BUILD)/reset.bin $@

# Run ROM: Builds complete ROM embedding the specified BIOS/BIOS
$(RUN_ROM): $(BUILD)/init.bin $(BUILD)/reset.bin $(TOOLS)/build_rom.sh $(FW_BIN)
	@fw_target="$(FW_BIN)"; \
	if [ ! -f "$$fw_target" ]; then \
		echo "ERROR: BIOS binary '$$fw_target' not found!" >&2; \
		echo "Usage: make run BIOS=/path/to/bios.bin [OS=/path/to/disk.img]" >&2; \
		exit 1; \
	fi; \
	$(TOOLS)/build_rom.sh $(ROMSIZE) $(FW_OFFSET) "$$fw_target" $(INIT_OFFSET) $(BUILD)/init.bin $(BUILD)/reset.bin $@

test: $(BOOT_FIRMWARE_BIN)
	$(TESTS)/run_qemu_test.sh $<

SPI_FLASH_BIN := $(BUILD)/spi_flash.bin
FLASH_SIZE    ?= 4M

spi-flash: $(SPI_FLASH_BIN)

$(SPI_FLASH_BIN): $(BOOT_FIRMWARE_BIN) $(TOOLS)/package_bios.py
	python3 $(TOOLS)/package_bios.py -i $(BOOT_FIRMWARE_BIN) -o $@ -s $(FLASH_SIZE)

.PHONY: boot_firmware test spi-flash
