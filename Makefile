# Reset vector boot Firmware

.DEFAULT_GOAL := all

include mk/config.mk
include mk/boot_firmware.mk
include mk/run.mk
include mk/clean.mk

all: boot_firmware

.PHONY: all boot_firmware run clean
