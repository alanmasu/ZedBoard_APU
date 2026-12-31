`ifndef APU_SVH
`define APU_SVH
// Access to the APU through AXI, with the functions of apu.h of the
// bare-metal applications, for the testbenches of the block design. Included
// inside the module of a testbench, after common.svh and after defining two
// hierarchical paths: APU_VIP, the verification IP of the PS7, and APU_CORE,
// the APU entity inside the block design, for example:
//   `define APU_VIP dut.system_i.processing_system7_0.inst
//   `define APU_CORE dut.system_i.APU_0.U0
// The accesses are writes and reads of 32-bit words, as the ARM does. The
// a-ram is not on the AXI map: aram_sample reads it from the memory of the
// simulation model of its BRAMs.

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
// After a LOAD, run the right-channel pass too, which loads the right grain:
// without it the shader runs on the left channel only
localparam logic [31:0] APU_CONTROL_STEREO = 32'h0001_0000;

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

// Shader runs started by the CU: it sets the busy bit (word 0 of shader_mem)
// once at each start. Sampled on the falling edge, when the outputs of the CU
// are stable. xsim shows the VHDL signals of the APU to SystemVerilog only
// through continuous assignments, hence the wires.
wire apu_clk = `APU_CORE.clk;
wire apu_cu_we = `APU_CORE.iwe_sig;
wire [10:0] apu_cu_addr = `APU_CORE.iaddr_sig;
wire [31:0] apu_cu_data = `APU_CORE.idata_in_sig;
wire apu_irq = `APU_CORE.irq;
int apu_shader_starts = 0;
always @(negedge apu_clk) begin
    if (apu_cu_we === 1'b1 && apu_cu_addr === '0 && apu_cu_data[1] === 1'b1) begin
        apu_shader_starts++;
    end
end

// Rising edges of the interrupt of the APU
int apu_irq_edges = 0;
always @(posedge apu_irq) begin
    apu_irq_edges++;
end

// Waits until the interrupt of the APU has risen edges times in all, for at
// most timeout: ok is 0 if it has not
task automatic apu_wait_irq(input int edges, input time timeout, output bit ok);
    time deadline;
    deadline = $time + timeout;
    while (apu_irq_edges < edges && $time < deadline) begin
        @(posedge apu_clk);
    end
    ok = apu_irq_edges >= edges;
endtask

// Starts the shader at address addr with the handshake of apu.h: wait until
// the APU is idle, set START with the address, wait until the APU is busy,
// clear START. ok is 0 if the APU did not become busy within timeout.
// Warns if the shader ran more than once: a shader that ends before START is
// cleared is started again by the CU.
task automatic apu_start_shader(input int addr, input time timeout, output bit ok);
    apu_start_shader_flags(addr, 32'h0, timeout, ok);
endtask

// apu_start_shader with flags in the control word, such as APU_CONTROL_STEREO
task automatic apu_start_shader_flags(input int addr, input logic [31:0] flags, input time timeout, output bit ok);
    logic [31:0] status;
    time deadline;
    int starts;
    apu_wait_idle(timeout, ok);
    starts = apu_shader_starts;
    if (!ok) begin
        return;
    end
    apu_write(APU_CONTROL, (addr << APU_CONTROL_ADDR_SHIFT) | flags | APU_CONTROL_START);
    deadline = $time + timeout;
    apu_read(APU_STATUS, status);
    while ((status & APU_STATUS_BUSY) == 0 && $time < deadline) begin
        apu_read(APU_STATUS, status);
    end
    ok = (status & APU_STATUS_BUSY) != 0;
    apu_write(APU_CONTROL, (addr << APU_CONTROL_ADDR_SHIFT) | flags);
    // The CU may still read the old control word for a couple of cycles
    repeat (2) @(posedge apu_clk);
    if (apu_shader_starts - starts > 1) begin
        warn($sformatf("the shader at %0d ran %0d times, it ended before START was cleared", addr, apu_shader_starts - starts));
    end
endtask

// The a-ram: 4 BRAMs of 32-bit words, 2 samples in each word, the first in
// bits 15:0. A row is one word of each BRAM, so 4 words or 8 samples: row r
// holds the samples 8r to 8r+7, 8r and 8r+1 in aram_bram0, 8r+2 and 8r+3 in
// aram_bram1, and so on. Buffer starts are rows, lengths are words.
localparam int APU_ARAM_ROW_WORDS = 4;
localparam int APU_ARAM_ROW_SAMPLES = 8;

// The path of the behavioral model of the Block Memory Generator inside each
// BRAM of the a-ram: it depends on the version of the IP, blk_mem_gen_v8_4_11
// in Vivado 2025.1
`define APU_ARAM_MODEL inst.native_mem_module.blk_mem_gen_v8_4_11_inst

// Reads the word of a BRAM of the a-ram at a row, from the memory array of
// its simulation model
function automatic logic [31:0] aram_word(input int bram, input int row);
    case (bram)
        0: return `APU_CORE.aram_bram0_inst.`APU_ARAM_MODEL.memory[row];
        1: return `APU_CORE.aram_bram1_inst.`APU_ARAM_MODEL.memory[row];
        2: return `APU_CORE.aram_bram2_inst.`APU_ARAM_MODEL.memory[row];
        default: return `APU_CORE.aram_bram3_inst.`APU_ARAM_MODEL.memory[row];
    endcase
endfunction

// Reads sample number n of the a-ram, counted from sample 0 of row 0
function automatic logic [15:0] aram_sample(input int n);
    logic [31:0] word;
    word = aram_word((n % APU_ARAM_ROW_SAMPLES) / 2, n / APU_ARAM_ROW_SAMPLES);
    if (n % 2 == 0) begin
        return word[15:0];
    end
    return word[31:16];
endfunction

// Writes sample number n of the a-ram, into the memory array of the
// simulation model: for a test that needs data in the a-ram before its shader
// runs, without a second shader to put it there
task automatic aram_write_sample(input int n, input logic [15:0] value);
    int bram;
    int row;
    logic [31:0] word;
    // 1. find the word that holds the sample
    bram = (n % APU_ARAM_ROW_SAMPLES) / 2;
    row = n / APU_ARAM_ROW_SAMPLES;
    // 2. change only its half
    word = aram_word(bram, row);
    if (n % 2 == 0) begin
        word[15:0] = value;
    end else begin
        word[31:16] = value;
    end
    // 3. write the word back
    case (bram)
        0: `APU_CORE.aram_bram0_inst.`APU_ARAM_MODEL.memory[row] = word;
        1: `APU_CORE.aram_bram1_inst.`APU_ARAM_MODEL.memory[row] = word;
        2: `APU_CORE.aram_bram2_inst.`APU_ARAM_MODEL.memory[row] = word;
        default: `APU_CORE.aram_bram3_inst.`APU_ARAM_MODEL.memory[row] = word;
    endcase
endtask

`endif // APU_SVH
