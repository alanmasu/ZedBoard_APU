`timescale 1ns / 1ps
// Testbench of the whole APU through AXI: system_wrapper, the block design
// with the PS7, is the design under test, and the verification IP of the PS7
// makes the AXI accesses, as the ARM does on the board. Simulation set
// sim_APU_tb, with hw/src/sim/common and out/shaders/tests in its include
// directories.
//
// Each test prints "Test #N: OK" or "Test #N: FAILED" (Test #N-K for the
// subtests of test N), and the testbench
// "TEST PASSED" at the end when every test passed.

module APU_tb;

    // The PS_CLK of the ZedBoard, 33.33 MHz, and the two resets of the PS: the
    // VIP makes FCLK_CLK0 and FCLK_RESET0_N of the PL from them
    logic ps_clk = 1'b1;
    logic ps_porb = 1'b0;
    logic ps_srstb = 1'b0;

    always #10 ps_clk = ~ps_clk;

    // The pins of the PS are inout: they are driven through nets
    wire ps_clk_pin = ps_clk;
    wire ps_porb_pin = ps_porb;
    wire ps_srstb_pin = ps_srstb;

    // The I2S clocks of the codec (the master), off until a test sets i2s_on.
    // bclk at 25 MHz instead of 3.072: the APU counts samples, not time, and
    // the I2S interface needs bclk two clk cycles at 1 and two at 0.
    // A sample at every rising edge of lr, whatever the frame length: with
    // APU_TB_FAST_CODEC (simulation set sim_APU_tb_fast) frames of 4 bclk
    // instead of 64, so grains 16 times shorter but samples not readable.
    // The tests send silence and never check them.
`ifdef APU_TB_FAST_CODEC
    localparam int I2S_FRAME_BCLK = 4;
