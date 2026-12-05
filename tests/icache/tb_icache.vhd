-- Instruction-cache test on the real cpu.vhd (tests/icache/run_tb.sh). The memory side copies memorymux + psx_sdram_ctrl
-- for instruction fetches: a cacheable fetch is a line fill that writes the cache RAM on clk3x from the missing word to the
-- end of the line (one word every 2 clk3x after a latency), reports mem_done with the critical word once the SECOND word
-- is written (or the first, when it is the line's last), and the remaining words follow while the CPU runs on (as on the
-- Pocket). Uncached fetches and data reads answer after a few clocks; writes go straight to memory (memorymux's FIFO keeps
-- their order). The program (gen_prog.py) stores its results at 0x80000100 + 4n; they are compared with EXPECTED.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;
use work.pexport.all;

entity tb_icache is
   generic (PROG : string := "prog.hex"; EXPECTED : string := "expected.txt"; LAT3 : integer := 12);
end entity;

architecture sim of tb_icache is
   signal clk1x, clk2x, clk3x : std_logic := '1';
   signal reset               : std_logic := '1';
   signal mem_request, mem_rnw, mem_isData, mem_isCache : std_logic;
   signal mem_oldtagvalids    : std_logic_vector(3 downto 0);
   signal mem_addressInstr, mem_addressData : unsigned(31 downto 0);
   signal mem_reqsize         : unsigned(1 downto 0);
   signal mem_writeMask       : std_logic_vector(3 downto 0);
   signal mem_dataWrite       : std_logic_vector(31 downto 0);
   signal mem_dataRead        : std_logic_vector(31 downto 0) := (others => '0');
   signal mem_done            : std_logic := '0';
   signal mem_tagvalids       : std_logic_vector(3 downto 0) := (others => '0');
   signal cache_wr            : std_logic_vector(3 downto 0) := (others => '0');
   signal cache_data          : std_logic_vector(31 downto 0) := (others => '0');
   signal cache_addr          : std_logic_vector(9 downto 0) := (others => '0');
   signal finished            : boolean := false;

   type ram_t is array(0 to 2**20 - 1) of std_logic_vector(31 downto 0);
   type rom_t is array(0 to 255) of std_logic_vector(31 downto 0);
