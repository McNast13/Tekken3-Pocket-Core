-- Linked-list GPU DMA (channel 2) through the core's dma.vhd, as Tekken 3 sends its display lists, with ROM DMAs on channel 5
-- in between. Freeze #5 (2026-11-17) left the GPU inside a 0x2F quad with its input FIFO empty while the game saw channel 2
-- finished; in MAME every 0x2F sits alone in a 9-word node. This checks dma.vhd's list walk on its own: random ordering
-- tables (empty entries plus nodes of 2-12 words, as Tekken 3 uses), main RAM answering with random accept and data delays
-- (in order, as sdram.sv does), a GPU that drains its FIFO at random rates and asks for the next node when it is empty
-- (GPUSTAT bit 28 = FIFO empty, gpuType1 = 0), and the CPU starting ROM DMAs between nodes. Every word of every node must
-- reach the GPU once and in order, and CHCR bit 24 must clear only after the last one.
-- Run: tests/romdma/run_dmalist.sh CORE_TREE ALTERA_SIM_LIB
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;

entity tb_t3_dmalist is
   generic (LISTS : natural := 200; TURBO_ON : std_logic := '1';
            DROP_EVERY : natural := 0);   -- test of the test: > 0 drops one RAM word in every DROP_EVERY requests
end entity;

architecture tb of tb_t3_dmalist is
   constant PROG : natural := 16#0400000#;
   constant BANK : natural := 16#0800000#;
   constant RAMW : natural := 65536;                     -- words of modelled main RAM (256 KB)
   signal clk, clk3x : std_logic := '0';
   signal clk3xIndex : std_logic := '0';
   signal clk1xToggle, clk1xToggle3x, clk1xToggle3x_1 : std_logic := '0';
   signal reset : std_logic := '1';
   signal done : boolean := false;
   -- DMA bus
   signal bus_addr : unsigned(6 downto 0) := (others => '0');
   signal bus_dataWrite, bus_dataRead : std_logic_vector(31 downto 0) := (others => '0');
   signal bus_read, bus_write : std_logic := '0';
   signal irqOut, dmaRequest, dmaStallCPU, dmaOn : std_logic;
   signal cpuPaused : std_logic := '0';
   signal fifo_adr : std_logic_vector(22 downto 0);
   signal fifo_data : std_logic_vector(31 downto 0);
   signal fifo_empty, fifo_read : std_logic := '0';
   -- main RAM reads (channel 1 of sdram.sv)
   signal ram_Adr : std_logic_vector(22 downto 0);
   signal ram_cnt : std_logic_vector(1 downto 0);
   signal ram_ena, dma_wr, dma_reqprocessed : std_logic := '0';
   signal dma_data : std_logic_vector(31 downto 0) := (others => '0');
   -- GPU
   signal gpu_dmaRequest, gpu_we : std_logic := '0';
   signal gpu_word : std_logic_vector(31 downto 0);
   -- ROM DMA
   signal romdma_start, romdma_pop, romdma_valid : std_logic;
   signal romdma_data : std_logic_vector(31 downto 0);
   signal offset : std_logic_vector(31 downto 0) := (others => '0');
   signal sd_req, sd_busy, sd_ready, grant : std_logic := '0';
   signal sd_addr : std_logic_vector(26 downto 0);
   signal sd_dout : std_logic_vector(31 downto 0) := (others => '0');

   type ram_t is array (0 to RAMW - 1) of std_logic_vector(31 downto 0);
   shared variable mem : ram_t := (others => (others => '0'));
   -- what the GPU must receive, and what it got
   type words_t is array (0 to 16383) of std_logic_vector(31 downto 0);
   shared variable expect : words_t;
   shared variable n_expect : natural := 0;
   signal got_n : natural := 0;
   signal got_bad : natural := 0;
   signal first_bad : integer := -1;
   signal gpu_level : natural := 0;
   signal list_id : natural := 0;
   signal clear_cnt : std_logic := '0';
