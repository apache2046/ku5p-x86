CC      = i686-w64-mingw32-gcc
LD      = i686-w64-mingw32-ld
OBJCOPY = i686-w64-mingw32-objcopy
OBJDUMP = i686-w64-mingw32-objdump

CFLAGS  = -O2 -march=i386 -m80387 -mfp-ret-in-387 -mno-sse -mno-mmx \
          -ffreestanding -fno-builtin -fno-pic -fno-pie \
          -fno-asynchronous-unwind-tables -fno-ident -mno-stack-arg-probe \
          -Wall -Wextra -Wno-unused-parameter -I.

BUILD   = build
BENCHES = nb_strsort nb_bitfield nb_assign nb_fourier nb_nnet nb_lu dhrystone coremark_algo

all: $(addprefix $(BUILD)/,$(addsuffix .bin,$(BENCHES)))

$(BUILD):
	mkdir -p $(BUILD)

$(BUILD)/entry.o: common/entry.S | $(BUILD)
	$(CC) $(CFLAGS) -c $< -o $@

$(BUILD)/crt_lib.o: common/crt_lib.c common/crt_lib.h | $(BUILD)
	$(CC) $(CFLAGS) -c $< -o $@

$(BUILD)/%.o: %.c common/crt_lib.h | $(BUILD)
	$(CC) $(CFLAGS) -c $< -o $@

$(BUILD)/%.pe: $(BUILD)/entry.o $(BUILD)/crt_lib.o $(BUILD)/%.o common/flat.ld
	$(LD) --image-base 0x0 --section-alignment 16 --file-alignment 16 -T common/flat.ld $(BUILD)/entry.o $(BUILD)/crt_lib.o $(BUILD)/$*.o -o $@

.PRECIOUS: $(BUILD)/%.pe

$(BUILD)/%.bin: $(BUILD)/%.pe
	$(OBJCOPY) -O binary -R .bss $< $@

clean:
	rm -rf $(BUILD)

.PHONY: all clean
