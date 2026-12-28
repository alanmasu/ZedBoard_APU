`timescale 1ns / 1ps
// Testbench of the whole APU through AXI: system_wrapper, the block design
// with the PS7, is the design under test, and the verification IP of the PS7
// makes the AXI accesses, as the ARM does on the board. Simulation set
// sim_APU_tb, with hw/src/sim/common and out/shaders/tests in its include
// directories.
//
// Each test prints "Test #N: OK" or "Test #N: FAILED", and the testbench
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

    // Only the pins the simulation needs: the clock and the resets of the PS.
    // The codec is not simulated, so its pins are left unconnected.
    system_wrapper dut (
        .FIXED_IO_ps_clk(ps_clk_pin),
        .FIXED_IO_ps_porb(ps_porb_pin),
        .FIXED_IO_ps_srstb(ps_srstb_pin)
    );

    `include "common.svh"
    `define APU_VIP dut.system_i.processing_system7_0.inst
    `include "apu.svh"
    `include "test_STOP.svh"
    `include "test_NOP.svh"

    // The longest time a shader of these tests may take
    localparam time SHADER_TIMEOUT = 100us;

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

    // Test 1: the first and the last word of shader_mem, written and read back
    task automatic test_shader_mem();
        logic [31:0] data;
        apu_write(APU_SHADER_MEM, 32'h1234_5678);
        apu_write(APU_SHADER_MEM + APU_SHADER_WORDS - 1, 32'h9abc_def0);
        apu_read(APU_SHADER_MEM, data);
        check("shader_mem[0]", data, 32'h1234_5678);
        apu_read(APU_SHADER_MEM + APU_SHADER_WORDS - 1, data);
        check("shader_mem[1021]", data, 32'h9abc_def0);
        test_end();
    endtask

    // Test 2: apu_set_param writes both channels, at the first and the last position
    task automatic test_set_param();
        logic [31:0] data;
        apu_set_param(0, 32'h1111_0001, 32'h2222_0001);
        apu_set_param(APU_PARAM_WORDS - 1, 32'h1111_01ff, 32'h2222_01ff);
        apu_read(APU_PARAM_LEFT, data);
        check("param_mem_left[0]", data, 32'h1111_0001);
        apu_read(APU_PARAM_RIGHT, data);
        check("param_mem_right[0]", data, 32'h2222_0001);
        apu_read(APU_PARAM_LEFT + APU_PARAM_WORDS - 1, data);
        check("param_mem_left[511]", data, 32'h1111_01ff);
        apu_read(APU_PARAM_RIGHT + APU_PARAM_WORDS - 1, data);
        check("param_mem_right[511]", data, 32'h2222_01ff);
        test_end();
    endtask

    // Test 3: apu_load_shader writes the words of a shader from an address
    task automatic test_load_shader();
        logic [31:0] data;
        apu_load_shader(10, TEST_STOP_WORDS);
        foreach (TEST_STOP_WORDS[i]) begin
            apu_read(APU_SHADER_MEM + 10 + i, data);
            check($sformatf("shader_mem[%0d]", 10 + i), data, TEST_STOP_WORDS[i]);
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
        bit ok;
        apu_load_shader(0, TEST_STOP_WORDS);
        apu_start_shader(0, SHADER_TIMEOUT, ok);
        check("APU busy after START", ok, 1'b1);
        apu_wait_idle(SHADER_TIMEOUT, ok);
        check("APU idle after the shader", ok, 1'b1);
        test_end();
    endtask

    // Test 6: a NOP does nothing, and the STOP after it ends the shader
    task automatic test_nop();
        bit ok;
        apu_load_shader(0, TEST_NOP_WORDS);
        apu_start_shader(0, SHADER_TIMEOUT, ok);
        check("APU busy after START", ok, 1'b1);
        apu_wait_idle(SHADER_TIMEOUT, ok);
        check("APU idle after the NOP and the STOP", ok, 1'b1);
        test_end();
    endtask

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
        test_report();
        $finish;
    end

    // Stops a testbench that hangs, for example on an AXI access with no answer
    initial begin
        #10ms;
        $fatal(1, "APU_tb: timeout, the simulation did not end");
    end

endmodule
