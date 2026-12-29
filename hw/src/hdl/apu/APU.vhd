library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;
use work.apu_opcode_pkg.all;
use work.apu_internal_pkg.all;

entity APU is
    Generic (
        ARAM_WORD_SIZE    : integer := 32;    -- word size of aram and iram
        ARAM_ADDR_SIZE    : integer := 16;    -- width of the resolved (post param-lookup) buffer fields inside AudioCU
        INSTR_ADDR_SIZE   : integer := 11;    -- size needed to address a instruction RAM location
        UPARAM_SIZE       : integer := 9;     -- size of a uniform param address
        INSTR_SIZE        : integer := 128;   -- currently the max is 4*ARAM_WORD_SIZE
        COUNTER_SIZE      : integer := 16
    );
    Port (
        clk, rst : in std_logic;

        -- ADAU
        AC_ADR0  : out   std_logic;
        AC_ADR1  : out   std_logic;
        AC_GPIO0 : out   std_logic;
        AC_GPIO1 : in    std_logic;
        AC_GPIO2 : in    std_logic;
        AC_GPIO3 : in    std_logic;
        AC_MCLK  : out   std_logic;
        AC_SCK   : out   std_logic;
        AC_SDA   : inout std_logic;

        -- instr_bram port A: CPU/AXI side (axi_bram_ctrl connects here)
        we, en   : in  std_logic;
        addr     : in  std_logic_vector(INSTR_ADDR_SIZE-1 downto 0);
        data_in  : in  std_logic_vector(ARAM_WORD_SIZE-1 downto 0);
        data_out : out std_logic_vector(ARAM_WORD_SIZE-1 downto 0);

        -- interrupt to the PS7 (IRQ_F2P): high while a new grain is ready
        irq      : out std_logic
    );
end APU;