begin
   clk3x <= not clk3x after 5 ns when not finished;
   process begin   -- clk1x / clk2x rise together with every 3rd / alternate... (aligned to clk3x edges)
      while not finished loop
         clk1x <= '1'; clk2x <= '1'; wait for 7.5 ns; clk2x <= '0'; wait for 7.5 ns;
         clk1x <= '0'; clk2x <= '1'; wait for 7.5 ns; clk2x <= '0'; wait for 7.5 ns;
      end loop;
      wait;
   end process;

   icpu : entity work.cpu
   port map (
      clk1x => clk1x, clk2x => clk2x, clk3x => clk3x, ce => '1', reset => reset,
      TURBO => '0', TURBO_CACHE => '0', TURBO_CACHE50 => '0',
      irqRequest => '0', dmaStallCPU => '0', cpuPaused => '0',
      error => open, error2 => open,
      mem_request => mem_request, mem_rnw => mem_rnw, mem_isData => mem_isData, mem_isCache => mem_isCache,
      mem_oldtagvalids => mem_oldtagvalids, mem_addressInstr => mem_addressInstr, mem_addressData => mem_addressData,
      mem_reqsize => mem_reqsize, mem_writeMask => mem_writeMask, mem_dataWrite => mem_dataWrite,
      mem_dataRead => mem_dataRead, mem_done => mem_done, mem_fifofull => '0', mem_tagvalids => mem_tagvalids,
      cache_wr => cache_wr, cache_data => cache_data, cache_addr => cache_addr(cache_addr'range),
      stallNext => open,
      dma_cache_Adr => (others => '0'), dma_cache_data => (others => '0'), dma_cache_write => '0',
      ram_done => '0', ram_rnw => '0', ram_dataRead => (others => '0'),
      gte_busy => '0', gte_readEna => open, gte_readAddr => open, gte_readData => (others => '0'),
      gte_writeAddr => open, gte_writeData => open, gte_writeEna => open, gte_cmdData => open, gte_cmdEna => open,
      SS_reset => '0', SS_DataWrite => (others => '0'), SS_Adr => (others => '0'), SS_wren_CPU => '0', SS_wren_SCP => '0',
      SS_rden_CPU => '0', SS_rden_SCP => '0', SS_DataRead_CPU => open, SS_DataRead_SCP => open, SS_idle => open,
      cpu_done => open, cpu_export => open, debug_firstGTE => '0'
   );

   -- memory, on clk3x; ph = 0 on the clk3x edges that are also clk1x rising edges
   process
      variable ram   : ram_t := (others => (others => '0'));
      variable rom   : rom_t := (others => (others => '0'));
      file f         : text;
      variable l     : line;
      variable a, d  : std_logic_vector(31 downto 0);
      variable ph    : integer := 0;
      -- pending request
      variable busy  : boolean := false;
      variable isfill: boolean := false;
      variable cnt   : integer := 0;          -- clk3x since the request
      variable addr  : unsigned(31 downto 0);
      variable first : integer;
      variable donepend : boolean := false;
      variable tail  : boolean := false;
      variable tcnt, tfirst, tnext : integer := 0;
      variable taddr, qaddr : unsigned(31 downto 0);
      variable qfill : boolean := false;
      variable qfirst : integer := 0;
      variable doneval  : std_logic_vector(31 downto 0);
      variable nres  : integer := 0;
      variable fills, fills_t1 : integer := 0;
      variable t1_done : boolean := false;
      type res_t is array(0 to 63) of std_logic_vector(31 downto 0);
      variable res   : res_t;
      variable errors : integer := 0;
      variable ex    : std_logic_vector(31 downto 0);
      variable cycles : integer := 0;

      impure function rd(ad : unsigned(31 downto 0)) return std_logic_vector is
         variable p : unsigned(28 downto 0) := ad(28 downto 0);
      begin
         if p < x"800000" then return ram(to_integer(p(21 downto 2)));
         elsif p >= x"1FC00000" and p < x"1FC00400" then return rom(to_integer(p(9 downto 2)));
         else return x"00000000"; end if;
      end function;
   begin
      file_open(f, PROG, read_mode);
      while not endfile(f) loop
         readline(f, l); hread(l, a); hread(l, d);
         if unsigned(a) < x"800000" then ram(to_integer(unsigned(a(21 downto 2)))) := d;
         else rom(to_integer(unsigned(a(9 downto 2)))) := d; end if;
      end loop;
      file_close(f);
      for k in 1 to 30 loop wait until rising_edge(clk3x); end loop;
      wait until rising_edge(clk1x);
      reset <= '0';
      ph := 0;
      loop
         wait until rising_edge(clk3x);
         ph := (ph + 1) mod 3;
         cache_wr <= "0000";
         if ph = 0 then
            cycles := cycles + 1;
            mem_done <= '0';
            if donepend then mem_done <= '1'; mem_dataRead <= doneval; donepend := false; end if;
            -- new request (sampled at the clk1x edge: the CPU's outputs from the cycle that just ended)
            if mem_request = '1' and not busy then
               if mem_isData = '1' and mem_rnw = '0' then
                  addr := mem_addressData;
                  if addr(28 downto 0) < x"800000" then
                     d := ram(to_integer(addr(21 downto 2)));
                     for b in 0 to 3 loop
                        if mem_writeMask(b) = '1' then d(8*b+7 downto 8*b) := mem_dataWrite(8*b+7 downto 8*b); end if;
                     end loop;
                     ram(to_integer(addr(21 downto 2))) := d;
                     if addr(28 downto 0) >= x"100" and addr(28 downto 0) < x"200" then
                        res(nres) := d; nres := nres + 1;
                        if not t1_done then fills_t1 := fills; t1_done := true; end if;
                        if d = x"00C0FFEE" then exit; end if;
                     end if;
                  end if;
               else
                  busy := true; cnt := 0;
                  if mem_isData = '1' then addr := mem_addressData; isfill := false;
                  else addr := mem_addressInstr; isfill := mem_isCache = '1'; end if;
                  first := to_integer(addr(3 downto 2));
                  if isfill then
                     fills := fills + 1;
                     if tail then qfill := true; qaddr := addr; qfirst := first;   -- previous line still writing
                     else tail := true; tcnt := 0; taddr := addr; tfirst := first; tnext := first; end if;
                     case first is
                        when 0 => mem_tagvalids <= "1111"; when 1 => mem_tagvalids <= "1110";
                        when 2 => mem_tagvalids <= "1100"; when others => mem_tagvalids <= "1000";
                     end case;
                  end if;
               end if;
            end if;
         end if;
         -- line fill: words from the critical one to the end of the line, one every 2 clk3x after LAT3; mem_done once the
         -- second word is in (or the first, when it is the line's last); the rest keep coming after mem_done (tail), and the
         -- next request is accepted meanwhile, as memorymux does
         if tail then
            tcnt := tcnt + 1;
            if tcnt >= LAT3 and (tcnt - LAT3) mod 2 = 0 and tnext <= 3 then
               cache_wr <= (others => '0'); cache_wr(tnext) <= '1';
               cache_data <= rd(taddr(31 downto 4) & to_unsigned(tnext, 2) & "00");
               cache_addr <= std_logic_vector(taddr(13 downto 4));
               if tnext = tfirst + 1 or (tfirst = 3 and tnext = 3) then donepend := true; doneval := rd(taddr); busy := false; end if;
               tnext := tnext + 1;
            end if;
            if tnext > 3 then
               tail := false;
               if qfill then qfill := false; tail := true; tcnt := 0; taddr := qaddr; tfirst := qfirst; tnext := qfirst; end if;
            end if;
         end if;
         if busy and not isfill then
            cnt := cnt + 1;
            if cnt = 9 then donepend := true; doneval := rd(addr); busy := false; end if;
         end if;
         if cycles > 200000 then report "TIMEOUT (CPU stuck?) results so far: " & integer'image(nres) severity error; exit; end if;
      end loop;
      -- compare
      file_open(f, EXPECTED, read_mode);
      for k in 0 to nres - 1 loop
         if endfile(f) then report "extra result " & integer'image(k) severity error; errors := errors + 1; exit; end if;
         readline(f, l); hread(l, ex);
         if res(k) /= ex then
            report "result " & integer'image(k) & " got " & to_hstring(res(k)) & " want " & to_hstring(ex) severity error;
            errors := errors + 1;
         end if;
      end loop;
      if not endfile(f) then report "missing results (got " & integer'image(nres) & ")" severity error; errors := errors + 1; end if;
      file_close(f);
      report "results " & integer'image(nres) & ", errors " & integer'image(errors) & ", line fills " & integer'image(fills) &
             " (" & integer'image(fills_t1) & " up to the T1 result), clk1x " & integer'image(cycles);
      if errors = 0 then report "PASS"; else report "FAIL" severity error; end if;
      finished <= true;
      wait;
   end process;
end architecture;
