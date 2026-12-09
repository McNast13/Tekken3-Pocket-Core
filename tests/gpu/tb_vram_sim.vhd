-- Self-test of vram_sim.sv (the PSRAM controller + chip model): posted writes with byte enables, burst reads back,
-- and the clocks each takes. tests/gpu/run_vram_sim.sh runs it.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity tb_vram_sim is
end entity;

architecture sim of tb_vram_sim is
   component vram_sim is
      generic (PRELOAD : integer := 0);
      port (
         clk2x          : in  std_logic;
         reset          : in  std_logic;
         ddr_busy       : out std_logic;
         ddr_burstcnt   : in  std_logic_vector(7 downto 0);
         ddr_addr       : in  std_logic_vector(24 downto 0);
         ddr_dout       : out std_logic_vector(63 downto 0);
         ddr_dout_ready : out std_logic;
         ddr_rd         : in  std_logic;
         ddr_din        : in  std_logic_vector(63 downto 0);
         ddr_be         : in  std_logic_vector(7 downto 0);
         ddr_we         : in  std_logic;
         dump           : in  std_logic_vector(7 downto 0);
         n_wr_seg       : out std_logic_vector(31 downto 0);
         n_wr_word      : out std_logic_vector(31 downto 0);
         n_rd_seg       : out std_logic_vector(31 downto 0);
         n_busy_clk     : out std_logic_vector(31 downto 0)
      );
   end component;
   signal clk2x : std_logic := '1';
   signal reset : std_logic := '1';
   signal busy, rdy, rd, we : std_logic := '0';
   signal burst : std_logic_vector(7 downto 0) := x"01";
   signal addr  : std_logic_vector(24 downto 0) := (others => '0');
   signal dout, din : std_logic_vector(63 downto 0) := (others => '0');
   signal be    : std_logic_vector(7 downto 0) := x"FF";
   signal n_wr_seg, n_wr_word, n_rd_seg, n_busy : std_logic_vector(31 downto 0);
   signal done  : boolean := false;
   function pat(i : integer) return std_logic_vector is
   begin
      return std_logic_vector(to_unsigned(16#1111# * (i mod 15 + 1), 16)) & std_logic_vector(to_unsigned(i, 16)) &
             std_logic_vector(to_unsigned(16#A000# + i, 16)) & std_logic_vector(to_unsigned(16#5000# + 3 * i, 16));
   end function;
begin
   clk2x <= not clk2x after 7380 ps when not done;

   ivram : vram_sim
      port map (clk2x, reset, busy, burst, addr, dout, rdy, rd, din, be, we, x"00", n_wr_seg, n_wr_word, n_rd_seg, n_busy);

   stim : process
      variable t0 : integer;
      variable fails : integer := 0;
      variable got, p0 : std_logic_vector(63 downto 0);
      -- the controller takes a request at a clk edge where busy was low before the edge
      procedure take is
      begin
         loop
            wait until falling_edge(clk2x);
            if busy = '0' then wait until rising_edge(clk2x); exit; end if;
         end loop;
      end procedure;
      -- GPU style: hold the request until a clock where busy is low
      procedure write(a : integer; d : std_logic_vector(63 downto 0); e : std_logic_vector(7 downto 0)) is
      begin
         addr <= std_logic_vector(to_unsigned(a, 25)); din <= d; be <= e; we <= '1'; burst <= x"01";
         take;
         we <= '0';
      end procedure;
      procedure read(a : integer; n : integer; first : integer) is
         variable k, clk : integer := 0;
      begin
         addr <= std_logic_vector(to_unsigned(a, 25)); burst <= std_logic_vector(to_unsigned(n, 8)); rd <= '1';
         take;
         rd <= '0';
         while k < n loop
            wait until rising_edge(clk2x); clk := clk + 1;
            if rdy = '1' then
               if k = 0 then report "read: first word after " & integer'image(clk) & " clk"; end if;
               if dout /= pat(first + k) then
                  report "FAIL word " & integer'image(k) & " got " & to_hstring(dout) & " want " & to_hstring(pat(first + k)) severity error;
                  fails := fails + 1;
               end if;
               k := k + 1;
            end if;
         end loop;
         report "read: " & integer'image(n) & " words in " & integer'image(clk) & " clk";
      end procedure;
      variable c : integer;
   begin
      for i in 1 to 10 loop wait until rising_edge(clk2x); end loop;
      reset <= '0';
      loop wait until rising_edge(clk2x); exit when busy = '0'; end loop;
      -- 16 consecutive words as fast as the controller takes them (burst continuation)
      c := 0;
      for i in 0 to 15 loop write(16#100# + i, pat(i), x"FF"); end loop;
      -- 4 scattered words (one segment each)
      for i in 0 to 3 loop write(16#2000# + 64 * i, pat(100 + i), x"FF"); end loop;
      -- partial write: only the low pixel of word 0x100 changes
      write(16#100#, x"FFFFFFFFFFFFBEEF", x"03");
      for i in 1 to 30 loop wait until rising_edge(clk2x); end loop;
      report "writes: segments " & integer'image(to_integer(unsigned(n_wr_seg))) & " words " & integer'image(to_integer(unsigned(n_wr_word)));
      if to_integer(unsigned(n_wr_word)) /= 21 then report "FAIL word count" severity error; fails := fails + 1; end if;
      read(16#101#, 15, 1);
      read(16#2000# + 64, 1, 101);
      -- the partial write
      addr <= std_logic_vector(to_unsigned(16#100#, 25)); burst <= x"01"; rd <= '1';
      take;
      rd <= '0';
      loop wait until rising_edge(clk2x); exit when rdy = '1'; end loop;
      p0 := pat(0);
      got := p0(63 downto 16) & x"BEEF";
      if dout /= got then report "FAIL byte enables: " & to_hstring(dout) & " want " & to_hstring(got) severity error; fails := fails + 1; end if;
      report "tb_vram_sim: " & integer'image(fails) & " failures";
      done <= true;
      wait;
   end process;

   -- clocks per write: time 16 sequential writes
   timing : process
      variable t : time;
   begin
      wait until we = '1';
      t := now;
      wait until n_wr_word = std_logic_vector(to_unsigned(16, 32));
      report "16 sequential writes done in " & integer'image((now - t) / 14760 ps) & " clk";
      wait;
   end process;
end architecture;