begin
   clk   <= not clk after 15 ns when not done;
   clk3x <= not clk3x after 5 ns when not done;

   idma : entity work.dma
   port map (
      clk1x => clk, clk3x => clk3x, clk3xIndex => clk3xIndex, ce => '1', reset => reset,
      errorCHOP => open, errorDMACPU => open, errorDMAFIFO => open,
      TURBO => TURBO_ON, TURBO_CACHE => '0', ram8mb => '1', ignoreCDTiming => '1',
      canDMA => '1', cpuPaused => cpuPaused, dmaRequest => dmaRequest, dmaStallCPU => dmaStallCPU, dmaOn => dmaOn, irqOut => irqOut,
      ram_Adr => ram_Adr, ram_cnt => ram_cnt, ram_ena => ram_ena,
      dma_wr => dma_wr, dma_reqprocessed => dma_reqprocessed, dma_data => dma_data,
      ram_dmafifo_adr => fifo_adr, ram_dmafifo_data => fifo_data, ram_dmafifo_empty => fifo_empty, ram_dmafifo_read => fifo_read,
      dma_cache_Adr => open, dma_cache_data => open, dma_cache_write => open,
      gpu_dmaRequest => gpu_dmaRequest, DMA_GPU_waiting => open, DMA_GPU_writeEna => gpu_we, DMA_GPU_readEna => open,
      DMA_GPU_write => gpu_word, DMA_GPU_read => (others => '0'),
      mdec_dmaWriteRequest => '0', mdec_dmaReadRequest => '0', DMA_MDEC_writeEna => open, DMA_MDEC_readEna => open,
      DMA_MDEC_write => open, DMA_MDEC_read => (others => '0'),
      cd_memctrl => (others => '0'), com0_delay => (others => '0'), DMA_CD_readEna => open, DMA_CD_read => (others => '0'),
      spu_timing_on => '0', spu_timing_value => (others => '0'), spu_dmaRequest => '0',
      DMA_SPU_writeEna => open, DMA_SPU_readEna => open, DMA_SPU_write => open, DMA_SPU_read => (others => '0'),
      romdma_start => romdma_start, romdma_pop => romdma_pop, romdma_data => romdma_data, romdma_valid => romdma_valid,
      bus_addr => bus_addr, bus_dataWrite => bus_dataWrite, bus_read => bus_read, bus_write => bus_write,
      bus_dataRead => bus_dataRead,
      loading_savestate => '0', SS_reset => '0', SS_DataWrite => (others => '0'), SS_Adr => (others => '0'),
      SS_wren => '0', SS_rden => '0', SS_DataRead => open, SS_idle => open);

   ifetch : entity work.s12_romdma
   port map (clk => clk, reset => reset, start => romdma_start, offset => offset, pop => romdma_pop, data => romdma_data,
             valid => romdma_valid, sd_grant_ok => grant, sd_req => sd_req, sd_busy => sd_busy, sd_addr => sd_addr,
             sd_ready => sd_ready, sd_dout => sd_dout);

   -- SDRAM channel 3 for the ROM DMA (as tb_s12_dma)
   sdram3 : process
      variable s1, s2 : positive := 5;
      variable r : real;
      variable lat : natural;
   begin
      wait until rising_edge(clk);
      sd_ready <= '0';
      if sd_req = '1' then
         uniform(s1, s2, r); lat := 2 + integer(trunc(r * 8.0));
         for i in 1 to lat loop wait until rising_edge(clk); end loop;
         sd_dout <= x"5EED" & sd_addr(17 downto 2);
         sd_ready <= '1';
         wait until rising_edge(clk);
         sd_ready <= '0';
      end if;
   end process;
   grant <= '1';

   -- dma.vhd's RAM write FIFO (ROM DMA data): drained and dropped
   drain : process
   begin
      wait until rising_edge(clk3x);
      fifo_read <= '0';
      if fifo_read = '1' then wait until rising_edge(clk3x); end if;
      if fifo_empty = '0' then fifo_read <= '1'; end if;
   end process;

   -- main RAM reads: each ram_ena pulse is one request of ram_cnt + 1 words; requests are accepted in order (one
   -- dma_reqprocessed pulse each, 1-6 clocks apart) and their words come back in order, back to back, 2-9 clocks later
   ram1 : process
      type q_t is array (0 to 15) of natural;
      variable qa, qn : q_t;                               -- requested: word address, word count
      variable qh, qt : natural := 0;
      variable da, dn, dt : q_t;                           -- accepted, waiting for delivery: address, count, due time
      variable dh, dtl : natural := 0;
      variable acc_wait : natural := 0;
      variable now_c : natural := 0;
      variable cur_a, cur_n : natural := 0;
      variable s1, s2 : positive := 17;
      variable r : real;
      variable nreq : natural := 0;
   begin
      wait until rising_edge(clk);
      now_c := now_c + 1;
      dma_reqprocessed <= '0';
      dma_wr <= '0';
      if ram_ena = '1' then
         qa(qt) := to_integer(unsigned(ram_Adr(17 downto 2))); qn(qt) := to_integer(unsigned(ram_cnt)) + 1;
         qt := (qt + 1) mod 16;
         assert qt /= qh report "RAM request queue overflow" severity failure;
      end if;
      if acc_wait > 0 then acc_wait := acc_wait - 1;
      elsif qh /= qt then
         dma_reqprocessed <= '1';
         uniform(s1, s2, r);
         da(dtl) := qa(qh); dn(dtl) := qn(qh); dt(dtl) := now_c + 2 + integer(trunc(r * 8.0));
         dtl := (dtl + 1) mod 16;
         qh := (qh + 1) mod 16;
         uniform(s1, s2, r); acc_wait := integer(trunc(r * 6.0));
      end if;
      if cur_n > 0 then
         dma_wr <= '1'; dma_data <= mem(cur_a mod RAMW); cur_a := cur_a + 1; cur_n := cur_n - 1;
      elsif dh /= dtl and dt(dh) <= now_c then
         cur_a := da(dh); cur_n := dn(dh); dh := (dh + 1) mod 16;
         nreq := nreq + 1;
         if DROP_EVERY > 0 and nreq mod DROP_EVERY = 0 and cur_n > 1 then cur_n := cur_n - 1; end if;
         dma_wr <= '1'; dma_data <= mem(cur_a mod RAMW); cur_a := cur_a + 1; cur_n := cur_n - 1;
      end if;
   end process;

   -- the GPU: records each word, drains its FIFO at a random rate, asks for DMA (GPUSTAT bit 28) only when it is empty
   gpu : process
      variable s1, s2 : positive := 23;
      variable r : real;
      variable lvl : natural := 0;
   begin
      wait until rising_edge(clk);
      if clear_cnt = '1' then got_n <= 0; got_bad <= 0; first_bad <= -1;
      elsif gpu_we = '1' then
         if got_n < n_expect and gpu_word = expect(got_n) then null;
         else
            if first_bad < 0 then first_bad <= got_n; end if;
            got_bad <= got_bad + 1;
         end if;
         got_n <= got_n + 1;
      end if;
      if gpu_we = '1' then lvl := lvl + 1; end if;
      uniform(s1, s2, r);
      if lvl > 0 and r < 0.3 then lvl := lvl - 1; end if;
      gpu_level <= lvl;
      if lvl = 0 then gpu_dmaRequest <= '1'; else gpu_dmaRequest <= '0'; end if;
   end process;

   stim : process
      variable errors : natural := 0;
      variable s1, s2 : positive := 31;
      variable r : real;
      variable chcr : std_logic_vector(31 downto 0);
      variable ot_base, heap, ot_n, e, cnt, a, nxt, head, t : natural;
      variable ot : words_t;                               -- ordering-table word addresses (by entry)
      type cnt_t is array (0 to 9) of natural;
      constant SIZES : cnt_t := (2, 3, 4, 5, 6, 7, 9, 9, 9, 12);
      variable romdmas : natural := 0;

      procedure wr(a : natural; d : std_logic_vector(31 downto 0)) is
      begin
         loop                                              -- the CPU only reaches the bus while the DMA has it free
            wait until rising_edge(clk);
            exit when cpuPaused = '0' and dmaRequest = '0';
         end loop;
         bus_addr <= to_unsigned(a, 7); bus_dataWrite <= d; bus_write <= '1';
         wait until rising_edge(clk);
         bus_write <= '0';
      end procedure;

      procedure rd(a : natural; d : out std_logic_vector(31 downto 0)) is
      begin
         loop
            wait until rising_edge(clk);
            exit when cpuPaused = '0' and dmaRequest = '0';
         end loop;
         bus_addr <= to_unsigned(a, 7); bus_read <= '1';
         wait until rising_edge(clk);
         bus_read <= '0';
         wait until rising_edge(clk);
         d := bus_dataRead;
      end procedure;

      function rnd(x : real; n : natural) return natural is
      begin
         return integer(trunc(x * real(n)));
      end function;
   begin
      reset <= '1';
      for i in 1 to 4 loop wait until rising_edge(clk); end loop;
      reset <= '0';
      wr(16#70#, x"33B33B33");                             -- DPCR: channels 2 and 5 enabled (plus the game's others)
      wr(16#74#, x"00A00000");                             -- DICR: master enable + channel 5 IRQ
      for l in 1 to LISTS loop
         list_id <= l;
         -- build an ordering table the way libgpu does (ClearOTagR: entry k -> entry k - 1, entry 0 -> terminator)
         -- and add primitives at random depths (AddPrim: prim -> what the entry pointed at, entry -> prim)
         uniform(s1, s2, r); ot_n := 8 + rnd(r, 120);
         uniform(s1, s2, r); ot_base := 16#1000# + 4 * rnd(r, 64);           -- word address
         for k in 0 to ot_n - 1 loop
            if k = 0 then mem(ot_base) := x"00FFFFFF";
            else mem(ot_base + k) := x"00" & std_logic_vector(to_unsigned(4 * (ot_base + k - 1), 24)); end if;
            ot(k) := std_logic_vector(to_unsigned(ot_base + k, 32));
         end loop;
         heap := 16#4000# + rnd(r, 1000);
         uniform(s1, s2, r);
         for p in 0 to 4 + rnd(r, 200) loop
            uniform(s1, s2, r); e := rnd(r, ot_n);
            uniform(s1, s2, r); cnt := SIZES(rnd(r, 10));
            a := heap; heap := heap + cnt + 1;
            mem(a) := std_logic_vector(to_unsigned(cnt, 8)) & mem(ot_base + e)(23 downto 0);
            for w in 1 to cnt loop                         -- word = list, prim, word index (unique per list)
               mem(a + w) := std_logic_vector(to_unsigned(l mod 256, 8) & to_unsigned(p, 12) & to_unsigned(w, 12));
            end loop;
            mem(ot_base + e) := x"00" & std_logic_vector(to_unsigned(4 * a, 24));
         end loop;
         -- what the GPU must receive: walk from the last entry (DrawOTag starts at the far end)
         n_expect := 0;
         head := ot_base + ot_n - 1;
         a := head;
         t := 0;
         loop
            cnt := to_integer(unsigned(mem(a)(31 downto 24)));
            for w in 1 to cnt loop expect(n_expect) := mem(a + w); n_expect := n_expect + 1; end loop;
            exit when mem(a)(23) = '1';
            a := to_integer(unsigned(mem(a)(17 downto 2)));
            t := t + 1;
            assert t < 20000 report "list loop in the test's own list" severity failure;
         end loop;
         clear_cnt <= '1';
         wait until rising_edge(clk);
         clear_cnt <= '0';
         -- DrawOTag: MADR = the far end of the table, BCR 0, CHCR 0x01000401 (linked list, RAM -> GPU, start)
         wr(16#20#, x"00" & std_logic_vector(to_unsigned(4 * head, 24)));
         wr(16#24#, x"00000000");
         wr(16#28#, x"01000401");
         -- while the list runs, the CPU starts ROM DMAs now and then (between nodes, when it has the bus)
         for c in 1 to 200000 loop
            rd(16#28#, chcr);
            exit when chcr(24) = '0';
            uniform(s1, s2, r);
            if r < 0.02 then
               romdmas := romdmas + 1;
               offset <= x"00C9" & std_logic_vector(to_unsigned((4 * romdmas) mod 65536, 16));
               wr(16#50#, x"80" & std_logic_vector(to_unsigned(16#200000# + 64 * (romdmas mod 64), 24)));
               uniform(s1, s2, r);
               wr(16#54#, std_logic_vector(to_unsigned(1 + rnd(r, 24), 32)));
               wr(16#58#, x"01000000");
            end if;
         end loop;
         if chcr(24) /= '0' then report "list " & integer'image(l) & ": CHCR busy never cleared" severity error; errors := errors + 1; end if;
         for c in 1 to 200 loop wait until rising_edge(clk); end loop;   -- late words would show up here
         if got_n /= n_expect or got_bad /= 0 then
            report "list " & integer'image(l) & ": GPU got " & integer'image(got_n) & " words, expected " &
                   integer'image(n_expect) & ", " & integer'image(got_bad) & " wrong, first wrong at " &
                   integer'image(first_bad) severity error;
            errors := errors + 1;
         end if;
         -- let any ROM DMA finish and acknowledge it, as the game's IRQ handler would
         for c in 1 to 5000 loop exit when dmaOn = '0' and dmaRequest = '0'; wait until rising_edge(clk); end loop;
         wr(16#74#, x"20A00000");
         exit when errors > 5;
      end loop;
      report "tb_t3_dmalist: " & integer'image(LISTS) & " lists, " & integer'image(romdmas) & " ROM DMAs, " &
             integer'image(errors) & " errors" severity note;
      assert errors = 0 report "FAILED" severity failure;
      done <= true;
      wait;
   end process;

   -- the CPU/DMA hand-over as psx_top.vhd does it
   process (clk)
   begin
      if rising_edge(clk) then
         if reset = '1' then cpuPaused <= '0';
         elsif (cpuPaused = '1' and dmaOn = '1') or dmaRequest = '1' then cpuPaused <= '1';
         elsif dmaOn = '0' then cpuPaused <= '0';
         end if;
      end if;
   end process;

   process (clk) begin if rising_edge(clk) then clk1xToggle <= not clk1xToggle; end if; end process;
   process (clk3x)
   begin
      if rising_edge(clk3x) then
         clk1xToggle3x   <= clk1xToggle;
         clk1xToggle3x_1 <= clk1xToggle3x;
         clk3xIndex      <= '0';
         if (clk1xToggle3x_1 = clk1xToggle) then clk3xIndex <= '1'; end if;
      end if;
   end process;
end architecture;
