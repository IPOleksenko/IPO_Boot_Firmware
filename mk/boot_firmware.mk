# =============================================================================
#                 BOOT FIRMWARE BUILD RULES
# =============================================================================

boot_firmware: $(BOOT_FIRMWARE_BIN) $(BOOT_FIRMWARE_TMPL)

$(BUILD)/init.bin: $(SRC)/init.asm $(SRC)/payload_call.asm $(INC)/contract.inc
	@mkdir -p $(BUILD)
	$(ASM) $(ASM_FLAGS) $(SRC)/init.asm -o $@

$(BUILD)/reset.bin: $(SRC)/reset.asm $(INC)/contract.inc
	@mkdir -p $(BUILD)
	$(ASM) $(ASM_FLAGS) $(SRC)/reset.asm -o $@

$(BUILD)/stub_bios.bin: $(TESTS)/stub_bios.bin.asm $(INC)/contract.inc
	@mkdir -p $(BUILD)
	$(ASM) $(ASM_FLAGS) $(TESTS)/stub_bios.bin.asm -o $@

# Standalone testable ROM: Boot_Firmware + embedded Stub BIOS
$(BOOT_FIRMWARE_BIN): $(BUILD)/init.bin $(BUILD)/reset.bin $(BUILD)/stub_bios.bin $(TOOLS)/build_rom.sh
	$(TOOLS)/build_rom.sh $(ROMSIZE) $(FW_OFFSET) $(BUILD)/stub_bios.bin $(INIT_OFFSET) $(BUILD)/init.bin $(BUILD)/reset.bin $@

# Template ROM: Boot_Firmware with empty (0xFF) BIOS slot (for external integration)
$(BOOT_FIRMWARE_TMPL): $(BUILD)/init.bin $(BUILD)/reset.bin $(TOOLS)/build_rom.sh
	$(TOOLS)/build_rom.sh $(ROMSIZE) $(FW_OFFSET) "" $(INIT_OFFSET) $(BUILD)/init.bin $(BUILD)/reset.bin $@

# Run ROM: Builds complete ROM embedding the specified BIOS/BIOS
$(RUN_ROM): $(BUILD)/init.bin $(BUILD)/reset.bin $(TOOLS)/build_rom.sh
	@if [ ! -f "$(FW_BIN)" ] && [ "$(FW_BIN)" = "../IPO_BIOS/build/bios.bin" ]; then \
		echo "[IPO_Boot_Firmware] BIOS binary not found, building IPO_BIOS..."; \
		$(MAKE) -C ../IPO_BIOS; \
	fi
	@if [ ! -f "$(FW_BIN)" ]; then \
		echo "ERROR: BIOS binary '$(FW_BIN)' not found!" >&2; \
		echo "Usage: make run BIOS=/path/to/bios.bin OS=/path/to/disk.img" >&2; \
		exit 1; \
	fi
	$(TOOLS)/build_rom.sh $(ROMSIZE) $(FW_OFFSET) $(FW_BIN) $(INIT_OFFSET) $(BUILD)/init.bin $(BUILD)/reset.bin $@

test: $(BOOT_FIRMWARE_BIN)
	$(TESTS)/run_qemu_test.sh $<

.PHONY: boot_firmware test