`else
    localparam int I2S_FRAME_BCLK = 64;
`endif
    localparam time I2S_BCLK_PERIOD = 40ns;
    localparam time I2S_SAMPLE_PERIOD = I2S_FRAME_BCLK * I2S_BCLK_PERIOD;
    logic i2s_on = 1'b0;
    logic i2s_bclk = 1'b0;
    logic i2s_lr = 1'b0;
    int i2s_bit = 0;

    always begin
        #(I2S_BCLK_PERIOD / 2);
        if (i2s_on) begin
            i2s_bclk = ~i2s_bclk;
            if (i2s_bclk == 1'b0) begin
                i2s_bit = (i2s_bit + 1) % I2S_FRAME_BCLK;
                i2s_lr = i2s_bit >= I2S_FRAME_BCLK / 2;
            end
        end
    end

    // Only the pins the simulation needs: the clock and the resets of the PS,
    // and the I2S clocks of the codec, with silence as data. The I2C of the
    // codec is not simulated.
    system_wrapper dut (
        .FIXED_IO_ps_clk(ps_clk_pin),
        .FIXED_IO_ps_porb(ps_porb_pin),
        .FIXED_IO_ps_srstb(ps_srstb_pin),
        .AC_GPIO1(1'b0),
        .AC_GPIO2(i2s_bclk),
        .AC_GPIO3(i2s_lr)
    );

    `include "common.svh"
    `define APU_VIP dut.system_i.processing_system7_0.inst
    `define APU_CORE dut.system_i.APU_0.U0
    `include "apu.svh"

    // ------------------------------------------------------------------
    // Common to all the tests
    // ------------------------------------------------------------------

    // The longest time a shader of these tests may take
    localparam time SHADER_TIMEOUT = 100us;

    // Units:
    // - a sample is 16 bits, signed;
    // - a word is 32 bits, so 2 samples: one position of param_mem, one cell
    //   of a BRAM of the a-ram;
    // - a row of the a-ram is one word of each of its 4 BRAMs, so 4 words or
    //   8 samples;
    // - a grain is 256 samples of one channel, 5.3 ms at 48 kHz, so 128 words
    //   or 32 rows.
    // Buffer starts are rows, buffer and operation lengths are words.
    localparam int GRAIN_WORDS = 128;
    localparam int GRAIN_SAMPLES = 2 * GRAIN_WORDS;
    localparam int GRAIN_ROWS = GRAIN_WORDS / APU_ARAM_ROW_WORDS;

    localparam real PI = 3.14159265358979;

    // Sample n of a sine wave: deterministic data that looks like audio.
    // period is in samples.
    function automatic logic [15:0] sine(input int n, input int period, input int amplitude);
        return 16'($rtoi(amplitude * $sin(2.0 * PI * n / period)));
    endfunction

    // Starts the shader at addr and waits until it ends: checks that the APU
    // becomes busy, then idle again
    task automatic run_shader(input string name, input int addr);
        bit ok;
        apu_start_shader(addr, SHADER_TIMEOUT, ok);
        check({name, ": APU busy after START"}, ok, 1'b1);
        apu_wait_idle(SHADER_TIMEOUT, ok);
        check({name, ": APU idle at the end"}, ok, 1'b1);
    endtask

    // The PS out of reset, then the reset of the PL, as the FSBL does on the board
    task automatic reset_system();
        `APU_VIP.set_debug_level_info(0);
        ps_porb = 1'b0;
        ps_srstb = 1'b0;
        #1us;
        ps_porb = 1'b1;
        #1us;
        ps_srstb = 1'b1;
        `APU_VIP.fpga_soft_reset(32'h1);
        #1us;
        `APU_VIP.fpga_soft_reset(32'h0);
        // proc_sys_reset releases the resets of the PL some cycles later
        #1us;
    endtask

    // ------------------------------------------------------------------
    // Tests 1-5: access to the APU, shader test_STOP (one STOP)
    // ------------------------------------------------------------------

    `include "test_STOP.svh"

    // Test 1: the first and the last word of shader_mem, written and read back
    task automatic test_shader_mem();
        localparam logic [31:0] FIRST_WORD = 32'h1234_5678;
        localparam logic [31:0] LAST_WORD = 32'h9abc_def0;
        localparam int LAST = APU_SHADER_WORDS - 1;
        logic [31:0] data;
        // 1. write the two words
        apu_write(APU_SHADER_MEM, FIRST_WORD);
        apu_write(APU_SHADER_MEM + LAST, LAST_WORD);
        // 2. read them back
        apu_read(APU_SHADER_MEM, data);
        check("shader_mem[0]", data, FIRST_WORD);
        apu_read(APU_SHADER_MEM + LAST, data);
        check($sformatf("shader_mem[%0d]", LAST), data, LAST_WORD);
        test_end();
    endtask

    // Test 2: apu_set_param writes both channels, at the first and the last position
    task automatic test_set_param();
        localparam int LAST = APU_PARAM_WORDS - 1;
        // A different value for each channel and position
        localparam logic [31:0] FIRST_LEFT = 32'h1111_0001;
        localparam logic [31:0] FIRST_RIGHT = 32'h2222_0001;
        localparam logic [31:0] LAST_LEFT = 32'h1111_01ff;
        localparam logic [31:0] LAST_RIGHT = 32'h2222_01ff;
        logic [31:0] data;
        // 1. write both positions
        apu_set_param(0, FIRST_LEFT, FIRST_RIGHT);
        apu_set_param(LAST, LAST_LEFT, LAST_RIGHT);
        // 2. read back each channel
        apu_read(APU_PARAM_LEFT, data);
        check("param_mem_left[0]", data, FIRST_LEFT);
        apu_read(APU_PARAM_RIGHT, data);
        check("param_mem_right[0]", data, FIRST_RIGHT);
        apu_read(APU_PARAM_LEFT + LAST, data);
        check($sformatf("param_mem_left[%0d]", LAST), data, LAST_LEFT);
        apu_read(APU_PARAM_RIGHT + LAST, data);
        check($sformatf("param_mem_right[%0d]", LAST), data, LAST_RIGHT);
        test_end();
    endtask

    // Test 3: apu_load_shader writes the words of a shader from an address
    task automatic test_load_shader();
        // Not 0, so that the offset of the address is checked too
        localparam int ADDR = 10;
        logic [31:0] data;
        // 1. write the shader
        apu_load_shader(ADDR, TEST_STOP_WORDS);
        // 2. read back each word
        foreach (TEST_STOP_WORDS[i]) begin
            apu_read(APU_SHADER_MEM + ADDR + i, data);
            check($sformatf("shader_mem[%0d]", ADDR + i), data, TEST_STOP_WORDS[i]);
        end
        test_end();
    endtask

    // Test 4: the APU is idle after the reset
    task automatic test_idle_after_reset();
        logic [31:0] status;
        apu_read(APU_STATUS, status);
        check("busy bit of status", status & APU_STATUS_BUSY, 32'h0);
        test_end();
    endtask

    // Test 5: apu_start_shader runs a shader of one STOP, and the APU becomes idle
    task automatic test_start_handshake();
        localparam int ADDR = 0;
        // 1. write the shader
        apu_load_shader(ADDR, TEST_STOP_WORDS);
        // 2. run it
        run_shader("test_STOP", ADDR);
        test_end();
    endtask

    // ------------------------------------------------------------------
    // Test 6: NOP, shader test_NOP (a NOP, then a STOP)
    // ------------------------------------------------------------------

    `include "test_NOP.svh"

    // Test 6: a NOP does nothing, and the STOP after it ends the shader
    task automatic test_nop();
        localparam int ADDR = 0;
        // 1. write the shader
        apu_load_shader(ADDR, TEST_NOP_WORDS);
        // 2. run it: it must end
        run_shader("test_NOP", ADDR);
        test_end();
    endtask

    // ------------------------------------------------------------------
    // Tests 7-8: LOAD, shader test_LOAD (a LOAD, then a STOP)
    // ------------------------------------------------------------------

    `include "test_LOAD.svh"

    // Where test_LOAD goes in shader_mem: not at 0, so that the start address
    // in the control word is checked too
    localparam int TEST_LOAD_ADDR = 16;

    // Loads a sine grain into the a-ram with test_LOAD, as the ARM will do.
    // test_LOAD must be in shader_mem. The grain goes into the ring of
    // buf_rows rows from buf_start, starting at row op_start.
    task automatic load_grain(input int buf_start, input int buf_rows, input int op_start, input int period, input int amplitude);
        // 1. write the grain in param_mem, positions 0-127. Left channel
        //    only: after a LOAD the APU skips the right one.
        for (int k = 0; k < GRAIN_WORDS; k++) begin
            apu_write(APU_PARAM_LEFT + k, {sine(2 * k + 1, period, amplitude), sine(2 * k, period, amplitude)});
        end

        // 2. set the parameters of the shader
        apu_set_param(TEST_LOAD_BUF_START, buf_start, buf_start);
        apu_set_param(TEST_LOAD_BUF_LEN, buf_rows * APU_ARAM_ROW_WORDS, buf_rows * APU_ARAM_ROW_WORDS);
        apu_set_param(TEST_LOAD_OP_START, op_start, op_start);
        apu_set_param(TEST_LOAD_OP_LEN, GRAIN_WORDS, GRAIN_WORDS);

        // 3. run the shader
        run_shader("test_LOAD", TEST_LOAD_ADDR);
    endtask

    // One LOAD test: loads a grain, then checks the a-ram
    task automatic run_test_load(input int buf_start, input int buf_rows, input int op_start, input int period, input int amplitude);
        int row;
        int first;
        int last;
        logic [15:0] expected [int];
        logic [15:0] want;

        load_grain(buf_start, buf_rows, op_start, period, amplitude);

        // Check the a-ram
        // 1. where each sample must be: from op_start, back to buf_start at
        //    the end of the ring
        for (int n = 0; n < GRAIN_SAMPLES; n++) begin
            row = op_start + n / APU_ARAM_ROW_SAMPLES;
            if (row >= buf_start + buf_rows) begin
                row = row - buf_rows;
            end
            expected[row * APU_ARAM_ROW_SAMPLES + n % APU_ARAM_ROW_SAMPLES] = sine(n, period, amplitude);
        end
        // 2. compare the ring and the rows around it: outside the grain, 0.
        //    Only the first wrong sample is reported.
        first = (buf_start - 1) * APU_ARAM_ROW_SAMPLES;
        last = (buf_start + buf_rows + 1) * APU_ARAM_ROW_SAMPLES - 1;
        for (int i = first; i <= last; i++) begin
            if (expected.exists(i)) begin
                want = expected[i];
            end else begin
                want = 16'h0000;
            end
            if (aram_sample(i) !== want) begin
                check($sformatf("a-ram sample %0d (row %0d)", i, i / APU_ARAM_ROW_SAMPLES), aram_sample(i), want);
                break;
            end
        end
        test_end();
    endtask

    // Tests 7 and 8. The rows are free choices: away from row 0, so that the
    // row before the ring can be checked too, and apart from each other.
    // Each test has its own sine wave, so that what test 7 leaves cannot pass
    // for the grain of test 8.
    task automatic test_load();
        // Load the shader into shader_mem
        apu_load_shader(TEST_LOAD_ADDR, TEST_LOAD_WORDS);

        // Test 7: a ring as large as the grain, rows 64-95, written from its
        // first row
        begin
            localparam int T7_BUF_START = 64;
            localparam int T7_BUF_ROWS = GRAIN_ROWS;
            localparam int T7_OP_START = T7_BUF_START;
            localparam int T7_PERIOD = 64;
            localparam int T7_AMPLITUDE = 20000;
            run_test_load(T7_BUF_START, T7_BUF_ROWS, T7_OP_START, T7_PERIOD, T7_AMPLITUDE);
        end

        // Test 8: a ring of 48 rows, 128-175, written from row 168, 8 rows
        // before its end. Rows 168-175 get the first 8 rows of the grain,
        // rows 128-151 the other 24, rows 152-167 stay 0.
        begin
            localparam int T8_BUF_START = 128;
            localparam int T8_BUF_ROWS = 48;
            localparam int T8_OP_START = T8_BUF_START + T8_BUF_ROWS - 8;
            localparam int T8_PERIOD = 32;
            localparam int T8_AMPLITUDE = 12000;
            run_test_load(T8_BUF_START, T8_BUF_ROWS, T8_OP_START, T8_PERIOD, T8_AMPLITUDE);
        end
    endtask

    // ------------------------------------------------------------------
    // Test 9: VPU, shader test_VPU (the 7 operations, then a STOP)
    // ------------------------------------------------------------------

    `include "test_VPU.svh"

    // After test_LOAD, which test 9 also uses
    localparam int TEST_VPU_ADDR = TEST_LOAD_ADDR + TEST_LOAD_LEN;

    // What the VPU computes on the sample number n of a grain, from a and b
    // (b is the scalar for the scalar operations). From vpu.vhd and the
    // vpu_dsp IP:
    // - ADD and SUB keep the low 16 bits: no saturation, the result wraps
    //   around;
    // - MUL is Q8.8: the product is shifted right by 8, with its sign, and
    //   keeps 16 bits;
    // - MULC adds the even samples and multiplies the odd ones.
    function automatic logic [15:0] vpu_model(input string op, input int n, input logic signed [15:0] a, input logic signed [15:0] b);
        logic signed [31:0] product;
        product = a * b;
        case (op)
            "ADD": return a + b;
            "SUB": return a - b;
            "MUL": return product[23:8];
            default: begin
                if (n % 2 == 0) begin
                    return a + b;
                end
                return product[23:8];
            end
        endcase
    endfunction

    // Checks the grain at the row out against vpu_model, computed from the
    // grains at the rows in1 and in2. For a scalar operation in2 is -1 and b
    // is scalar. Only the first wrong sample is reported.
    task automatic check_vpu_output(input string name, input string op, input int out, input int in1, input int in2, input logic [15:0] scalar);
        logic [15:0] b;
        logic [15:0] want;
        for (int n = 0; n < GRAIN_SAMPLES; n++) begin
            if (in2 < 0) begin
                b = scalar;
            end else begin
                b = aram_sample(in2 * APU_ARAM_ROW_SAMPLES + n);
            end
            want = vpu_model(op, n, aram_sample(in1 * APU_ARAM_ROW_SAMPLES + n), b);
            if (aram_sample(out * APU_ARAM_ROW_SAMPLES + n) !== want) begin
                check($sformatf("%s: sample %0d", name, n), aram_sample(out * APU_ARAM_ROW_SAMPLES + n), want);
                break;
            end
        end
    endtask

    // Test 9: every operation of the VPU on two sine grains, each into its
    // own output buffer. Reuses test_LOAD and load_grain of tests 7-8 to load
    // the inputs.
    task automatic test_vpu();
        // The buffers, one grain each, after those of the LOAD tests: the two
        // inputs, then the seven outputs one after the other
        localparam int IN1 = 256;
        localparam int IN2 = IN1 + GRAIN_ROWS;
        localparam int OUT_ADD_VEC = IN2 + GRAIN_ROWS;
        localparam int OUT_SUB_VECTOR = OUT_ADD_VEC + GRAIN_ROWS;
        localparam int OUT_MUL_VECTOR = OUT_SUB_VECTOR + GRAIN_ROWS;
        localparam int OUT_MULC_VECTOR = OUT_MUL_VECTOR + GRAIN_ROWS;
        localparam int OUT_ADD_SCALAR = OUT_MULC_VECTOR + GRAIN_ROWS;
        localparam int OUT_SUB_SCALAR = OUT_ADD_SCALAR + GRAIN_ROWS;
        localparam int OUT_MUL_SCALAR = OUT_SUB_SCALAR + GRAIN_ROWS;
        // The inputs: amplitudes whose sums and products go past 16 bits, so
        // the test covers the wrap around
        localparam int IN1_PERIOD = 64;
        localparam int IN1_AMPLITUDE = 20000;
        localparam int IN2_PERIOD = 32;
        localparam int IN2_AMPLITUDE = 16000;
        // The scalars: 1000 and 3000 move the samples up and down; 1.5 in Q8.8
        // keeps 20000 * 1.5 inside 16 bits
        localparam logic [15:0] SCALAR_ADD = 16'd1000;
        localparam logic [15:0] SCALAR_SUB = 16'd3000;
        localparam logic [15:0] SCALAR_MUL = 16'h0180;

        // 1. load the two inputs with test_LOAD of tests 7-8, one grain per
        //    run, as the ARM will do
        apu_load_shader(TEST_LOAD_ADDR, TEST_LOAD_WORDS);
        load_grain(IN1, GRAIN_ROWS, IN1, IN1_PERIOD, IN1_AMPLITUDE);
        load_grain(IN2, GRAIN_ROWS, IN2, IN2_PERIOD, IN2_AMPLITUDE);

        // 2. write the shader
        apu_load_shader(TEST_VPU_ADDR, TEST_VPU_WORDS);

        // 3. set the parameters. Both channels get the same values: the right
        //    pass writes the same results again.
        apu_set_param(TEST_VPU_IN1_START, IN1, IN1);
        apu_set_param(TEST_VPU_IN2_START, IN2, IN2);
        apu_set_param(TEST_VPU_GRAIN_LEN, GRAIN_WORDS, GRAIN_WORDS);
        apu_set_param(TEST_VPU_OUT_ADD_VEC, OUT_ADD_VEC, OUT_ADD_VEC);
        apu_set_param(TEST_VPU_OUT_SUB_VECTOR, OUT_SUB_VECTOR, OUT_SUB_VECTOR);
        apu_set_param(TEST_VPU_OUT_MUL_VECTOR, OUT_MUL_VECTOR, OUT_MUL_VECTOR);
        apu_set_param(TEST_VPU_OUT_MULC_VECTOR, OUT_MULC_VECTOR, OUT_MULC_VECTOR);
        apu_set_param(TEST_VPU_OUT_ADD_SCALAR, OUT_ADD_SCALAR, OUT_ADD_SCALAR);
        apu_set_param(TEST_VPU_OUT_SUB_SCALAR, OUT_SUB_SCALAR, OUT_SUB_SCALAR);
        apu_set_param(TEST_VPU_OUT_MUL_SCALAR, OUT_MUL_SCALAR, OUT_MUL_SCALAR);
        apu_set_param(TEST_VPU_SCALAR_ADD, SCALAR_ADD, SCALAR_ADD);
        apu_set_param(TEST_VPU_SCALAR_SUB, SCALAR_SUB, SCALAR_SUB);
        apu_set_param(TEST_VPU_SCALAR_MUL, SCALAR_MUL, SCALAR_MUL);

        // 4. run the shader
        run_shader("test_VPU", TEST_VPU_ADDR);

        // 5. check each output against the model
        check_vpu_output("ADD_VEC", "ADD", OUT_ADD_VEC, IN1, IN2, 16'h0);
        check_vpu_output("SUB_VECTOR", "SUB", OUT_SUB_VECTOR, IN1, IN2, 16'h0);
        check_vpu_output("MUL_VECTOR", "MUL", OUT_MUL_VECTOR, IN1, IN2, 16'h0);
        check_vpu_output("MULC_VECTOR", "MULC", OUT_MULC_VECTOR, IN1, IN2, 16'h0);
        check_vpu_output("ADD_SCALAR", "ADD", OUT_ADD_SCALAR, IN1, -1, SCALAR_ADD);
        check_vpu_output("SUB_SCALAR", "SUB", OUT_SUB_SCALAR, IN1, -1, SCALAR_SUB);
        check_vpu_output("MUL_SCALAR", "MUL", OUT_MUL_SCALAR, IN1, -1, SCALAR_MUL);
        test_end();
    endtask

    // ------------------------------------------------------------------
    // Test 10: START held, shader test_STOP of tests 1-5
    // ------------------------------------------------------------------

    // Test 10: while START is 1 the CU starts the shader again at each end;
    // once START is 0 it stays idle
    task automatic test_start_held();
        localparam int ADDR = 0;
        // Long enough for several runs of a STOP
        localparam time HOLD = 1us;
        logic [31:0] status;
        int starts;
        bit ok;
        // 1. write the shader
        apu_load_shader(ADDR, TEST_STOP_WORDS);
        // 2. set START and keep it: the shader must run more than once
        starts = apu_shader_starts;
        apu_write(APU_CONTROL, (ADDR << APU_CONTROL_ADDR_SHIFT) | APU_CONTROL_START);
        #HOLD;
        check("more than one run with START held", apu_shader_starts - starts > 1, 1'b1);
        // 3. clear START: the APU ends the current run and no other starts
        apu_write(APU_CONTROL, ADDR << APU_CONTROL_ADDR_SHIFT);
        apu_wait_idle(SHADER_TIMEOUT, ok);
        check("APU idle after START cleared", ok, 1'b1);
        starts = apu_shader_starts;
        #HOLD;
        check("runs after START cleared", apu_shader_starts - starts, 0);
        apu_read(APU_STATUS, status);
        check("busy bit at the end", status & APU_STATUS_BUSY, 32'h0);
        test_end();
    endtask

    // ------------------------------------------------------------------
    // Test 11: interrupt, shader test_AUDIO_IN (an AUDIO_IN, then a STOP)
    // ------------------------------------------------------------------

    `include "test_AUDIO_IN.svh"

    // After the shaders of the other tests in shader_mem and their buffers in
    // the a-ram
    localparam int TEST_AUDIO_IN_ADDR = 64;
    localparam int TEST_AUDIO_IN_BUF = 0;

    // Test 11: the interrupt of the APU rises when a grain is ready, stays
    // high until AUDIO_IN reads it, and rises again at the next grain
    task automatic test_irq();
        localparam time GRAIN_TIME = GRAIN_SAMPLES * I2S_SAMPLE_PERIOD;
        logic [31:0] status;
        bit ok;
        // 1. write the shader and its buffer
        apu_load_shader(TEST_AUDIO_IN_ADDR, TEST_AUDIO_IN_WORDS);
        apu_set_param(TEST_AUDIO_IN_BUF_START, TEST_AUDIO_IN_BUF, TEST_AUDIO_IN_BUF + GRAIN_ROWS);
        apu_set_param(TEST_AUDIO_IN_BUF_LEN, GRAIN_WORDS, GRAIN_WORDS);
        // 2. start the codec: the first grain raises the interrupt and NEW_GRAIN
        check("interrupt before the first grain", apu_irq, 1'b0);
        i2s_on = 1'b1;
        apu_wait_irq(1, 2 * GRAIN_TIME, ok);
        check("interrupt at the first grain", ok, 1'b1);
        apu_read(APU_STATUS, status);
        check("NEW_GRAIN after the first grain", status & APU_STATUS_NEW_GRAIN, APU_STATUS_NEW_GRAIN);
        // 3. nobody reads the grain: the interrupt stays high, with no new edge
        #(GRAIN_TIME + GRAIN_TIME / 2);
        check("interrupt with the grain not read", apu_irq, 1'b1);
        check("edges of the interrupt with the grain not read", apu_irq_edges, 1);
        // 4. AUDIO_IN reads the grain: the interrupt falls, and the next grain
        //    raises it again. Its level right after the shader is not
        //    checked: with short grains the next one may already be there.
        run_shader("test_AUDIO_IN", TEST_AUDIO_IN_ADDR);
        apu_wait_irq(2, 2 * GRAIN_TIME, ok);
        check("interrupt at the grain after AUDIO_IN", ok, 1'b1);
        i2s_on = 1'b0;
        test_end();
    endtask

    // ------------------------------------------------------------------
    // Test 12: FFT, shader test_FFT (an FFT, then an inverse FFT, then a STOP)
    // ------------------------------------------------------------------

    `include "test_FFT.svh"

    // After test_AUDIO_IN in shader_mem
    localparam int TEST_FFT_ADDR = TEST_AUDIO_IN_ADDR + TEST_AUDIO_IN_LEN;

    // First word of a buffer that holds an X, -1 if none
    function automatic int first_unknown_word(input int start, input int words);
        for (int w = 0; w < words; w++) begin
            if ($isunknown(aram_word(w % APU_ARAM_ROW_WORDS, start + w / APU_ARAM_ROW_WORDS))) begin
                return w;
            end
        end
        return -1;
    endfunction

    // What the FFT unit does in each transform of test_FFT, recorded at the
    // falling edge of clk, when its signals are stable. One entry per
    // transform: 0 FFT left, 1 IFFT left, 2 FFT right, 3 IFFT right, the
    // index in [] in the names of the checks. Every run of a shader with an
    // FFT and an IFFT adds four entries: 4-7 for the second run of test 12,
    // then 8-19 for the three runs of test 13.
    `define APU_FFT `APU_CORE.fft
    localparam int FFT_RUNS_PER_SHADER = 4;
    localparam int FFT_RUNS = 5 * FFT_RUNS_PER_SHADER;
    int fft_run = -1;
    logic fft_en_d = 1'b0;
    // Config word accepted by xfft, and the lengths of the a-ram accesses
    logic [15:0] fft_config [FFT_RUNS];
    logic [15:0] fft_olr [FFT_RUNS];
    logic [15:0] fft_olw [FFT_RUNS];
    // Samples accepted by xfft, and the index of the one with tlast (-1: none)
    logic [31:0] fft_in [FFT_RUNS][$];
    int fft_in_last [FFT_RUNS];
    // Outputs of the forward CORDIC, the words to write in the a-ram
    logic [31:0] fft_cordic [FFT_RUNS][$];
    // Words the unit writes in the a-ram, in the order of the writes
    logic [31:0] fft_writes [FFT_RUNS][$];
    // Block exponent of xfft (m_axis_data_tuser), taken on its last output
    logic [7:0] fft_exp [FFT_RUNS];

    always @(negedge apu_clk) begin
        if (`APU_FFT.en && !fft_en_d && fft_run < FFT_RUNS - 1) begin
            fft_run++;
            fft_olr[fft_run] = `APU_FFT.olr;
            fft_olw[fft_run] = `APU_FFT.olw;
            fft_config[fft_run] = 'x;
            fft_in[fft_run].delete();
            fft_in_last[fft_run] = -1;
            fft_cordic[fft_run].delete();
            fft_writes[fft_run].delete();
            fft_exp[fft_run] = 'x;
        end
        fft_en_d = `APU_FFT.en;
        if (fft_run >= 0) begin
            if (`APU_FFT.m_axis_fft_config_tvalid && `APU_FFT.m_axis_fft_config_tready) begin
                fft_config[fft_run] = `APU_FFT.m_axis_fft_config_tdata;
            end
            if (`APU_FFT.s_axis_fft_data_tvalid && `APU_FFT.s_axis_fft_data_tready) begin
                if (`APU_FFT.s_axis_fft_data_tlast && fft_in_last[fft_run] < 0) begin
                    fft_in_last[fft_run] = fft_in[fft_run].size();
                end
                fft_in[fft_run].push_back(`APU_FFT.s_axis_fft_data_tdata);
            end
            if (`APU_FFT.m_axis_fft_data_tvalid && `APU_FFT.m_axis_fft_data_tready && `APU_FFT.m_axis_fft_data_tlast) begin
                fft_exp[fft_run] = `APU_FFT.m_axis_fft_data_tuser;
            end
            if (`APU_FFT.m_axis_cordic_fwd_tvalid) begin
                fft_cordic[fft_run].push_back(`APU_FFT.m_axis_cordic_fwd_tdata);
            end
            if (`APU_FFT.bram0_port0_we) begin
                fft_writes[fft_run].push_back(`APU_FFT.bram0_port0_data_in);
            end
            if (`APU_FFT.bram1_port0_we) begin
                fft_writes[fft_run].push_back(`APU_FFT.bram1_port0_data_in);
            end
            if (`APU_FFT.bram2_port0_we) begin
                fft_writes[fft_run].push_back(`APU_FFT.bram2_port0_data_in);
            end
            if (`APU_FFT.bram3_port0_we) begin
                fft_writes[fft_run].push_back(`APU_FFT.bram3_port0_data_in);
            end
        end
    end

    // Sample n of the grain at the row out, 0 if it is X
    function automatic int out_sample(input int out, input int n);
        logic [15:0] s;
        s = aram_sample(out * APU_ARAM_ROW_SAMPLES + n);
        return $isunknown(s) ? 0 : $signed(s);
    endfunction

    // Correlation x1000 between the grain at the row out and the sine of
    // load_grain: 1000 for the same shape, whatever the scale
    function automatic int grain_correlation(input int out, input int period, input int amplitude);
        real dot = 0;
        real norm_in = 0;
        real norm_out = 0;
        for (int n = 0; n < GRAIN_SAMPLES; n++) begin
            dot += real'(out_sample(out, n)) * $signed(sine(n, period, amplitude));
            norm_in += real'($signed(sine(n, period, amplitude))) ** 2;
            norm_out += real'(out_sample(out, n)) ** 2;
        end
        if (norm_out == 0) begin
            return 0;
        end
        return $rtoi(1000.0 * dot / ($sqrt(norm_in) * $sqrt(norm_out)));
    endfunction

    // Gain from the sine of load_grain to the grain at the row out: the ratio
    // of their RMS values
    function automatic real grain_gain(input int out, input int period, input int amplitude);
        real norm_in = 0;
        real norm_out = 0;
        for (int n = 0; n < GRAIN_SAMPLES; n++) begin
            norm_in += real'($signed(sine(n, period, amplitude))) ** 2;
            norm_out += real'(out_sample(out, n)) ** 2;
        end
        return $sqrt(norm_out / norm_in);
    endfunction

    // Test 12: the FFT of a sine grain has its peak at the bin of the sine,
    // and the inverse FFT gives the sine back. Reuses test_LOAD and
    // load_grain of tests 7-8 to load the input.
    task automatic test_fft();
        // The buffers, after those of test 9: the grain, its spectrum (one
        // complex value per word, so 256 words or 64 rows), the grain back
        localparam int IN = 544;
        localparam int FREQ = IN + GRAIN_ROWS;
        localparam int FREQ_WORDS = 2 * GRAIN_WORDS;
        localparam int OUT = FREQ + FREQ_WORDS / APU_ARAM_ROW_WORDS;
        // A period of 32 samples puts the sine on bin 256 / 32 = 8
        localparam int PERIOD = 32;
        localparam int BIN = GRAIN_SAMPLES / PERIOD;
        localparam int AMPLITUDE = 16000;
        // A smaller sine for Test 12-8
        localparam int SMALL_AMPLITUDE = 2000;
        logic [31:0] word;
        int peak_bin;
        int peak_magnitude;
        int correlation;
        real gain;
        real small_gain;
        int gain_ratio;
        int first;

        // 1. load the grain with test_LOAD
        apu_load_shader(TEST_LOAD_ADDR, TEST_LOAD_WORDS);
        load_grain(IN, GRAIN_ROWS, IN, PERIOD, AMPLITUDE);

        // 2. write the shader and set the parameters, the same for both
        //    channels: the right pass writes the same results again
        apu_load_shader(TEST_FFT_ADDR, TEST_FFT_WORDS);
        apu_set_param(TEST_FFT_IN_START, IN, IN);
        apu_set_param(TEST_FFT_FREQ_START, FREQ, FREQ);
        apu_set_param(TEST_FFT_OUT_START, OUT, OUT);
        apu_set_param(TEST_FFT_GRAIN_LEN, GRAIN_WORDS, GRAIN_WORDS);
        apu_set_param(TEST_FFT_FREQ_LEN, FREQ_WORDS, FREQ_WORDS);

        // 3. run it
        run_shader("test_FFT", TEST_FFT_ADDR);

        // 4. Test 12-1, end to end. The spectrum: no X, and the largest
        //    magnitude (bits 15:0 of a word, the phase is in bits 31:16) on
        //    BIN, in the first half
        check("first word with X in the spectrum", first_unknown_word(FREQ, FREQ_WORDS), -1);
        peak_bin = -1;
        peak_magnitude = 0;
        for (int k = 0; k < FREQ_WORDS / 2; k++) begin
            word = aram_word(k % APU_ARAM_ROW_WORDS, FREQ + k / APU_ARAM_ROW_WORDS);
            if (!$isunknown(word) && $signed(word[15:0]) > peak_magnitude) begin
                peak_magnitude = $signed(word[15:0]);
                peak_bin = k;
            end
        end
        check("bin with the largest magnitude", peak_bin, BIN);

        //    The grain back: no X, and the same shape as the input. The FFT
        //    scales its output, so the shape is compared with a correlation
        //    instead of sample by sample.
        check("first word with X in the grain back", first_unknown_word(OUT, GRAIN_WORDS), -1);
        correlation = grain_correlation(OUT, PERIOD, AMPLITUDE);
        gain = grain_gain(OUT, PERIOD, AMPLITUDE);
        check($sformatf("correlation x1000 with the input (%0d) at least 900", correlation), correlation >= 900, 1'b1);
        subtest_end();

        // 5. Test 12-2: the config word of xfft, NFFT = 8 (256 points) in
        //    bits 4:0 and FWD_INV in bit 8, 1 for the FFT
        check("fft.en rising edges", fft_run + 1, FFT_RUNS_PER_SHADER);
        for (int r = 0; r < FFT_RUNS_PER_SHADER; r++) begin
            check($sformatf("m_axis_fft_config_tdata[%0d]", r), fft_config[r], (r % 2 == 0) ? 16'h0108 : 16'h0008);
        end
        subtest_end();

        // 6. Test 12-3: the lengths of the a-ram accesses. A word holds two
        //    real samples or one complex bin: the complex side is twice as long
        for (int r = 0; r < FFT_RUNS_PER_SHADER; r++) begin
            check($sformatf("olr[%0d]", r), fft_olr[r], (r % 2 == 0) ? GRAIN_WORDS : FREQ_WORDS);
            check($sformatf("olw[%0d]", r), fft_olw[r], (r % 2 == 0) ? FREQ_WORDS : GRAIN_WORDS);
        end
        subtest_end();

        // 7. Test 12-4: the write of the spectrum. In the left FFT, write k
        //    holds output k of the CORDIC. Not FREQ in the a-ram: the right
        //    FFT writes it again, after the read of the left one.
        check("bram0-3_port0_we[0] count", fft_writes[0].size(), FREQ_WORDS);
        first = -1;
        for (int k = 0; k < fft_writes[0].size() && k < fft_cordic[0].size(); k++) begin
            if (first < 0 && fft_writes[0][k] !== fft_cordic[0][k]) begin
                first = k;
            end
        end
        check("first bram0-3_port0_data_in[0] != m_axis_cordic_fwd_tdata[0]", first, -1);
        subtest_end();

        // 8. Test 12-5: the read of the grain. Sample n accepted by xfft in
        //    the left FFT is sample n of the sine (real part in bits 15:0)
        first = -1;
        for (int n = 0; n < GRAIN_SAMPLES && n < fft_in[0].size(); n++) begin
            if (first < 0 && fft_in[0][n][15:0] !== sine(n, PERIOD, AMPLITUDE)) begin
                first = n;
            end
        end
        check("first s_axis_fft_data_tdata[0] != sine", first, -1);
        subtest_end();

        // 9. Test 12-6: the frame of the left FFT, GRAIN_SAMPLES samples
        //    into xfft, tlast on the last one
        check("s_axis_fft_data_tdata[0] count", fft_in[0].size(), GRAIN_SAMPLES);
        check("s_axis_fft_data_tlast[0] index", fft_in_last[0], GRAIN_SAMPLES - 1);
        subtest_end();

        // 10. Test 12-7: the frame of the left IFFT, one bin a word, so
        //     FREQ_WORDS samples into xfft, tlast on the last one
        check("s_axis_fft_data_tdata[1] count", fft_in[1].size(), FREQ_WORDS);
        check("s_axis_fft_data_tlast[1] index", fft_in_last[1], FREQ_WORDS - 1);
        subtest_end();

        // 11. Test 12-8: the gain of FFT and IFFT does not depend on the
        //     signal. Same shader on a smaller sine: the two gains must be
        //     the same within 5%. xfft scales each block by its own
        //     exponent, which the IFFT has to undo.
        //     load_grain uses the same param positions as test_FFT: set
        //     them again after it.
        load_grain(IN, GRAIN_ROWS, IN, PERIOD, SMALL_AMPLITUDE);
        apu_set_param(TEST_FFT_IN_START, IN, IN);
        apu_set_param(TEST_FFT_FREQ_START, FREQ, FREQ);
        apu_set_param(TEST_FFT_OUT_START, OUT, OUT);
        apu_set_param(TEST_FFT_GRAIN_LEN, GRAIN_WORDS, GRAIN_WORDS);
        apu_set_param(TEST_FFT_FREQ_LEN, FREQ_WORDS, FREQ_WORDS);
        run_shader("test_FFT", TEST_FFT_ADDR);
        small_gain = grain_gain(OUT, PERIOD, SMALL_AMPLITUDE);
        gain_ratio = (gain == 0) ? 0 : $rtoi(1000.0 * small_gain / gain);
        check($sformatf("gain x1000 at amplitude %0d over amplitude %0d (%0d), block exponents %0d and %0d, in range 950-1050",
                        SMALL_AMPLITUDE, AMPLITUDE, gain_ratio, fft_exp[0], fft_exp[FFT_RUNS_PER_SHADER]),
              gain_ratio >= 950 && gain_ratio <= 1050, 1'b1);
        subtest_end();
        subtests_end();
    endtask

    `include "test_FILTER.svh"

    // After test_FFT in shader_mem
    localparam int TEST_FILTER_ADDR = TEST_FFT_ADDR + TEST_FFT_LEN;

    // Loads GRAIN_WORDS copies of word into the a-ram with test_LOAD, like
    // load_grain with a constant instead of a sine
    task automatic load_words(input int buf_start, input int buf_rows, input int op_start, input logic [31:0] word);
        for (int k = 0; k < GRAIN_WORDS; k++) begin
            apu_write(APU_PARAM_LEFT + k, word);
        end
        apu_set_param(TEST_LOAD_BUF_START, buf_start, buf_start);
        apu_set_param(TEST_LOAD_BUF_LEN, buf_rows * APU_ARAM_ROW_WORDS, buf_rows * APU_ARAM_ROW_WORDS);
        apu_set_param(TEST_LOAD_OP_START, op_start, op_start);
        apu_set_param(TEST_LOAD_OP_LEN, GRAIN_WORDS, GRAIN_WORDS);
        run_shader("test_LOAD", TEST_LOAD_ADDR);
    endtask

    // Runs test_FILTER with the same coefficient on every bin: loads it with
    // load_words, half of the bins at a time, then sets the parameters of
    // test_FILTER, which the loads overwrite (same param positions)
    task automatic run_filter(input int in, input int freq, input int coef, input int filt, input int out, input logic [31:0] word);
        localparam int FREQ_WORDS = 2 * GRAIN_WORDS;
        localparam int FREQ_ROWS = FREQ_WORDS / APU_ARAM_ROW_WORDS;
        load_words(coef, FREQ_ROWS, coef, word);
        load_words(coef, FREQ_ROWS, coef + GRAIN_ROWS, word);
        apu_set_param(TEST_FILTER_IN_START, in, in);
        apu_set_param(TEST_FILTER_FREQ_START, freq, freq);
        apu_set_param(TEST_FILTER_COEF_START, coef, coef);
        apu_set_param(TEST_FILTER_FILT_START, filt, filt);
        apu_set_param(TEST_FILTER_OUT_START, out, out);
        apu_set_param(TEST_FILTER_GRAIN_LEN, GRAIN_WORDS, GRAIN_WORDS);
        apu_set_param(TEST_FILTER_FREQ_LEN, FREQ_WORDS, FREQ_WORDS);
        run_shader("test_FILTER", TEST_FILTER_ADDR);
    endtask

    // Test 13: a filter in the frequency domain, FFT, MULC_VECTOR of the
    // spectrum with one coefficient a bin, IFFT. MULC_VECTOR adds the low
    // halves of the words and multiplies the high ones, so a coefficient has
    // its gain (Q8.8) in bits 31:16 and its phase in bits 15:0. Reuses
    // test_LOAD, load_grain and load_words to load the inputs.
    task automatic test_filter();
        // The buffers, after those of test 12: the grain, its spectrum, the
        // coefficients, the filtered spectrum, the grain back
        localparam int FREQ_ROWS = 2 * GRAIN_WORDS / APU_ARAM_ROW_WORDS;
        localparam int IN = 672;
        localparam int FREQ = IN + GRAIN_ROWS;
        localparam int COEF = FREQ + FREQ_ROWS;
        localparam int FILT = COEF + FREQ_ROWS;
        localparam int OUT = FILT + FREQ_ROWS;
        localparam int PERIOD = 32;
        localparam int AMPLITUDE = 16000;
        // Coefficients with phase 0 and gain 0, 1.0 and 0.5
        localparam logic [31:0] COEF_ZERO = 32'h0000_0000;
        localparam logic [31:0] COEF_ONE = 32'h0100_0000;
        localparam logic [31:0] COEF_HALF = 32'h0080_0000;
        int first;
        int correlation;
        real gain_one;
        int gain_ratio;

        // 1. load the grain and the shader
        apu_load_shader(TEST_LOAD_ADDR, TEST_LOAD_WORDS);
        load_grain(IN, GRAIN_ROWS, IN, PERIOD, AMPLITUDE);
        apu_load_shader(TEST_FILTER_ADDR, TEST_FILTER_WORDS);

        // 2. Test 13-1: with gain 0 the grain back is silence, every sample 0
        run_filter(IN, FREQ, COEF, FILT, OUT, COEF_ZERO);
        check("first word with X in the grain back", first_unknown_word(OUT, GRAIN_WORDS), -1);
        first = -1;
        for (int n = 0; n < GRAIN_SAMPLES; n++) begin
            if (first < 0 && out_sample(OUT, n) != 0) begin
                first = n;
            end
        end
        check("first sample not 0 in the grain back", first, -1);
        subtest_end();

        // 3. Test 13-2: with gain 1.0 the grain back has the shape of the
        //    input. Its gain is the reference of Test 13-4.
        run_filter(IN, FREQ, COEF, FILT, OUT, COEF_ONE);
        check("first word with X in the grain back", first_unknown_word(OUT, GRAIN_WORDS), -1);
        correlation = grain_correlation(OUT, PERIOD, AMPLITUDE);
        check($sformatf("correlation x1000 with the input (%0d) at least 900", correlation), correlation >= 900, 1'b1);
        gain_one = grain_gain(OUT, PERIOD, AMPLITUDE);
        subtest_end();

        // 4. Test 13-3: with gain 0.5 the grain back still has the shape of
        //    the input. If the phase is in the half that MULC_VECTOR
        //    multiplies, the phase is halved and the sine comes back shifted.
        run_filter(IN, FREQ, COEF, FILT, OUT, COEF_HALF);
        check("first word with X in the grain back", first_unknown_word(OUT, GRAIN_WORDS), -1);
        correlation = grain_correlation(OUT, PERIOD, AMPLITUDE);
        check($sformatf("correlation x1000 with the input (%0d) at least 900", correlation), correlation >= 900, 1'b1);
        subtest_end();

        // 5. Test 13-4: gain 0.5 gives half the output of gain 1.0, within 5%
        gain_ratio = (gain_one == 0) ? 0 : $rtoi(1000.0 * grain_gain(OUT, PERIOD, AMPLITUDE) / gain_one);
        check($sformatf("gain x1000 with gain 0.5 over gain 1.0 (%0d), in range 475-525", gain_ratio),
              gain_ratio >= 475 && gain_ratio <= 525, 1'b1);
        subtest_end();
        subtests_end();
    endtask

    // ------------------------------------------------------------------

    initial begin
        reset_system();
        test_shader_mem();
        test_set_param();
        test_load_shader();
        test_idle_after_reset();
        test_start_handshake();
        // Disabled until issue #46 is fixed: a NOP stops the simulation with an
        // index out of range in the AudioCU, and on the board it would leave
        // the APU busy for ever
        // test_nop();
        testN++;
        test_load();
        test_vpu();
        test_start_held();
        test_irq();
        test_fft();
        test_filter();
        test_report();
        $finish;
    end

    // Stops a testbench that hangs, for example on an AXI access with no answer
    initial begin
        #10ms;
        $fatal(1, "APU_tb: timeout, the simulation did not end");
    end

endmodule
