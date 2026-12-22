OUTPUT_FORMAT("elf32-i386")
OUTPUT_ARCH(i386)
ENTRY(_romstage_entry)

SECTIONS
{
    . = ROMSTAGE_BASE;

    .text : {
        KEEP(*(.text.entry))
        *(.text*)
    }

    .rodata : ALIGN(4) {
        *(.rodata*)
        *(.data.rel.ro*)
    }

    .data : ALIGN(4) {
        *(.data*)
    }

    .bss : ALIGN(4) {
        *(.bss*)
        *(COMMON)
    }

    ASSERT(SIZEOF(.data) == 0 && SIZEOF(.bss) == 0, "romstage must be pure Flash-XIP with empty .data and .bss")

    /DISCARD/ : {
        *(.note*)
        *(.comment*)
        *(.eh_frame*)
    }
}
