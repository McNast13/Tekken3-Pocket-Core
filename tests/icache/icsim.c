// Instruction-cache model for the Tekken 3 core's MIPS (cpu.vhd), fed by a MAME debugger trace ("trace file,maincpu,noloop").
// Reads trace lines on stdin ("801BBC28: jal ..."), simulates several caches at once and prints, per game frame (a game
// frame ends when the PC reaches the vsync wait loop exit 0x801BBC78), instructions and line fills per cache.
//   usage: icsim [skip_frames] < trace      (or a FIFO)
// Cache rules, as cpu.vhd / psx_sdram_ctrl.sv (2026-11-27):
//   - direct mapped; a line holds L bytes; tag = full address above the index; one valid bit per word
//   - only KUSEG / KSEG0 (address bit 31..29 = 0xx or 100) and the boot ROM (0xBFC00000-0xBFFFFFFF) are cached
//   - a miss fills from the missing word to the END of the line (not the words before it): new tag, valid = those words
//   - "wrap" variants fill the whole line (for comparison)
// Clocks: the Pocket's fill costs ~6.7-6.9 clk1x per 4-word fill (t3fetch2); per word costs are estimated in summary.
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>

typedef struct { const char *name; int size, line, wrap; uint32_t *tag; uint8_t *valid; long fills, words, fills_f, words_f; } cache_t;

static cache_t C[] = {
   {"4K/16B",    4096, 16, 0}, {"4K/16B wrap", 4096, 16, 1},
   {"8K/16B",    8192, 16, 0}, {"16K/16B",   16384, 16, 0},
   {"8K/32B",    8192, 32, 0}, {"16K/32B",   16384, 32, 0},
};
#define NC (int)(sizeof C / sizeof C[0])

static int cacheable(uint32_t a) {
   if ((a >> 31) == 0) return 1;                 // KUSEG
   if ((a >> 29) == 4) return 1;                 // KSEG0
   if (a >= 0xBFC00000u) return 1;               // boot ROM (cpu.vhd caches it)
   return 0;
}

static void access(cache_t *c, uint32_t a) {
   int lines = c->size / c->line, wpl = c->line / 4;
   uint32_t idx = (a / c->line) % lines, tag = a / c->size, w = (a / 4) % wpl;
   if (c->tag[idx] == tag && (c->valid[idx] >> w) & 1) return;
   int first = c->wrap ? 0 : w;
   c->tag[idx] = tag;
   c->valid[idx] = 0;
   for (int i = first; i < wpl; i++) c->valid[idx] |= 1u << i;
   c->fills_f++; c->words_f += wpl - first;
}

int main(int argc, char **argv) {
   int skip = argc > 1 ? atoi(argv[1]) : 0;
   for (int i = 0; i < NC; i++) {
      int lines = C[i].size / C[i].line;
      C[i].tag = malloc(lines * 4); C[i].valid = calloc(lines, 1);
      for (int j = 0; j < lines; j++) C[i].tag[j] = 0xFFFFFFFFu;
   }
   char buf[512];
   long instr = 0, busy = 0, uncached = 0, frame = 0, nfr = 0, tinstr = 0, tbusy = 0;
   uint32_t last = 0;
   printf("frame instr busy uncached");
   for (int i = 0; i < NC; i++) printf(" | %s fills words", C[i].name);
   printf("\n");
   while (fgets(buf, sizeof buf, stdin)) {
      char *p = buf; while (*p == ' ') p++;
      char *e; uint32_t a = strtoul(p, &e, 16);
      if (e == p || *e != ':') continue;
      if (a == last && strstr(buf, "loops for")) continue;
      last = a;
      instr++;
      if (!((a >= 0x801BBC28 && a <= 0x801BBC74) || (a >= 0x801B2468 && a <= 0x801B2484))) busy++;   // vsync wait loop = idle
      if (cacheable(a)) { for (int i = 0; i < NC; i++) access(&C[i], a); } else uncached++;
      if (a == 0x801BBC78) {
         frame++;
         if (frame > skip) {
            printf("%ld %ld %ld %ld", frame, instr, busy, uncached);
            for (int i = 0; i < NC; i++) printf(" | %ld %ld", C[i].fills_f, C[i].words_f);
            printf("\n"); fflush(stdout);
            nfr++; tinstr += instr; tbusy += busy;
            for (int i = 0; i < NC; i++) { C[i].fills += C[i].fills_f; C[i].words += C[i].words_f; }
         }
         instr = busy = uncached = 0;
         for (int i = 0; i < NC; i++) C[i].fills_f = C[i].words_f = 0;
      }
   }
   if (nfr) {
      fprintf(stderr, "game frames %ld, mean instructions %.0f, busy (outside the vsync wait) %.0f\n", nfr, (double)tinstr / nfr, (double)tbusy / nfr);
      for (int i = 0; i < NC; i++)
         fprintf(stderr, "%-12s mean fills %7.0f  words %7.0f  (fills vs 4K/16B %+.0f%%)\n", C[i].name, (double)C[i].fills / nfr,
                 (double)C[i].words / nfr, 100.0 * ((double)C[i].fills / C[0].fills - 1));
   }
   return 0;
}
