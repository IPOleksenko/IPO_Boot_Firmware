# =============================================================================
#                     TOOLS
# =============================================================================

ASM     := nasm
QEMU    := qemu-system-i386

# =============================================================================
#                 PROJECT DIRECTORIES
# =============================================================================

SRC     := src
BUILD   := build
INC     := include
TOOLS   := tools
TESTS   := tests

# =============================================================================
#                 ROM GEOMETRY (256 KB)
# =============================================================================

ROMSIZE     := 262144
FW_OFFSET   := 196608  # 0x30000 (mapped to 0xFFFF0000 / alias 0xF000:0x0000)
INIT_OFFSET := 260096  # 0x3F800 (mapped to 0xFFFFF800 / alias 0xF000:0xF800)

# =============================================================================
#                 OUTPUT ARTIFACTS
# =============================================================================

BOOT_FIRMWARE_BIN  := $(BUILD)/boot_firmware.bin
BOOT_FIRMWARE_TMPL := $(BUILD)/boot_firmware_template.bin
RUN_ROM      := $(BUILD)/boot_firmware_run.bin

# =============================================================================
#                 FLAGS
# =============================================================================

ASM_FLAGS := -f bin -I$(INC) -I$(SRC)

# =============================================================================
#                 EMULATION RUN ARGUMENTS
# =============================================================================

# BIOS / BIOS binary to embed into ROM (optional: make run BIOS=/path/to/bios.bin)
BIOS     ?=
FW       ?= $(BIOS)
BIOS ?= $(FW)
FW_BIN   ?= $(BIOS)

ifeq ($(FW_BIN),1)
FW_BIN := ../IPO_BIOS/build/bios.bin
else ifeq ($(FW_BIN),default)
FW_BIN := ../IPO_BIOS/build/bios.bin
endif

# Target OS storage media (optional: make run OS=/path/to/disk.img)
OS       ?=
OS_IMAGE ?= $(OS)
MEM      ?= 8192

# Determine active ROM for emulation:
# If BIOS/BIOS is provided, build RUN_ROM; otherwise run standalone BOOT_FIRMWARE_BIN
ifeq ($(FW_BIN),)
TARGET_ROM := $(BOOT_FIRMWARE_BIN)
else
TARGET_ROM := $(RUN_ROM)
endif

# Base QEMU flags for running Boot Firmware
QEMU_FLAGS := -M pc -m $(MEM) -bios $(TARGET_ROM) -serial stdio

# Audio configuration for PC Speaker (matching IPO_OS)
AUDIO ?= pa
ifneq ($(AUDIO),none)
QEMU_FLAGS += -audiodev $(AUDIO),id=pa -machine pcspk-audiodev=pa
endif

# If an OS storage media image is supplied, attach it as primary IDE master (disk 0x80)
ifneq ($(OS_IMAGE),)
QEMU_FLAGS += -drive format=raw,file=$(OS_IMAGE),if=ide,index=0
# Optional secondary disk (e.g. IPO_OS disk pool)
DISK ?=
ifneq ($(DISK),)
QEMU_FLAGS += -drive format=raw,file=$(DISK),if=ide,index=1
else ifneq ($(wildcard $(dir $(OS_IMAGE))disk.img),)
QEMU_FLAGS += -drive format=raw,file=$(dir $(OS_IMAGE))disk.img,if=ide,index=1
else ifneq ($(wildcard $(dir $(OS_IMAGE))../build/disk.img),)
QEMU_FLAGS += -drive format=raw,file=$(dir $(OS_IMAGE))../build/disk.img,if=ide,index=1
endif
endif

QEMU_FLAGS += $(QEMU_EXTRA)
