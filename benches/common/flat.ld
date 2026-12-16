ENTRY(_start)

SECTIONS {
  . = 0x00010000;

  .entry 0x00010000 : {
    KEEP(*(.entry))
  }

  .text : ALIGN(16) {
    *(.text .text.*)
  }

  .rodata : ALIGN(16) {
    *(.rodata .rodata.* .rdata .rdata.*)
  }

  .data : ALIGN(16) {
    *(.data .data.*)
  }

  .bss (NOLOAD) : ALIGN(16) {
    __bss_start = .;
    *(.bss .bss.* COMMON)
    __bss_end = .;
  }

  /DISCARD/ : {
    *(.comment)
    *(.eh_frame*)
    *(.note*)
    *(.drectve)
    *(.debug*)
    *(.reloc)
    *(.idata*)
  }
}
