# Reset vector boot Firmware

.DEFAULT_GOAL := all

include mk/config.mk
include mk/build.mk
include mk/run.mk
include mk/clean.mk

all: boot_firmware

.PHONY: all boot_firmware run clean
