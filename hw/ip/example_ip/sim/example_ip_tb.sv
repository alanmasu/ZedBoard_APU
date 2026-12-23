// Testbench for example_ip, on the RTL in hdl/.
//   make sim IP=example_ip        batch, no GUI needed
//   simulation set sim_example_ip from the GUI, with waves
// The first failed assertion stops the simulation with $fatal; if all of them
// pass it prints "TEST PASSED", which is what hw::sim looks for.

`timescale 1ns / 1ps

module example_ip_tb;

    logic        clk = 1'b0;
    logic        aresetn = 1'b0;
    logic [3:0]  awaddr = '0;
    logic        awvalid = 1'b0;
    logic        awready;
    logic [31:0] wdata = '0;
    logic [3:0]  wstrb = '0;
    logic        wvalid = 1'b0;
    logic        wready;
    logic [1:0]  bresp;
    logic        bvalid;
    logic        bready = 1'b0;
    logic [3:0]  araddr = '0;
    logic        arvalid = 1'b0;
    logic        arready;
    logic [31:0] rdata;
    logic [1:0]  rresp;
    logic        rvalid;
    logic        rready = 1'b0;

    logic [31:0] value;

    always #5 clk = ~clk;

    example_ip #(
        .VERSION_MAJOR(1),
        .VERSION_MINOR(2),
        .VERSION_DEV(0),
        .BUILD_DIRTY(1),
        .BUILD_ID(32'hDEADBEEF)
    ) dut (
        .s_axi_aclk(clk),
        .s_axi_aresetn(aresetn),
        .s_axi_awaddr(awaddr),
        .s_axi_awprot(3'd0),
        .s_axi_awvalid(awvalid),
        .s_axi_awready(awready),
        .s_axi_wdata(wdata),
        .s_axi_wstrb(wstrb),
        .s_axi_wvalid(wvalid),
        .s_axi_wready(wready),
        .s_axi_bresp(bresp),
        .s_axi_bvalid(bvalid),
        .s_axi_bready(bready),
        .s_axi_araddr(araddr),
        .s_axi_arprot(3'd0),
        .s_axi_arvalid(arvalid),
        .s_axi_arready(arready),
        .s_axi_rdata(rdata),
        .s_axi_rresp(rresp),
        .s_axi_rvalid(rvalid),
        .s_axi_rready(rready)
    );

    task automatic axi_write(input logic [3:0] addr, input logic [31:0] data, input logic [3:0] strb);
        @(posedge clk);
        awaddr  <= addr;
        awvalid <= 1'b1;
        wdata   <= data;
        wstrb   <= strb;
        wvalid  <= 1'b1;
        bready  <= 1'b1;
        @(posedge clk);
        while (!(awready && wready)) begin
            @(posedge clk);
        end
        awvalid <= 1'b0;
        wvalid  <= 1'b0;
        @(posedge clk);
        while (!bvalid) begin
            @(posedge clk);
        end
        assert (bresp == 2'b00) else $fatal(1, "write to 0x%h: BRESP = %b", addr, bresp);
        bready <= 1'b0;
    endtask

    task automatic axi_read(input logic [3:0] addr, output logic [31:0] data);
        @(posedge clk);
        araddr  <= addr;
        arvalid <= 1'b1;
        rready  <= 1'b1;
        @(posedge clk);
        while (!arready) begin
            @(posedge clk);
        end
        arvalid <= 1'b0;
        @(posedge clk);
        while (!rvalid) begin
            @(posedge clk);
        end
        assert (rresp == 2'b00) else $fatal(1, "read from 0x%h: RRESP = %b", addr, rresp);
        data = rdata;
        rready <= 1'b0;
    endtask

    task automatic check(input string name, input logic [31:0] got, input logic [31:0] want);
        assert (got === want) else $fatal(1, "%s = 0x%08h, expected 0x%08h", name, got, want);
    endtask

    initial begin
        repeat (4) @(posedge clk);
        aresetn <= 1'b1;

        axi_read(4'h0, value);
        check("VERSION", value, 32'h0102_0002);
        axi_read(4'h4, value);
        check("BUILD_ID", value, 32'hDEADBEEF);

        axi_read(4'h8, value);
        check("SCRATCH after reset", value, 32'h0000_0000);
        axi_write(4'h8, 32'h1234_5678, 4'b1111);
        axi_read(4'h8, value);
        check("SCRATCH", value, 32'h1234_5678);
        axi_write(4'h8, 32'hAABB_CCDD, 4'b0101);
        axi_read(4'h8, value);
        check("SCRATCH with strobes", value, 32'h12BB_56DD);

        axi_write(4'h0, 32'hFFFF_FFFF, 4'b1111);
        axi_read(4'h0, value);
        check("VERSION is read-only", value, 32'h0102_0002);
        axi_read(4'hC, value);
        check("unmapped address", value, 32'h0000_0000);

        $display("TEST PASSED");
        $finish;
    end

endmodule
