`ifndef APU_SVH
`define APU_SVH
// Access to the APU through AXI, with the functions of apu.h of the
// bare-metal applications, for the testbenches of the block design. Included
// inside the module of a testbench, after common.svh and after defining
// APU_VIP, the hierarchical path of the verification IP of the PS7, for
// example:
//   `define APU_VIP dut.system_i.processing_system7_0.inst
// The accesses are writes and reads of 32-bit words, as the ARM does.

// Base address of the APU in the block design, and its map in words
localparam logic [31:0] APU_BASE = 32'h4000_0000;
localparam int APU_STATUS = 0;
localparam int APU_CONTROL = 1;
localparam int APU_SHADER_MEM = 2;       // shader_mem[0]
localparam int APU_SHADER_WORDS = 1022;
localparam int APU_PARAM_LEFT = 1024;    // param_mem_left[0]
localparam int APU_PARAM_RIGHT = 1536;   // param_mem_right[0]
localparam int APU_PARAM_WORDS = 512;

// Bits of the status and control words
localparam logic [31:0] APU_STATUS_BUSY = 32'h0000_0002;
localparam logic [31:0] APU_STATUS_NEW_GRAIN = 32'h0000_0004;
localparam logic [31:0] APU_CONTROL_START = 32'h0000_0001;
// The start address of the shader, in words from shader_mem[0], is in bits 10:1
localparam int APU_CONTROL_ADDR_SHIFT = 1;

// Writes a word of the APU, word is its index in the map above
task automatic apu_write(input int word, input logic [31:0] data);
    logic [1:0] response;
    `APU_VIP.write_data(APU_BASE + 4 * word, 4, data, response);
    check($sformatf("AXI response of the write at word %0d", word), response, 2'b00);
endtask

// Reads a word of the APU
task automatic apu_read(input int word, output logic [31:0] data);
    logic [1023:0] read_data;
    logic [1:0] response;
    `APU_VIP.read_data(APU_BASE + 4 * word, 4, read_data, response);
    check($sformatf("AXI response of the read at word %0d", word), response, 2'b00);
    data = read_data[31:0];
endtask

// Writes a shader into shader_mem from address addr (in words), from the
// <NAME>_WORDS array of its SystemVerilog header
task automatic apu_load_shader(input int addr, input logic [31:0] words[]);
    if (addr + words.size() > APU_SHADER_WORDS) begin
        $fatal(1, "apu_load_shader: %0d words from address %0d do not fit in shader_mem", words.size(), addr);
    end
    foreach (words[i]) begin
        apu_write(APU_SHADER_MEM + addr + i, words[i]);
    end
endtask

// Writes a parameter, one value for each channel: pos is its position in
// param_mem, <NAME>_<PARAM> of the header of the shader
task automatic apu_set_param(input int pos, input logic [31:0] left, input logic [31:0] right);
    if (pos >= APU_PARAM_WORDS) begin
        $fatal(1, "apu_set_param: position %0d is outside param_mem", pos);
    end
    apu_write(APU_PARAM_LEFT + pos, left);
    apu_write(APU_PARAM_RIGHT + pos, right);
endtask

// Waits until the APU is no longer busy, for at most timeout: ok is 0 if it
// is still busy then
task automatic apu_wait_idle(input time timeout, output bit ok);
    logic [31:0] status;
    time deadline;
    deadline = $time + timeout;
    apu_read(APU_STATUS, status);
    while ((status & APU_STATUS_BUSY) != 0 && $time < deadline) begin
        apu_read(APU_STATUS, status);
    end
    ok = (status & APU_STATUS_BUSY) == 0;
endtask

// Starts the shader at address addr with the handshake of apu.h: wait until
// the APU is idle, set START with the address, wait until the APU is busy,
// clear START. ok is 0 if the APU did not become busy within timeout.
task automatic apu_start_shader(input int addr, input time timeout, output bit ok);
    logic [31:0] status;
    time deadline;
    apu_wait_idle(timeout, ok);
    if (!ok) begin
        return;
    end
    apu_write(APU_CONTROL, (addr << APU_CONTROL_ADDR_SHIFT) | APU_CONTROL_START);
    deadline = $time + timeout;
    apu_read(APU_STATUS, status);
    while ((status & APU_STATUS_BUSY) == 0 && $time < deadline) begin
        apu_read(APU_STATUS, status);
    end
    ok = (status & APU_STATUS_BUSY) != 0;
    apu_write(APU_CONTROL, addr << APU_CONTROL_ADDR_SHIFT);
endtask

`endif // APU_SVH
