# IPO_Boot_Firmware

Independent bare-metal x86 Boot Firmware (Reset Vector Initializer) for QEMU and PC-AT compatible machines.

---

## 📋 Architecture & Boot Flow

`IPO_Boot_Firmware` serves as the initial entry point for the bare-metal x86 boot process. It executes directly from the CPU hardware reset vector (`0xFFFFFFF0`, mapped to `0xF000:0xFFF0` in real mode) within a 256 KB Flash ROM.

```text
CPU Hardware Reset (CS:IP = F000:FFF0)
  │
  ▼
Jump to Real-Mode ROM Base (jmp 0xF000:0xF800)
  │
  ▼
Low-Level Hardware Initialization
  ├─ Real Mode segments established (DS=ES=0x0000, CS=0xF000)
  ├─ System stack configured at 0x0000:0x7000
  ├─ COM1 UART Serial initialized (115200 baud, 8N1)
  └─ VGA text adapter configured (Mode 03h, 80x25 colour)
  │
  ▼
BIOS Payload Relocation & Validation
  ├─ Copies 32 KB bios payload from ROM (0xF000:0000) to RAM (0x0800:0000)
  ├─ Validates 4-byte magic signature: 'IPOF' (0x464F5049)
  │
  ▼
Execution Handover (Contract 2)
  └─ Transfers control via: jmp 0x0800:0004
```

---

## ⚙️ Compilation Commands

### 📦 Install Dependencies
Install all necessary build tools and dependencies:
```bash
./install-dependencies.sh
```

### 🔨 Build Commands

```bash
# Compile Boot Firmware binaries and construct ROM images
make

# Run automated headless verification tests in QEMU
make test

# Clean all build artifacts
make clean
```

---

## 🚀 Emulation & Running (`make run`)

`make run` supports fully standalone operation or integration with external bios payloads and storage media:

### 1. Standalone Execution (No arguments)
Runs `IPO_Boot_Firmware` in isolation with internal diagnostics and hardware self-test:
```bash
make run
```

### 2. Running with an External BIOS Binary
Embeds a bios binary at offset `0x30000` (`0xF000:0000`) and transfers control to it:
```bash
make run BIOS=path/to/bios.bin
```

### 3. Running with an Attached Storage Disk
Attaches a raw disk image as primary IDE master (`0x80`):
```bash
make run OS=path/to/disk.img
```

### 4. Running with BIOS and Storage Media
Embeds the bios binary and attaches the storage media:
```bash
make run BIOS=path/to/bios.bin OS=path/to/disk.img
```

### 5. Selecting Storage Interface (`DRIVE_TYPE`)
You can choose the virtual storage bus controller for testing:
```bash
make run BIOS=path/to/bios.bin OS=path/to/disk.img DRIVE_TYPE=ide   # Default: Legacy IDE/PATA
make run BIOS=path/to/bios.bin OS=path/to/disk.img DRIVE_TYPE=ahci  # Modern SATA AHCI
make run BIOS=path/to/bios.bin OS=path/to/disk.img DRIVE_TYPE=usb   # USB 2.0 Flash Drive (EHCI BOT)
```

### 6. Packaging for Physical SPI Flash
Build a full unified ROM or a full-sized flash image ready for a physical SPI programmer:
```bash
# Build unified 256KB BIOS ROM:
make full-bios BIOS=path/to/bios.bin

# Build full-sized SPI Flash image (e.g. 4MB, 8MB, 16MB) padded with 0xFF:
make spi-flash BIOS=path/to/bios.bin FLASH_SIZE=4M
```

### 🔊 Audio Configuration
By default, QEMU connects the PC Speaker emulation to PulseAudio/PipeWire (`AUDIO=pa`). You can customize or disable the audio driver:
```bash
make run AUDIO=alsa ...   # Use ALSA
make run AUDIO=sdl ...    # Use SDL audio
make run AUDIO=none ...   # Disable audio connection
```

---

## 📦 Generated Artifacts

| File | Size | Description |
| :--- | :--- | :--- |
| `build/boot_firmware.bin` | 262,144 B | Complete 256 KB ROM image with internal diagnostic payload for standalone testing |
| `build/boot_firmware_template.bin` | 262,144 B | 256 KB ROM template with empty (0xFF) bios slot ready for external payloads |
| `build/boot_firmware_run.bin` | 262,144 B | Dynamically generated ROM embedding the specified external bios |
| `build/init.bin` | ~600 B | Assembled early initialization code (mapped to `0xF000:0xF800`) |
| `build/reset.bin` | 16 B | Hardware reset vector code (mapped to `0xFFFF:0x0000` / `0xF000:0xFFF0`) |

---

## 📖 Specifications & Contracts

See [docs/CONTRACT.md](docs/CONTRACT.md) for complete technical specifications:
- **Contract 1**: Hardware Reset Vector State & Geometry
- **Contract 2**: BIOS Handover State (`CS:IP = 0x0800:0x0004`, magic `'IPOF'`)