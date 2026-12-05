// Tekken 3 CPU profile from a MAME debugger trace ("trace file,maincpu,noloop"; lines "801BBC28: jal  ...").
// Per game frame (ends when the PC reaches the vsync wait exit 0x801BBC78) it prints busy instructions (outside the vsync wait
// and the rand() spin, as tests/icache/icsim.c), GTE commands and GTE register moves. It also keeps self-time (busy
// instructions) per function: a function is the address a jal / jalr lands on, left again through "jr ra" (a shadow call
// stack; interrupts and longjmp-style exits can mis-attribute a little).
//   usage: prof HEAVY [skip_frames] < trace > frames.txt      functions go to funcs.txt in the current directory:
//   "entry  all_frames_total  heavy_frames_total  calls_all  calls_heavy", heavy = frames with busy >= HEAVY
// Two passes are not possible on a FIFO, so per-function counts for the current frame are kept and added to "heavy" at
// the frame's end when it turns out heavy.
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>

#define HS (1 << 16)
typedef struct { uint32_t pc; long all, heavy, cur, calls, callsh, callscur; } fn_t;
static fn_t T[HS];
static int used[HS], nused;

static fn_t *fn(uint32_t pc) {
   uint32_t h = (pc >> 2) * 2654435761u >> 16;
   while (T[h].pc && T[h].pc != pc) h = (h + 1) & (HS - 1);
   if (!T[h].pc) { T[h].pc = pc; used[nused++] = h; }
   return &T[h];
}

static const char *gte_cmd[] = {"rtps", "rtpt", "nclip", "op", "dpcs", "intpl", "mvmva", "ncds", "cdp", "ncdt", "nccs", "cc",
   "ncs", "nct", "sqr", "dcpl", "dpct", "avsz3", "avsz4", "gpf", "gpl", "ncct", NULL};
static const char *gte_mov[] = {"mtc2", "mfc2", "ctc2", "cfc2", "lwc2", "swc2", NULL};
static int in(const char *m, const char **l) { for (; *l; l++) if (!strcmp(m, *l)) return 1; return 0; }

int main(int argc, char **argv) {
   long heavy_thr = argc > 1 ? atol(argv[1]) : 450000;
   int skip = argc > 2 ? atoi(argv[2]) : 0;
   char buf[512], mn[32], args[128];
   uint32_t stack[256]; int sp = 0;
   fn_t *cur = fn(0x1);                       // "unknown" until the first call
   int pend_call = 0, pend_ret = 0;
   long busy = 0, gtec = 0, gtem = 0, frame = 0, rtpt = 0, rtps = 0;
   uint32_t last = 0;
   printf("frame busy gte_cmds rtpt rtps gte_moves\n");
   while (fgets(buf, sizeof buf, stdin)) {
      char *p = buf; while (*p == ' ') p++;
      char *e; uint32_t a = strtoul(p, &e, 16);
      if (e == p || *e != ':') continue;
      if (a == last && strstr(buf, "loops for")) continue;
      last = a;
      mn[0] = args[0] = 0;
      sscanf(e + 1, "%31s %127s", mn, args);
      // a call / return takes effect after its delay slot, i.e. on the instruction after the next one
      if (pend_call && --pend_call == 0) { if (sp < 256) stack[sp++] = cur->pc; cur = fn(a); cur->callscur++; }
      if (pend_ret && --pend_ret == 0) { cur = sp ? fn(stack[--sp]) : fn(0x1); }
      int idle = (a >= 0x801BBC28 && a <= 0x801BBC74) || (a >= 0x801B2468 && a <= 0x801B2484);
      if (!idle) { busy++; cur->cur++; }
      if (in(mn, gte_cmd)) { gtec++; if (!strcmp(mn, "rtpt")) rtpt++; if (!strcmp(mn, "rtps")) rtps++; }
      else if (in(mn, gte_mov)) gtem++;
      if (!strcmp(mn, "jal") || !strcmp(mn, "jalr")) pend_call = 2;
      else if (!strcmp(mn, "jr") && !strcmp(args, "ra")) pend_ret = 2;
      if (a == 0x801BBC78) {
         frame++;
         int h = busy >= heavy_thr;
         for (int i = 0; i < nused; i++) {
            fn_t *f = &T[used[i]];
            if (frame > skip) { f->all += f->cur; f->calls += f->callscur; if (h) { f->heavy += f->cur; f->callsh += f->callscur; } }
            f->cur = f->callscur = 0;
         }
         if (frame > skip) { printf("%ld %ld %ld %ld %ld %ld\n", frame, busy, gtec, rtpt, rtps, gtem); fflush(stdout); }
         busy = gtec = gtem = rtpt = rtps = 0;
      }
   }
   FILE *fo = fopen("funcs.txt", "w");
   for (int i = 0; i < nused; i++) {
      fn_t *f = &T[used[i]];
      if (f->all) fprintf(fo, "%08X %ld %ld %ld %ld\n", f->pc, f->all, f->heavy, f->calls, f->callsh);
   }
   fclose(fo);
   return 0;
}
