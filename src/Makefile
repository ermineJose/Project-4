CC = gcc
CFLAGS = -Wall -Wextra -O2
TARGETS = vfio_dma_demo

all: $(TARGETS)

vfio_dma_demo: vfio_dma_demo.c
	$(CC) $(CFLAGS) -o $@ $<

clean:
	rm -f $(TARGETS)

.PHONY: all clean