architecture Behavioral of APU is

    -- The block design sees irq as a rising-edge interrupt, and the device
    -- tree generated from the .xsa gets the same trigger type.
    attribute X_INTERFACE_INFO : string;
    attribute X_INTERFACE_PARAMETER : string;
    attribute X_INTERFACE_INFO of irq : signal is "xilinx.com:signal:interrupt:1.0 irq INTERRUPT";
    attribute X_INTERFACE_PARAMETER of irq : signal is "XIL_INTERFACENAME irq, SENSITIVITY EDGE_RISING";

    -- Address width of the aram_bram IP (Write_Depth_A = 24576 -> 15 bits).
    -- A-ram addresses are ARAM_ADDR_SIZE wide; only the low bits reach the IP.
    constant ARAM_BRAM_ADDR_W : integer := 15;

    -- AudioCU <-> aram_mux
    signal unit_select_sig : apu_unit_t;

    -- AudioCU <-> instr_bram port B (fully internal)
    signal iwe_sig, ien_sig     : std_logic;
    signal iaddr_sig            : std_logic_vector(INSTR_ADDR_SIZE-1 downto 0);
    signal idata_in_sig         : std_logic_vector(ARAM_WORD_SIZE-1 downto 0);
    signal idata_out_sig        : std_logic_vector(ARAM_WORD_SIZE-1 downto 0);

    -- AudioCU <-> audioIO (CU control side)
    signal aio_new_grain_sig, aio_in_end_sig, aio_out_end_sig : std_logic;
    signal aio_in_en_sig, aio_in_lr_sig   : std_logic;
    signal aio_in_bs_sig, aio_in_bl_sig, aio_in_os_sig, aio_in_ol_sig : std_logic_vector(ARAM_ADDR_SIZE-1 downto 0);
    signal aio_out_en_sig, aio_out_lr_sig : std_logic;
    signal aio_out_bs_sig, aio_out_bl_sig, aio_out_os_sig, aio_out_ol_sig : std_logic_vector(ARAM_ADDR_SIZE-1 downto 0);
    signal grain_ready_l_sig, grain_ready_r_sig : std_logic;

    -- AudioCU <-> vpu (CU control side)
    signal vec_end_sig, vec_en_sig : std_logic;
    signal vec_op_sig     : vec_op_t;
    signal vec_scalar_sig : std_logic_vector(15 downto 0);
    signal vec_bsr1_sig, vec_blr1_sig, vec_osr1_sig, vec_olr1_sig : std_logic_vector(ARAM_ADDR_SIZE-1 downto 0);
    signal vec_bsr2_sig, vec_blr2_sig, vec_osr2_sig, vec_olr2_sig : std_logic_vector(ARAM_ADDR_SIZE-1 downto 0);
    signal vec_bsw_sig, vec_blw_sig, vec_osw_sig, vec_olw_sig : std_logic_vector(ARAM_ADDR_SIZE-1 downto 0);

    -- audioIO <-> aram_mux (audio in unit's raw a-ram bus)
    signal ain_bram0_port0_addr_sig, ain_bram1_port0_addr_sig, ain_bram2_port0_addr_sig, ain_bram3_port0_addr_sig : std_logic_vector(ARAM_ADDR_SIZE-1 downto 0);
    signal ain_bram0_port1_addr_sig, ain_bram1_port1_addr_sig, ain_bram2_port1_addr_sig, ain_bram3_port1_addr_sig : std_logic_vector(ARAM_ADDR_SIZE-1 downto 0);
    signal ain_bram0_port0_we_sig, ain_bram1_port0_we_sig, ain_bram2_port0_we_sig, ain_bram3_port0_we_sig : std_logic;
    signal ain_bram0_port1_we_sig, ain_bram1_port1_we_sig, ain_bram2_port1_we_sig, ain_bram3_port1_we_sig : std_logic;
    signal ain_bram0_port0_en_sig, ain_bram1_port0_en_sig, ain_bram2_port0_en_sig, ain_bram3_port0_en_sig : std_logic;
    signal ain_bram0_port1_en_sig, ain_bram1_port1_en_sig, ain_bram2_port1_en_sig, ain_bram3_port1_en_sig : std_logic;
    signal ain_bram0_port0_data_in_sig, ain_bram1_port0_data_in_sig, ain_bram2_port0_data_in_sig, ain_bram3_port0_data_in_sig : std_logic_vector(31 downto 0);
    signal ain_bram0_port1_data_in_sig, ain_bram1_port1_data_in_sig, ain_bram2_port1_data_in_sig, ain_bram3_port1_data_in_sig : std_logic_vector(31 downto 0);
    signal ain_bram0_port0_data_out_sig, ain_bram1_port0_data_out_sig, ain_bram2_port0_data_out_sig, ain_bram3_port0_data_out_sig : std_logic_vector(31 downto 0);
    signal ain_bram0_port1_data_out_sig, ain_bram1_port1_data_out_sig, ain_bram2_port1_data_out_sig, ain_bram3_port1_data_out_sig : std_logic_vector(31 downto 0);

    -- audioIO <-> aram_mux (audio out unit's raw a-ram bus)
    signal aout_bram0_port0_addr_sig, aout_bram1_port0_addr_sig, aout_bram2_port0_addr_sig, aout_bram3_port0_addr_sig : std_logic_vector(ARAM_ADDR_SIZE-1 downto 0);
    signal aout_bram0_port1_addr_sig, aout_bram1_port1_addr_sig, aout_bram2_port1_addr_sig, aout_bram3_port1_addr_sig : std_logic_vector(ARAM_ADDR_SIZE-1 downto 0);
    signal aout_bram0_port0_we_sig, aout_bram1_port0_we_sig, aout_bram2_port0_we_sig, aout_bram3_port0_we_sig : std_logic;
    signal aout_bram0_port1_we_sig, aout_bram1_port1_we_sig, aout_bram2_port1_we_sig, aout_bram3_port1_we_sig : std_logic;
    signal aout_bram0_port0_en_sig, aout_bram1_port0_en_sig, aout_bram2_port0_en_sig, aout_bram3_port0_en_sig : std_logic;
    signal aout_bram0_port1_en_sig, aout_bram1_port1_en_sig, aout_bram2_port1_en_sig, aout_bram3_port1_en_sig : std_logic;
    signal aout_bram0_port0_data_in_sig, aout_bram1_port0_data_in_sig, aout_bram2_port0_data_in_sig, aout_bram3_port0_data_in_sig : std_logic_vector(31 downto 0);
    signal aout_bram0_port1_data_in_sig, aout_bram1_port1_data_in_sig, aout_bram2_port1_data_in_sig, aout_bram3_port1_data_in_sig : std_logic_vector(31 downto 0);
    signal aout_bram0_port0_data_out_sig, aout_bram1_port0_data_out_sig, aout_bram2_port0_data_out_sig, aout_bram3_port0_data_out_sig : std_logic_vector(31 downto 0);
    signal aout_bram0_port1_data_out_sig, aout_bram1_port1_data_out_sig, aout_bram2_port1_data_out_sig, aout_bram3_port1_data_out_sig : std_logic_vector(31 downto 0);

    -- AudioCU <-> fft
    signal fft_en_sig, fft_size_sig, fft_fwd_inv_sig, fft_end_sig : std_logic;
    signal fft_bsr_sig, fft_osr_sig, fft_blr_sig, fft_olr_sig : std_logic_vector(ARAM_ADDR_SIZE-1 downto 0);
    signal fft_bsw_sig, fft_osw_sig, fft_blw_sig, fft_olw_sig : std_logic_vector(ARAM_ADDR_SIZE-1 downto 0);

    -- fft <-> aram_mux
    signal fft_bram0_port0_addr_sig, fft_bram1_port0_addr_sig, fft_bram2_port0_addr_sig, fft_bram3_port0_addr_sig : std_logic_vector(ARAM_ADDR_SIZE-1 downto 0);
    signal fft_bram0_port1_addr_sig, fft_bram1_port1_addr_sig, fft_bram2_port1_addr_sig, fft_bram3_port1_addr_sig : std_logic_vector(ARAM_ADDR_SIZE-1 downto 0);
    signal fft_bram0_port0_we_sig, fft_bram1_port0_we_sig, fft_bram2_port0_we_sig, fft_bram3_port0_we_sig : std_logic;
    signal fft_bram0_port1_we_sig, fft_bram1_port1_we_sig, fft_bram2_port1_we_sig, fft_bram3_port1_we_sig : std_logic;
    signal fft_bram0_port0_en_sig, fft_bram1_port0_en_sig, fft_bram2_port0_en_sig, fft_bram3_port0_en_sig : std_logic;
    signal fft_bram0_port1_en_sig, fft_bram1_port1_en_sig, fft_bram2_port1_en_sig, fft_bram3_port1_en_sig : std_logic;
    signal fft_bram0_port0_data_in_sig, fft_bram1_port0_data_in_sig, fft_bram2_port0_data_in_sig, fft_bram3_port0_data_in_sig : std_logic_vector(31 downto 0);
    signal fft_bram0_port1_data_in_sig, fft_bram1_port1_data_in_sig, fft_bram2_port1_data_in_sig, fft_bram3_port1_data_in_sig : std_logic_vector(31 downto 0);
    signal fft_bram0_port0_data_out_sig, fft_bram1_port0_data_out_sig, fft_bram2_port0_data_out_sig, fft_bram3_port0_data_out_sig : std_logic_vector(31 downto 0);
    signal fft_bram0_port1_data_out_sig, fft_bram1_port1_data_out_sig, fft_bram2_port1_data_out_sig, fft_bram3_port1_data_out_sig : std_logic_vector(31 downto 0);

    -- vpu <-> aram_mux, read bus (bmu_read_1/bmu_read_2 shared inside vpu) -> real port0
    signal vpur_bram0_addr_sig, vpur_bram1_addr_sig, vpur_bram2_addr_sig, vpur_bram3_addr_sig : std_logic_vector(ARAM_ADDR_SIZE-1 downto 0);
    signal vpur_bram0_we_sig, vpur_bram1_we_sig, vpur_bram2_we_sig, vpur_bram3_we_sig : std_logic;
    signal vpur_bram0_en_sig, vpur_bram1_en_sig, vpur_bram2_en_sig, vpur_bram3_en_sig : std_logic;
    signal vpur_bram0_data_in_sig, vpur_bram1_data_in_sig, vpur_bram2_data_in_sig, vpur_bram3_data_in_sig : std_logic_vector(31 downto 0);
    signal vpur_bram0_data_out_sig, vpur_bram1_data_out_sig, vpur_bram2_data_out_sig, vpur_bram3_data_out_sig : std_logic_vector(31 downto 0);

    -- vpu <-> aram_mux, write bus (bmu_write inside vpu) -> real port1
    signal vpuw_bram0_addr_sig, vpuw_bram1_addr_sig, vpuw_bram2_addr_sig, vpuw_bram3_addr_sig : std_logic_vector(ARAM_ADDR_SIZE-1 downto 0);
    signal vpuw_bram0_we_sig, vpuw_bram1_we_sig, vpuw_bram2_we_sig, vpuw_bram3_we_sig : std_logic;
    signal vpuw_bram0_en_sig, vpuw_bram1_en_sig, vpuw_bram2_en_sig, vpuw_bram3_en_sig : std_logic;
    signal vpuw_bram0_data_in_sig, vpuw_bram1_data_in_sig, vpuw_bram2_data_in_sig, vpuw_bram3_data_in_sig : std_logic_vector(31 downto 0);
    signal vpuw_bram0_data_out_sig, vpuw_bram1_data_out_sig, vpuw_bram2_data_out_sig, vpuw_bram3_data_out_sig : std_logic_vector(31 downto 0);

    -- AudioCU <-> load unit (CU control side: destination descriptor + the
    -- word-at-a-time data stream forwarded from AudioCU's own param-memory reads)
    signal load_en_sig, load_count_en_sig, load_end_sig : std_logic;
    signal load_bs_sig, load_bl_sig, load_os_sig, load_ol_sig : std_logic_vector(ARAM_ADDR_SIZE-1 downto 0);
    signal load_data_sig : std_logic_vector(ARAM_WORD_SIZE-1 downto 0);

    -- load unit's bmu_write (LANES=1) <-> aram_mux; port1 side is unused
    -- (bmu_write only drives port0 at LANES=1) but wired straight through
    -- regardless, same as every other unit's bus
    signal load_bram0_port0_addr_sig, load_bram1_port0_addr_sig, load_bram2_port0_addr_sig, load_bram3_port0_addr_sig : std_logic_vector(ARAM_ADDR_SIZE-1 downto 0);
    signal load_bram0_port1_addr_sig, load_bram1_port1_addr_sig, load_bram2_port1_addr_sig, load_bram3_port1_addr_sig : std_logic_vector(ARAM_ADDR_SIZE-1 downto 0);
    signal load_bram0_port0_we_sig, load_bram1_port0_we_sig, load_bram2_port0_we_sig, load_bram3_port0_we_sig : std_logic;
    signal load_bram0_port1_we_sig, load_bram1_port1_we_sig, load_bram2_port1_we_sig, load_bram3_port1_we_sig : std_logic;
    signal load_bram0_port0_en_sig, load_bram1_port0_en_sig, load_bram2_port0_en_sig, load_bram3_port0_en_sig : std_logic;
    signal load_bram0_port1_en_sig, load_bram1_port1_en_sig, load_bram2_port1_en_sig, load_bram3_port1_en_sig : std_logic;
    signal load_bram0_port0_data_in_sig, load_bram1_port0_data_in_sig, load_bram2_port0_data_in_sig, load_bram3_port0_data_in_sig : std_logic_vector(31 downto 0);
    signal load_bram0_port1_data_in_sig, load_bram1_port1_data_in_sig, load_bram2_port1_data_in_sig, load_bram3_port1_data_in_sig : std_logic_vector(31 downto 0);
    signal load_bram0_port0_data_out_sig, load_bram1_port0_data_out_sig, load_bram2_port0_data_out_sig, load_bram3_port0_data_out_sig : std_logic_vector(31 downto 0);
    signal load_bram0_port1_data_out_sig, load_bram1_port1_data_out_sig, load_bram2_port1_data_out_sig, load_bram3_port1_data_out_sig : std_logic_vector(31 downto 0);

    -- aram_mux <-> the 4 internal a-ram blocks (real, physical side)
    signal bram0_port0_addr_sig, bram1_port0_addr_sig, bram2_port0_addr_sig, bram3_port0_addr_sig : std_logic_vector(ARAM_ADDR_SIZE-1 downto 0);
    signal bram0_port1_addr_sig, bram1_port1_addr_sig, bram2_port1_addr_sig, bram3_port1_addr_sig : std_logic_vector(ARAM_ADDR_SIZE-1 downto 0);
    signal bram0_port0_we_sig, bram1_port0_we_sig, bram2_port0_we_sig, bram3_port0_we_sig : std_logic;
    signal bram0_port1_we_sig, bram1_port1_we_sig, bram2_port1_we_sig, bram3_port1_we_sig : std_logic;
    signal bram0_port0_en_sig, bram1_port0_en_sig, bram2_port0_en_sig, bram3_port0_en_sig : std_logic;
    signal bram0_port1_en_sig, bram1_port1_en_sig, bram2_port1_en_sig, bram3_port1_en_sig : std_logic;
    signal bram0_port0_data_in_sig, bram1_port0_data_in_sig, bram2_port0_data_in_sig, bram3_port0_data_in_sig : std_logic_vector(31 downto 0);
    signal bram0_port1_data_in_sig, bram1_port1_data_in_sig, bram2_port1_data_in_sig, bram3_port1_data_in_sig : std_logic_vector(31 downto 0);
    signal bram0_port0_data_out_sig, bram1_port0_data_out_sig, bram2_port0_data_out_sig, bram3_port0_data_out_sig : std_logic_vector(31 downto 0);
    signal bram0_port1_data_out_sig, bram1_port1_data_out_sig, bram2_port1_data_out_sig, bram3_port1_data_out_sig : std_logic_vector(31 downto 0);

begin

    -- new_grain: level while either channel's audio_in unit has a full grain waiting
    aio_new_grain_sig <= grain_ready_l_sig or grain_ready_r_sig;

    -- irq: the level of new_grain. The interrupt controller takes its rising
    -- edge, when a grain is ready and the previous one has been read by
    -- AUDIO_IN, and the level stays until AUDIO_IN reads the new one.
    irq <= aio_new_grain_sig;

    cu : entity work.AudioCU
        generic map (
            ARAM_WORD_SIZE  => ARAM_WORD_SIZE,
            ARAM_ADDR_SIZE  => ARAM_ADDR_SIZE,
            INSTR_ADDR_SIZE => INSTR_ADDR_SIZE,
            UPARAM_SIZE     => UPARAM_SIZE,
            INSTR_SIZE      => INSTR_SIZE,
            COUNTER_SIZE    => COUNTER_SIZE
        )
        port map (
            clk => clk, rst => rst,

            unit_select => unit_select_sig,

            iwe => iwe_sig, ien => ien_sig, iaddr => iaddr_sig,
            idata_in => idata_in_sig, idata_out => idata_out_sig,

            aio_new_grain => aio_new_grain_sig, aio_in_end => aio_in_end_sig, aio_out_end => aio_out_end_sig,
            aio_in_en => aio_in_en_sig, aio_in_lr => aio_in_lr_sig,
            aio_in_bs => aio_in_bs_sig, aio_in_bl => aio_in_bl_sig, aio_in_os => aio_in_os_sig, aio_in_ol => aio_in_ol_sig,
            aio_out_en => aio_out_en_sig, aio_out_lr => aio_out_lr_sig,
            aio_out_bs => aio_out_bs_sig, aio_out_bl => aio_out_bl_sig, aio_out_os => aio_out_os_sig, aio_out_ol => aio_out_ol_sig,

            fft_end => fft_end_sig,
            fft_en => fft_en_sig, fft_size => fft_size_sig, fwd_inv => fft_fwd_inv_sig,
            fft_bsr => fft_bsr_sig, fft_blr => fft_blr_sig, fft_osr => fft_osr_sig, fft_olr => fft_olr_sig,
            fft_bsw => fft_bsw_sig, fft_blw => fft_blw_sig, fft_osw => fft_osw_sig, fft_olw => fft_olw_sig,

            vec_end => vec_end_sig,
            vec_en => vec_en_sig, vec_op => vec_op_sig, vec_scalar => vec_scalar_sig,
            vec_bsr1 => vec_bsr1_sig, vec_blr1 => vec_blr1_sig, vec_osr1 => vec_osr1_sig, vec_olr1 => vec_olr1_sig,
            vec_bsr2 => vec_bsr2_sig, vec_blr2 => vec_blr2_sig, vec_osr2 => vec_osr2_sig, vec_olr2 => vec_olr2_sig,
            vec_bsw => vec_bsw_sig, vec_blw => vec_blw_sig, vec_osw => vec_osw_sig, vec_olw => vec_olw_sig,

            load_end => load_end_sig, load_en => load_en_sig, load_count_en => load_count_en_sig,
            load_bs => load_bs_sig, load_bl => load_bl_sig, load_os => load_os_sig, load_ol => load_ol_sig,
            load_data => load_data_sig
        );

    aio : entity work.audioIO
        generic map (
            BUFFER_ADDR_WIDTH => ARAM_ADDR_SIZE,
            BUFFER_SIZE_BITS  => ARAM_WORD_SIZE
        )
        port map (
            clk => clk, rst => rst,

            AC_ADR0 => AC_ADR0, AC_ADR1 => AC_ADR1, AC_GPIO0 => AC_GPIO0,
            AC_GPIO1 => AC_GPIO1, AC_GPIO2 => AC_GPIO2, AC_GPIO3 => AC_GPIO3,
            AC_MCLK => AC_MCLK, AC_SCK => AC_SCK, AC_SDA => AC_SDA,

            audio_in_enable          => aio_in_en_sig,
            audio_in_left_right      => aio_in_lr_sig,
            audio_in_buffer_start    => aio_in_bs_sig,
            audio_in_buffer_length   => std_logic_vector(resize(unsigned(aio_in_bl_sig), ARAM_WORD_SIZE)),
            audio_in_operation_start => aio_in_os_sig,
            audio_in_finished        => aio_in_end_sig,
            grain_ready_l            => grain_ready_l_sig,
            grain_ready_r            => grain_ready_r_sig,

            audio_out_enable          => aio_out_en_sig,
            audio_out_left_right      => aio_out_lr_sig,
            audio_out_buffer_start    => aio_out_bs_sig,
            audio_out_buffer_length   => std_logic_vector(resize(unsigned(aio_out_bl_sig), ARAM_WORD_SIZE)),
            audio_out_operation_start => aio_out_os_sig,
            audio_out_finished        => aio_out_end_sig,
            need_grain_l              => open,
            need_grain_r              => open,

            ain_bram0_port0_addr => ain_bram0_port0_addr_sig, ain_bram1_port0_addr => ain_bram1_port0_addr_sig,
            ain_bram2_port0_addr => ain_bram2_port0_addr_sig, ain_bram3_port0_addr => ain_bram3_port0_addr_sig,
            ain_bram0_port1_addr => ain_bram0_port1_addr_sig, ain_bram1_port1_addr => ain_bram1_port1_addr_sig,
            ain_bram2_port1_addr => ain_bram2_port1_addr_sig, ain_bram3_port1_addr => ain_bram3_port1_addr_sig,

            ain_bram0_port0_we => ain_bram0_port0_we_sig, ain_bram1_port0_we => ain_bram1_port0_we_sig,
            ain_bram2_port0_we => ain_bram2_port0_we_sig, ain_bram3_port0_we => ain_bram3_port0_we_sig,
            ain_bram0_port1_we => ain_bram0_port1_we_sig, ain_bram1_port1_we => ain_bram1_port1_we_sig,
            ain_bram2_port1_we => ain_bram2_port1_we_sig, ain_bram3_port1_we => ain_bram3_port1_we_sig,

            ain_bram0_port0_en => ain_bram0_port0_en_sig, ain_bram1_port0_en => ain_bram1_port0_en_sig,
            ain_bram2_port0_en => ain_bram2_port0_en_sig, ain_bram3_port0_en => ain_bram3_port0_en_sig,
            ain_bram0_port1_en => ain_bram0_port1_en_sig, ain_bram1_port1_en => ain_bram1_port1_en_sig,
            ain_bram2_port1_en => ain_bram2_port1_en_sig, ain_bram3_port1_en => ain_bram3_port1_en_sig,

            ain_bram0_port0_data_in => ain_bram0_port0_data_in_sig, ain_bram1_port0_data_in => ain_bram1_port0_data_in_sig,
            ain_bram2_port0_data_in => ain_bram2_port0_data_in_sig, ain_bram3_port0_data_in => ain_bram3_port0_data_in_sig,
            ain_bram0_port1_data_in => ain_bram0_port1_data_in_sig, ain_bram1_port1_data_in => ain_bram1_port1_data_in_sig,
            ain_bram2_port1_data_in => ain_bram2_port1_data_in_sig, ain_bram3_port1_data_in => ain_bram3_port1_data_in_sig,

            ain_bram0_port0_data_out => ain_bram0_port0_data_out_sig, ain_bram1_port0_data_out => ain_bram1_port0_data_out_sig,
            ain_bram2_port0_data_out => ain_bram2_port0_data_out_sig, ain_bram3_port0_data_out => ain_bram3_port0_data_out_sig,
            ain_bram0_port1_data_out => ain_bram0_port1_data_out_sig, ain_bram1_port1_data_out => ain_bram1_port1_data_out_sig,
            ain_bram2_port1_data_out => ain_bram2_port1_data_out_sig, ain_bram3_port1_data_out => ain_bram3_port1_data_out_sig,

            aout_bram0_port0_addr => aout_bram0_port0_addr_sig, aout_bram1_port0_addr => aout_bram1_port0_addr_sig,
            aout_bram2_port0_addr => aout_bram2_port0_addr_sig, aout_bram3_port0_addr => aout_bram3_port0_addr_sig,
            aout_bram0_port1_addr => aout_bram0_port1_addr_sig, aout_bram1_port1_addr => aout_bram1_port1_addr_sig,
            aout_bram2_port1_addr => aout_bram2_port1_addr_sig, aout_bram3_port1_addr => aout_bram3_port1_addr_sig,

            aout_bram0_port0_we => aout_bram0_port0_we_sig, aout_bram1_port0_we => aout_bram1_port0_we_sig,
            aout_bram2_port0_we => aout_bram2_port0_we_sig, aout_bram3_port0_we => aout_bram3_port0_we_sig,
            aout_bram0_port1_we => aout_bram0_port1_we_sig, aout_bram1_port1_we => aout_bram1_port1_we_sig,
            aout_bram2_port1_we => aout_bram2_port1_we_sig, aout_bram3_port1_we => aout_bram3_port1_we_sig,

            aout_bram0_port0_en => aout_bram0_port0_en_sig, aout_bram1_port0_en => aout_bram1_port0_en_sig,
            aout_bram2_port0_en => aout_bram2_port0_en_sig, aout_bram3_port0_en => aout_bram3_port0_en_sig,
            aout_bram0_port1_en => aout_bram0_port1_en_sig, aout_bram1_port1_en => aout_bram1_port1_en_sig,
            aout_bram2_port1_en => aout_bram2_port1_en_sig, aout_bram3_port1_en => aout_bram3_port1_en_sig,

            aout_bram0_port0_data_in => aout_bram0_port0_data_in_sig, aout_bram1_port0_data_in => aout_bram1_port0_data_in_sig,
            aout_bram2_port0_data_in => aout_bram2_port0_data_in_sig, aout_bram3_port0_data_in => aout_bram3_port0_data_in_sig,
            aout_bram0_port1_data_in => aout_bram0_port1_data_in_sig, aout_bram1_port1_data_in => aout_bram1_port1_data_in_sig,
            aout_bram2_port1_data_in => aout_bram2_port1_data_in_sig, aout_bram3_port1_data_in => aout_bram3_port1_data_in_sig,

            aout_bram0_port0_data_out => aout_bram0_port0_data_out_sig, aout_bram1_port0_data_out => aout_bram1_port0_data_out_sig,
            aout_bram2_port0_data_out => aout_bram2_port0_data_out_sig, aout_bram3_port0_data_out => aout_bram3_port0_data_out_sig,
            aout_bram0_port1_data_out => aout_bram0_port1_data_out_sig, aout_bram1_port1_data_out => aout_bram1_port1_data_out_sig,
            aout_bram2_port1_data_out => aout_bram2_port1_data_out_sig, aout_bram3_port1_data_out => aout_bram3_port1_data_out_sig
        );


    vpu_inst : entity work.vpu
        generic map (
            BUFFER_ADDR_WIDTH => ARAM_ADDR_SIZE,
            BUFFER_SIZE_BITS  => ARAM_WORD_SIZE
        )
        port map (
            clk => clk, rst => rst,

            vec_end => vec_end_sig,
            vec_en => vec_en_sig, vec_op => vec_op_sig, vec_scalar => vec_scalar_sig,
            vec_bsr1 => vec_bsr1_sig, vec_blr1 => vec_blr1_sig, vec_osr1 => vec_osr1_sig, vec_olr1 => vec_olr1_sig,
            vec_bsr2 => vec_bsr2_sig, vec_blr2 => vec_blr2_sig, vec_osr2 => vec_osr2_sig, vec_olr2 => vec_olr2_sig,
            vec_bsw => vec_bsw_sig, vec_blw => vec_blw_sig, vec_osw => vec_osw_sig, vec_olw => vec_olw_sig,

            bmu_read_bram0_addr => vpur_bram0_addr_sig, bmu_read_bram1_addr => vpur_bram1_addr_sig,
            bmu_read_bram2_addr => vpur_bram2_addr_sig, bmu_read_bram3_addr => vpur_bram3_addr_sig,
            bmu_read_bram0_we => vpur_bram0_we_sig, bmu_read_bram1_we => vpur_bram1_we_sig,
            bmu_read_bram2_we => vpur_bram2_we_sig, bmu_read_bram3_we => vpur_bram3_we_sig,
            bmu_read_bram0_en => vpur_bram0_en_sig, bmu_read_bram1_en => vpur_bram1_en_sig,
            bmu_read_bram2_en => vpur_bram2_en_sig, bmu_read_bram3_en => vpur_bram3_en_sig,
            bmu_read_bram0_data_in => vpur_bram0_data_in_sig, bmu_read_bram1_data_in => vpur_bram1_data_in_sig,
            bmu_read_bram2_data_in => vpur_bram2_data_in_sig, bmu_read_bram3_data_in => vpur_bram3_data_in_sig,
            bmu_read_bram0_data_out => vpur_bram0_data_out_sig, bmu_read_bram1_data_out => vpur_bram1_data_out_sig,
            bmu_read_bram2_data_out => vpur_bram2_data_out_sig, bmu_read_bram3_data_out => vpur_bram3_data_out_sig,

            bmu_write_bram0_addr => vpuw_bram0_addr_sig, bmu_write_bram1_addr => vpuw_bram1_addr_sig,
            bmu_write_bram2_addr => vpuw_bram2_addr_sig, bmu_write_bram3_addr => vpuw_bram3_addr_sig,
            bmu_write_bram0_we => vpuw_bram0_we_sig, bmu_write_bram1_we => vpuw_bram1_we_sig,
            bmu_write_bram2_we => vpuw_bram2_we_sig, bmu_write_bram3_we => vpuw_bram3_we_sig,
            bmu_write_bram0_en => vpuw_bram0_en_sig, bmu_write_bram1_en => vpuw_bram1_en_sig,
            bmu_write_bram2_en => vpuw_bram2_en_sig, bmu_write_bram3_en => vpuw_bram3_en_sig,
            bmu_write_bram0_data_in => vpuw_bram0_data_in_sig, bmu_write_bram1_data_in => vpuw_bram1_data_in_sig,
            bmu_write_bram2_data_in => vpuw_bram2_data_in_sig, bmu_write_bram3_data_in => vpuw_bram3_data_in_sig,
            bmu_write_bram0_data_out => vpuw_bram0_data_out_sig, bmu_write_bram1_data_out => vpuw_bram1_data_out_sig,
            bmu_write_bram2_data_out => vpuw_bram2_data_out_sig, bmu_write_bram3_data_out => vpuw_bram3_data_out_sig
        );

    load_bmu_write_inst : entity work.bmu_write
        generic map (
            BUFFER_ADDR_WIDTH => ARAM_ADDR_SIZE,
            BUFFER_SIZE_BITS  => ARAM_WORD_SIZE,
            LANES             => 1
        )
        port map (
            clk => clk, rst => rst,
            start => load_en_sig, count_en => load_count_en_sig,

            buffer_start     => load_bs_sig,
            buffer_length    => std_logic_vector(resize(unsigned(load_bl_sig), ARAM_WORD_SIZE)),
            operation_start  => load_os_sig,
            operation_length => std_logic_vector(resize(unsigned(load_ol_sig), ARAM_WORD_SIZE)),

            bram0_port0_addr => load_bram0_port0_addr_sig, bram1_port0_addr => load_bram1_port0_addr_sig,
            bram2_port0_addr => load_bram2_port0_addr_sig, bram3_port0_addr => load_bram3_port0_addr_sig,
            bram0_port1_addr => load_bram0_port1_addr_sig, bram1_port1_addr => load_bram1_port1_addr_sig,
            bram2_port1_addr => load_bram2_port1_addr_sig, bram3_port1_addr => load_bram3_port1_addr_sig,

            bram0_port0_we => load_bram0_port0_we_sig, bram1_port0_we => load_bram1_port0_we_sig,
            bram2_port0_we => load_bram2_port0_we_sig, bram3_port0_we => load_bram3_port0_we_sig,
            bram0_port1_we => load_bram0_port1_we_sig, bram1_port1_we => load_bram1_port1_we_sig,
            bram2_port1_we => load_bram2_port1_we_sig, bram3_port1_we => load_bram3_port1_we_sig,

            bram0_port0_en => load_bram0_port0_en_sig, bram1_port0_en => load_bram1_port0_en_sig,
            bram2_port0_en => load_bram2_port0_en_sig, bram3_port0_en => load_bram3_port0_en_sig,
            bram0_port1_en => load_bram0_port1_en_sig, bram1_port1_en => load_bram1_port1_en_sig,
            bram2_port1_en => load_bram2_port1_en_sig, bram3_port1_en => load_bram3_port1_en_sig,

            bram0_port0_data_in => load_bram0_port0_data_in_sig, bram1_port0_data_in => load_bram1_port0_data_in_sig,
            bram2_port0_data_in => load_bram2_port0_data_in_sig, bram3_port0_data_in => load_bram3_port0_data_in_sig,
            bram0_port1_data_in => load_bram0_port1_data_in_sig, bram1_port1_data_in => load_bram1_port1_data_in_sig,
            bram2_port1_data_in => load_bram2_port1_data_in_sig, bram3_port1_data_in => load_bram3_port1_data_in_sig,

            bram0_port0_data_out => load_bram0_port0_data_out_sig, bram1_port0_data_out => load_bram1_port0_data_out_sig,
            bram2_port0_data_out => load_bram2_port0_data_out_sig, bram3_port0_data_out => load_bram3_port0_data_out_sig,
            bram0_port1_data_out => load_bram0_port1_data_out_sig, bram1_port1_data_out => load_bram1_port1_data_out_sig,
            bram2_port1_data_out => load_bram2_port1_data_out_sig, bram3_port1_data_out => load_bram3_port1_data_out_sig,

            data_in_0 => load_data_sig,
            data_in_1 => (others => '0'), data_in_2 => (others => '0'), data_in_3 => (others => '0'),
            data_in_4 => (others => '0'), data_in_5 => (others => '0'),
            data_in_6 => (others => '0'), data_in_7 => (others => '0'),

            done => load_end_sig
        );

    fft : entity work.fft_unit
        generic map (
            ARAM_ADDR_SIZE => ARAM_ADDR_SIZE
        )
        port map (
            clk => clk, rst => rst,
            en => fft_en_sig, size => fft_size_sig, fwd_inv => fft_fwd_inv_sig, finished => fft_end_sig,

            bsr => fft_bsr_sig, osr => fft_osr_sig, blr => fft_blr_sig, olr => fft_olr_sig,
            bsw => fft_bsw_sig, osw => fft_osw_sig, blw => fft_blw_sig, olw => fft_olw_sig,

            bram0_port0_addr => fft_bram0_port0_addr_sig, bram1_port0_addr => fft_bram1_port0_addr_sig,
            bram2_port0_addr => fft_bram2_port0_addr_sig, bram3_port0_addr => fft_bram3_port0_addr_sig,
            bram0_port1_addr => fft_bram0_port1_addr_sig, bram1_port1_addr => fft_bram1_port1_addr_sig,
            bram2_port1_addr => fft_bram2_port1_addr_sig, bram3_port1_addr => fft_bram3_port1_addr_sig,
            bram0_port0_we => fft_bram0_port0_we_sig, bram1_port0_we => fft_bram1_port0_we_sig, bram2_port0_we => fft_bram2_port0_we_sig, bram3_port0_we => fft_bram3_port0_we_sig,
            bram0_port1_we => fft_bram0_port1_we_sig, bram1_port1_we => fft_bram1_port1_we_sig, bram2_port1_we => fft_bram2_port1_we_sig, bram3_port1_we => fft_bram3_port1_we_sig,
            bram0_port0_en => fft_bram0_port0_en_sig, bram1_port0_en => fft_bram1_port0_en_sig, bram2_port0_en => fft_bram2_port0_en_sig, bram3_port0_en => fft_bram3_port0_en_sig,
            bram0_port1_en => fft_bram0_port1_en_sig, bram1_port1_en => fft_bram1_port1_en_sig, bram2_port1_en => fft_bram2_port1_en_sig, bram3_port1_en => fft_bram3_port1_en_sig,
            bram0_port0_data_in => fft_bram0_port0_data_in_sig, bram1_port0_data_in => fft_bram1_port0_data_in_sig,
            bram2_port0_data_in => fft_bram2_port0_data_in_sig, bram3_port0_data_in => fft_bram3_port0_data_in_sig,
            bram0_port1_data_in => fft_bram0_port1_data_in_sig, bram1_port1_data_in => fft_bram1_port1_data_in_sig,
            bram2_port1_data_in => fft_bram2_port1_data_in_sig, bram3_port1_data_in => fft_bram3_port1_data_in_sig,
            bram0_port0_data_out => fft_bram0_port0_data_out_sig, bram1_port0_data_out => fft_bram1_port0_data_out_sig,
            bram2_port0_data_out => fft_bram2_port0_data_out_sig, bram3_port0_data_out => fft_bram3_port0_data_out_sig,
            bram0_port1_data_out => fft_bram0_port1_data_out_sig, bram1_port1_data_out => fft_bram1_port1_data_out_sig,
            bram2_port1_data_out => fft_bram2_port1_data_out_sig, bram3_port1_data_out => fft_bram3_port1_data_out_sig
        );

    mux : entity work.aram_mux
        generic map (
            BUFFER_ADDR_WIDTH => ARAM_ADDR_SIZE,
            BUFFER_SIZE_BITS  => ARAM_WORD_SIZE
        )
        port map (
            unit_select => unit_select_sig,

            ain_bram0_port0_addr => ain_bram0_port0_addr_sig, ain_bram1_port0_addr => ain_bram1_port0_addr_sig,
            ain_bram2_port0_addr => ain_bram2_port0_addr_sig, ain_bram3_port0_addr => ain_bram3_port0_addr_sig,
            ain_bram0_port1_addr => ain_bram0_port1_addr_sig, ain_bram1_port1_addr => ain_bram1_port1_addr_sig,
            ain_bram2_port1_addr => ain_bram2_port1_addr_sig, ain_bram3_port1_addr => ain_bram3_port1_addr_sig,
            ain_bram0_port0_we => ain_bram0_port0_we_sig, ain_bram1_port0_we => ain_bram1_port0_we_sig,
            ain_bram2_port0_we => ain_bram2_port0_we_sig, ain_bram3_port0_we => ain_bram3_port0_we_sig,
            ain_bram0_port1_we => ain_bram0_port1_we_sig, ain_bram1_port1_we => ain_bram1_port1_we_sig,
            ain_bram2_port1_we => ain_bram2_port1_we_sig, ain_bram3_port1_we => ain_bram3_port1_we_sig,
            ain_bram0_port0_en => ain_bram0_port0_en_sig, ain_bram1_port0_en => ain_bram1_port0_en_sig,
            ain_bram2_port0_en => ain_bram2_port0_en_sig, ain_bram3_port0_en => ain_bram3_port0_en_sig,
            ain_bram0_port1_en => ain_bram0_port1_en_sig, ain_bram1_port1_en => ain_bram1_port1_en_sig,
            ain_bram2_port1_en => ain_bram2_port1_en_sig, ain_bram3_port1_en => ain_bram3_port1_en_sig,
            ain_bram0_port0_data_in => ain_bram0_port0_data_in_sig, ain_bram1_port0_data_in => ain_bram1_port0_data_in_sig,
            ain_bram2_port0_data_in => ain_bram2_port0_data_in_sig, ain_bram3_port0_data_in => ain_bram3_port0_data_in_sig,
            ain_bram0_port1_data_in => ain_bram0_port1_data_in_sig, ain_bram1_port1_data_in => ain_bram1_port1_data_in_sig,
            ain_bram2_port1_data_in => ain_bram2_port1_data_in_sig, ain_bram3_port1_data_in => ain_bram3_port1_data_in_sig,
            ain_bram0_port0_data_out => ain_bram0_port0_data_out_sig, ain_bram1_port0_data_out => ain_bram1_port0_data_out_sig,
            ain_bram2_port0_data_out => ain_bram2_port0_data_out_sig, ain_bram3_port0_data_out => ain_bram3_port0_data_out_sig,
            ain_bram0_port1_data_out => ain_bram0_port1_data_out_sig, ain_bram1_port1_data_out => ain_bram1_port1_data_out_sig,
            ain_bram2_port1_data_out => ain_bram2_port1_data_out_sig, ain_bram3_port1_data_out => ain_bram3_port1_data_out_sig,

            aout_bram0_port0_addr => aout_bram0_port0_addr_sig, aout_bram1_port0_addr => aout_bram1_port0_addr_sig,
            aout_bram2_port0_addr => aout_bram2_port0_addr_sig, aout_bram3_port0_addr => aout_bram3_port0_addr_sig,
            aout_bram0_port1_addr => aout_bram0_port1_addr_sig, aout_bram1_port1_addr => aout_bram1_port1_addr_sig,
            aout_bram2_port1_addr => aout_bram2_port1_addr_sig, aout_bram3_port1_addr => aout_bram3_port1_addr_sig,
            aout_bram0_port0_we => aout_bram0_port0_we_sig, aout_bram1_port0_we => aout_bram1_port0_we_sig,
            aout_bram2_port0_we => aout_bram2_port0_we_sig, aout_bram3_port0_we => aout_bram3_port0_we_sig,
            aout_bram0_port1_we => aout_bram0_port1_we_sig, aout_bram1_port1_we => aout_bram1_port1_we_sig,
            aout_bram2_port1_we => aout_bram2_port1_we_sig, aout_bram3_port1_we => aout_bram3_port1_we_sig,
            aout_bram0_port0_en => aout_bram0_port0_en_sig, aout_bram1_port0_en => aout_bram1_port0_en_sig,
            aout_bram2_port0_en => aout_bram2_port0_en_sig, aout_bram3_port0_en => aout_bram3_port0_en_sig,
            aout_bram0_port1_en => aout_bram0_port1_en_sig, aout_bram1_port1_en => aout_bram1_port1_en_sig,
            aout_bram2_port1_en => aout_bram2_port1_en_sig, aout_bram3_port1_en => aout_bram3_port1_en_sig,
            aout_bram0_port0_data_in => aout_bram0_port0_data_in_sig, aout_bram1_port0_data_in => aout_bram1_port0_data_in_sig,
            aout_bram2_port0_data_in => aout_bram2_port0_data_in_sig, aout_bram3_port0_data_in => aout_bram3_port0_data_in_sig,
            aout_bram0_port1_data_in => aout_bram0_port1_data_in_sig, aout_bram1_port1_data_in => aout_bram1_port1_data_in_sig,
            aout_bram2_port1_data_in => aout_bram2_port1_data_in_sig, aout_bram3_port1_data_in => aout_bram3_port1_data_in_sig,
            aout_bram0_port0_data_out => aout_bram0_port0_data_out_sig, aout_bram1_port0_data_out => aout_bram1_port0_data_out_sig,
            aout_bram2_port0_data_out => aout_bram2_port0_data_out_sig, aout_bram3_port0_data_out => aout_bram3_port0_data_out_sig,
            aout_bram0_port1_data_out => aout_bram0_port1_data_out_sig, aout_bram1_port1_data_out => aout_bram1_port1_data_out_sig,
            aout_bram2_port1_data_out => aout_bram2_port1_data_out_sig, aout_bram3_port1_data_out => aout_bram3_port1_data_out_sig,

            -- VPU read bus (4 read lanes) -> real port0, one per BRAM
            -- VPU write bus (4 write lanes) -> real port1, one per BRAM
            vpu_bram0_port0_addr => vpur_bram0_addr_sig, vpu_bram1_port0_addr => vpur_bram1_addr_sig,
            vpu_bram2_port0_addr => vpur_bram2_addr_sig, vpu_bram3_port0_addr => vpur_bram3_addr_sig,
            vpu_bram0_port1_addr => vpuw_bram0_addr_sig, vpu_bram1_port1_addr => vpuw_bram1_addr_sig,
            vpu_bram2_port1_addr => vpuw_bram2_addr_sig, vpu_bram3_port1_addr => vpuw_bram3_addr_sig,
            vpu_bram0_port0_we => vpur_bram0_we_sig, vpu_bram1_port0_we => vpur_bram1_we_sig,
            vpu_bram2_port0_we => vpur_bram2_we_sig, vpu_bram3_port0_we => vpur_bram3_we_sig,
            vpu_bram0_port1_we => vpuw_bram0_we_sig, vpu_bram1_port1_we => vpuw_bram1_we_sig,
            vpu_bram2_port1_we => vpuw_bram2_we_sig, vpu_bram3_port1_we => vpuw_bram3_we_sig,
            vpu_bram0_port0_en => vpur_bram0_en_sig, vpu_bram1_port0_en => vpur_bram1_en_sig,
            vpu_bram2_port0_en => vpur_bram2_en_sig, vpu_bram3_port0_en => vpur_bram3_en_sig,
            vpu_bram0_port1_en => vpuw_bram0_en_sig, vpu_bram1_port1_en => vpuw_bram1_en_sig,
            vpu_bram2_port1_en => vpuw_bram2_en_sig, vpu_bram3_port1_en => vpuw_bram3_en_sig,
            vpu_bram0_port0_data_in => vpur_bram0_data_in_sig, vpu_bram1_port0_data_in => vpur_bram1_data_in_sig,
            vpu_bram2_port0_data_in => vpur_bram2_data_in_sig, vpu_bram3_port0_data_in => vpur_bram3_data_in_sig,
            vpu_bram0_port1_data_in => vpuw_bram0_data_in_sig, vpu_bram1_port1_data_in => vpuw_bram1_data_in_sig,
            vpu_bram2_port1_data_in => vpuw_bram2_data_in_sig, vpu_bram3_port1_data_in => vpuw_bram3_data_in_sig,
            vpu_bram0_port0_data_out => vpur_bram0_data_out_sig, vpu_bram1_port0_data_out => vpur_bram1_data_out_sig,
            vpu_bram2_port0_data_out => vpur_bram2_data_out_sig, vpu_bram3_port0_data_out => vpur_bram3_data_out_sig,
            vpu_bram0_port1_data_out => vpuw_bram0_data_out_sig, vpu_bram1_port1_data_out => vpuw_bram1_data_out_sig,
            vpu_bram2_port1_data_out => vpuw_bram2_data_out_sig, vpu_bram3_port1_data_out => vpuw_bram3_data_out_sig,

            -- FFT unit
            fft_bram0_port0_addr => fft_bram0_port0_addr_sig, fft_bram1_port0_addr => fft_bram1_port0_addr_sig,
            fft_bram2_port0_addr => fft_bram2_port0_addr_sig, fft_bram3_port0_addr => fft_bram3_port0_addr_sig,
            fft_bram0_port1_addr => fft_bram0_port1_addr_sig, fft_bram1_port1_addr => fft_bram1_port1_addr_sig,
            fft_bram2_port1_addr => fft_bram2_port1_addr_sig, fft_bram3_port1_addr => fft_bram3_port1_addr_sig,
            fft_bram0_port0_we => fft_bram0_port0_we_sig, fft_bram1_port0_we => fft_bram1_port0_we_sig, fft_bram2_port0_we => fft_bram2_port0_we_sig, fft_bram3_port0_we => fft_bram3_port0_we_sig,
            fft_bram0_port1_we => fft_bram0_port1_we_sig, fft_bram1_port1_we => fft_bram1_port1_we_sig, fft_bram2_port1_we => fft_bram2_port1_we_sig, fft_bram3_port1_we => fft_bram3_port1_we_sig,
            fft_bram0_port0_en => fft_bram0_port0_en_sig, fft_bram1_port0_en => fft_bram1_port0_en_sig, fft_bram2_port0_en => fft_bram2_port0_en_sig, fft_bram3_port0_en => fft_bram3_port0_en_sig,
            fft_bram0_port1_en => fft_bram0_port1_en_sig, fft_bram1_port1_en => fft_bram1_port1_en_sig, fft_bram2_port1_en => fft_bram2_port1_en_sig, fft_bram3_port1_en => fft_bram3_port1_en_sig,
            fft_bram0_port0_data_in => fft_bram0_port0_data_in_sig, fft_bram1_port0_data_in => fft_bram1_port0_data_in_sig,
            fft_bram2_port0_data_in => fft_bram2_port0_data_in_sig, fft_bram3_port0_data_in => fft_bram3_port0_data_in_sig,
            fft_bram0_port1_data_in => fft_bram0_port1_data_in_sig, fft_bram1_port1_data_in => fft_bram1_port1_data_in_sig,
            fft_bram2_port1_data_in => fft_bram2_port1_data_in_sig, fft_bram3_port1_data_in => fft_bram3_port1_data_in_sig,
            fft_bram0_port0_data_out => fft_bram0_port0_data_out_sig, fft_bram1_port0_data_out => fft_bram1_port0_data_out_sig,
            fft_bram2_port0_data_out => fft_bram2_port0_data_out_sig, fft_bram3_port0_data_out => fft_bram3_port0_data_out_sig,
            fft_bram0_port1_data_out => fft_bram0_port1_data_out_sig, fft_bram1_port1_data_out => fft_bram1_port1_data_out_sig,
            fft_bram2_port1_data_out => fft_bram2_port1_data_out_sig, fft_bram3_port1_data_out => fft_bram3_port1_data_out_sig,

            -- no Pitch Shift unit yet: same treatment
            ps_bram0_port0_addr => (others => '0'), ps_bram1_port0_addr => (others => '0'),
            ps_bram2_port0_addr => (others => '0'), ps_bram3_port0_addr => (others => '0'),
            ps_bram0_port1_addr => (others => '0'), ps_bram1_port1_addr => (others => '0'),
            ps_bram2_port1_addr => (others => '0'), ps_bram3_port1_addr => (others => '0'),
            ps_bram0_port0_we => '0', ps_bram1_port0_we => '0', ps_bram2_port0_we => '0', ps_bram3_port0_we => '0',
            ps_bram0_port1_we => '0', ps_bram1_port1_we => '0', ps_bram2_port1_we => '0', ps_bram3_port1_we => '0',
            ps_bram0_port0_en => '0', ps_bram1_port0_en => '0', ps_bram2_port0_en => '0', ps_bram3_port0_en => '0',
            ps_bram0_port1_en => '0', ps_bram1_port1_en => '0', ps_bram2_port1_en => '0', ps_bram3_port1_en => '0',
            ps_bram0_port0_data_in => (others => '0'), ps_bram1_port0_data_in => (others => '0'),
            ps_bram2_port0_data_in => (others => '0'), ps_bram3_port0_data_in => (others => '0'),
            ps_bram0_port1_data_in => (others => '0'), ps_bram1_port1_data_in => (others => '0'),
            ps_bram2_port1_data_in => (others => '0'), ps_bram3_port1_data_in => (others => '0'),
            ps_bram0_port0_data_out => open, ps_bram1_port0_data_out => open,
            ps_bram2_port0_data_out => open, ps_bram3_port0_data_out => open,
            ps_bram0_port1_data_out => open, ps_bram1_port1_data_out => open,
            ps_bram2_port1_data_out => open, ps_bram3_port1_data_out => open,

            -- load unit's bmu_write (LANES=1, only ever drives port0)
            load_bram0_port0_addr => load_bram0_port0_addr_sig, load_bram1_port0_addr => load_bram1_port0_addr_sig,
            load_bram2_port0_addr => load_bram2_port0_addr_sig, load_bram3_port0_addr => load_bram3_port0_addr_sig,
            load_bram0_port1_addr => load_bram0_port1_addr_sig, load_bram1_port1_addr => load_bram1_port1_addr_sig,
            load_bram2_port1_addr => load_bram2_port1_addr_sig, load_bram3_port1_addr => load_bram3_port1_addr_sig,
            load_bram0_port0_we => load_bram0_port0_we_sig, load_bram1_port0_we => load_bram1_port0_we_sig,
            load_bram2_port0_we => load_bram2_port0_we_sig, load_bram3_port0_we => load_bram3_port0_we_sig,
            load_bram0_port1_we => load_bram0_port1_we_sig, load_bram1_port1_we => load_bram1_port1_we_sig,
            load_bram2_port1_we => load_bram2_port1_we_sig, load_bram3_port1_we => load_bram3_port1_we_sig,
            load_bram0_port0_en => load_bram0_port0_en_sig, load_bram1_port0_en => load_bram1_port0_en_sig,
            load_bram2_port0_en => load_bram2_port0_en_sig, load_bram3_port0_en => load_bram3_port0_en_sig,
            load_bram0_port1_en => load_bram0_port1_en_sig, load_bram1_port1_en => load_bram1_port1_en_sig,
            load_bram2_port1_en => load_bram2_port1_en_sig, load_bram3_port1_en => load_bram3_port1_en_sig,
            load_bram0_port0_data_in => load_bram0_port0_data_in_sig, load_bram1_port0_data_in => load_bram1_port0_data_in_sig,
            load_bram2_port0_data_in => load_bram2_port0_data_in_sig, load_bram3_port0_data_in => load_bram3_port0_data_in_sig,
            load_bram0_port1_data_in => load_bram0_port1_data_in_sig, load_bram1_port1_data_in => load_bram1_port1_data_in_sig,
            load_bram2_port1_data_in => load_bram2_port1_data_in_sig, load_bram3_port1_data_in => load_bram3_port1_data_in_sig,
            load_bram0_port0_data_out => load_bram0_port0_data_out_sig, load_bram1_port0_data_out => load_bram1_port0_data_out_sig,
            load_bram2_port0_data_out => load_bram2_port0_data_out_sig, load_bram3_port0_data_out => load_bram3_port0_data_out_sig,
            load_bram0_port1_data_out => load_bram0_port1_data_out_sig, load_bram1_port1_data_out => load_bram1_port1_data_out_sig,
            load_bram2_port1_data_out => load_bram2_port1_data_out_sig, load_bram3_port1_data_out => load_bram3_port1_data_out_sig,

            -- real a-ram: feeds the 4 internal blocks instantiated below
            bram0_port0_addr => bram0_port0_addr_sig, bram1_port0_addr => bram1_port0_addr_sig,
            bram2_port0_addr => bram2_port0_addr_sig, bram3_port0_addr => bram3_port0_addr_sig,
            bram0_port1_addr => bram0_port1_addr_sig, bram1_port1_addr => bram1_port1_addr_sig,
            bram2_port1_addr => bram2_port1_addr_sig, bram3_port1_addr => bram3_port1_addr_sig,
            bram0_port0_we => bram0_port0_we_sig, bram1_port0_we => bram1_port0_we_sig,
            bram2_port0_we => bram2_port0_we_sig, bram3_port0_we => bram3_port0_we_sig,
            bram0_port1_we => bram0_port1_we_sig, bram1_port1_we => bram1_port1_we_sig,
            bram2_port1_we => bram2_port1_we_sig, bram3_port1_we => bram3_port1_we_sig,
            bram0_port0_en => bram0_port0_en_sig, bram1_port0_en => bram1_port0_en_sig,
            bram2_port0_en => bram2_port0_en_sig, bram3_port0_en => bram3_port0_en_sig,
            bram0_port1_en => bram0_port1_en_sig, bram1_port1_en => bram1_port1_en_sig,
            bram2_port1_en => bram2_port1_en_sig, bram3_port1_en => bram3_port1_en_sig,
            bram0_port0_data_in => bram0_port0_data_in_sig, bram1_port0_data_in => bram1_port0_data_in_sig,
            bram2_port0_data_in => bram2_port0_data_in_sig, bram3_port0_data_in => bram3_port0_data_in_sig,
            bram0_port1_data_in => bram0_port1_data_in_sig, bram1_port1_data_in => bram1_port1_data_in_sig,
            bram2_port1_data_in => bram2_port1_data_in_sig, bram3_port1_data_in => bram3_port1_data_in_sig,
            bram0_port0_data_out => bram0_port0_data_out_sig, bram1_port0_data_out => bram1_port0_data_out_sig,
            bram2_port0_data_out => bram2_port0_data_out_sig, bram3_port0_data_out => bram3_port0_data_out_sig,
            bram0_port1_data_out => bram0_port1_data_out_sig, bram1_port1_data_out => bram1_port1_data_out_sig,
            bram2_port1_data_out => bram2_port1_data_out_sig, bram3_port1_data_out => bram3_port1_data_out_sig
        );

    -- instruction/param memory: port A is the CPU/AXI side (APU's own
    -- external ports, straight through), port B is AudioCU's, internal only
    instr_bram_inst : entity work.instr_bram
        port map (
            clka  => clk, addra => addr, dina => data_in,
            wea(0) => we, ena => en, douta => data_out,
            clkb  => clk, addrb => iaddr_sig, dinb => idata_in_sig,
            web(0) => iwe_sig, enb => ien_sig, doutb => idata_out_sig
        );

    -- a-ram: 4 true-dual-port blocks, one per row-major lane. Entity names
    -- below (aram_bram0..aram_bram3) are what the matching Vivado Block
    -- Memory Generator IP customizations must be named as.
    aram_bram0_inst : entity work.aram_bram
        port map (
            clka  => clk, addra => bram0_port0_addr_sig(ARAM_BRAM_ADDR_W-1 downto 0), dina => bram0_port0_data_in_sig,
            wea(0) => bram0_port0_we_sig, ena => bram0_port0_en_sig, douta => bram0_port0_data_out_sig,
            clkb  => clk, addrb => bram0_port1_addr_sig(ARAM_BRAM_ADDR_W-1 downto 0), dinb => bram0_port1_data_in_sig,
            web(0) => bram0_port1_we_sig, enb => bram0_port1_en_sig, doutb => bram0_port1_data_out_sig
        );

    aram_bram1_inst : entity work.aram_bram
        port map (
            clka  => clk, addra => bram1_port0_addr_sig(ARAM_BRAM_ADDR_W-1 downto 0), dina => bram1_port0_data_in_sig,
            wea(0) => bram1_port0_we_sig, ena => bram1_port0_en_sig, douta => bram1_port0_data_out_sig,
            clkb  => clk, addrb => bram1_port1_addr_sig(ARAM_BRAM_ADDR_W-1 downto 0), dinb => bram1_port1_data_in_sig,
            web(0) => bram1_port1_we_sig, enb => bram1_port1_en_sig, doutb => bram1_port1_data_out_sig
        );

    aram_bram2_inst : entity work.aram_bram
        port map (
            clka  => clk, addra => bram2_port0_addr_sig(ARAM_BRAM_ADDR_W-1 downto 0), dina => bram2_port0_data_in_sig,
            wea(0) => bram2_port0_we_sig, ena => bram2_port0_en_sig, douta => bram2_port0_data_out_sig,
            clkb  => clk, addrb => bram2_port1_addr_sig(ARAM_BRAM_ADDR_W-1 downto 0), dinb => bram2_port1_data_in_sig,
            web(0) => bram2_port1_we_sig, enb => bram2_port1_en_sig, doutb => bram2_port1_data_out_sig
        );

    aram_bram3_inst : entity work.aram_bram
        port map (
            clka  => clk, addra => bram3_port0_addr_sig(ARAM_BRAM_ADDR_W-1 downto 0), dina => bram3_port0_data_in_sig,
            wea(0) => bram3_port0_we_sig, ena => bram3_port0_en_sig, douta => bram3_port0_data_out_sig,
            clkb  => clk, addrb => bram3_port1_addr_sig(ARAM_BRAM_ADDR_W-1 downto 0), dinb => bram3_port1_data_in_sig,
            web(0) => bram3_port1_we_sig, enb => bram3_port1_en_sig, doutb => bram3_port1_data_out_sig
        );

end Behavioral;
