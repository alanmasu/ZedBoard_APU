// Example AXI4-Lite peripheral with three 32-bit registers:
//   0x0  VERSION   read-only  [31:24] major, [23:16] minor,
//                             [1] build dirty, [0] development build
//   0x4  BUILD_ID  read-only  git hash of the RTL when the IP was packaged
//   0x8  SCRATCH   read/write free register, to test bus access
//
// The VERSION_* and BUILD_* parameters are set by hw/scripts/package_ip.tcl
// and hidden in the IP GUI: never set them by hand.

`timescale 1ns / 1ps

module example_ip #(
    parameter integer VERSION_MAJOR = 0,
    parameter integer VERSION_MINOR = 1,
    parameter integer VERSION_DEV   = 1,
    parameter integer BUILD_DIRTY   = 1,
    parameter [31:0]  BUILD_ID      = 32'h0000_0000
) (
    (* X_INTERFACE_INFO = "xilinx.com:signal:clock:1.0 s_axi_aclk CLK" *)
    (* X_INTERFACE_PARAMETER = "ASSOCIATED_BUSIF s_axi, ASSOCIATED_RESET s_axi_aresetn" *)
    input  wire        s_axi_aclk,
    (* X_INTERFACE_INFO = "xilinx.com:signal:reset:1.0 s_axi_aresetn RST" *)
    (* X_INTERFACE_PARAMETER = "POLARITY ACTIVE_LOW" *)
    input  wire        s_axi_aresetn,

    input  wire [3:0]  s_axi_awaddr,
    input  wire [2:0]  s_axi_awprot,
    input  wire        s_axi_awvalid,
    output reg         s_axi_awready,
    input  wire [31:0] s_axi_wdata,
    input  wire [3:0]  s_axi_wstrb,
    input  wire        s_axi_wvalid,
    output reg         s_axi_wready,
    output wire [1:0]  s_axi_bresp,
    output reg         s_axi_bvalid,
    input  wire        s_axi_bready,

    input  wire [3:0]  s_axi_araddr,
    input  wire [2:0]  s_axi_arprot,
    input  wire        s_axi_arvalid,
    output reg         s_axi_arready,
    output reg  [31:0] s_axi_rdata,
    output wire [1:0]  s_axi_rresp,
    output reg         s_axi_rvalid,
    input  wire        s_axi_rready
);

    localparam [1:0] REG_VERSION  = 2'd0;
    localparam [1:0] REG_BUILD_ID = 2'd1;
    localparam [1:0] REG_SCRATCH  = 2'd2;

    // Sized explicitly: an unsized localparam is a 32-bit integer, which
    // would take the whole width of the concatenation below.
    localparam [7:0] MAJOR = VERSION_MAJOR;
    localparam [7:0] MINOR = VERSION_MINOR;
    localparam [0:0] DEV   = VERSION_DEV;
    localparam [0:0] DIRTY = BUILD_DIRTY;

    wire [31:0] version = {MAJOR, MINOR, 14'd0, DIRTY, DEV};

    reg [31:0] scratch;
    integer    i;

    // Every response is OKAY: unmapped addresses read as zero.
    assign s_axi_bresp = 2'b00;
    assign s_axi_rresp = 2'b00;

    // Write channel. Address and data are accepted together: ready goes high
    // for one cycle once both are valid, the handshake completes in the next
    // cycle, and only then the response is raised.
    always @(posedge s_axi_aclk) begin
        if (!s_axi_aresetn) begin
            s_axi_awready <= 1'b0;
            s_axi_wready  <= 1'b0;
            s_axi_bvalid  <= 1'b0;
            scratch       <= 32'd0;
        end else begin
            s_axi_awready <= 1'b0;
            s_axi_wready  <= 1'b0;

            if (s_axi_awready && s_axi_wready) begin
                s_axi_bvalid <= 1'b1;
                if (s_axi_awaddr[3:2] == REG_SCRATCH) begin
                    for (i = 0; i < 4; i = i + 1) begin
                        if (s_axi_wstrb[i]) begin
                            scratch[i*8 +: 8] <= s_axi_wdata[i*8 +: 8];
                        end
                    end
                end
            end else if (s_axi_awvalid && s_axi_wvalid && !s_axi_bvalid) begin
                s_axi_awready <= 1'b1;
                s_axi_wready  <= 1'b1;
            end

            if (s_axi_bvalid && s_axi_bready) begin
                s_axi_bvalid <= 1'b0;
            end
        end
    end

    // Read channel, same scheme: ready for one cycle, then the data.
    always @(posedge s_axi_aclk) begin
        if (!s_axi_aresetn) begin
            s_axi_arready <= 1'b0;
            s_axi_rvalid  <= 1'b0;
            s_axi_rdata   <= 32'd0;
        end else begin
            s_axi_arready <= 1'b0;

            if (s_axi_arready) begin
                s_axi_rvalid <= 1'b1;
                case (s_axi_araddr[3:2])
                    REG_VERSION:  s_axi_rdata <= version;
                    REG_BUILD_ID: s_axi_rdata <= BUILD_ID;
                    REG_SCRATCH:  s_axi_rdata <= scratch;
                    default:      s_axi_rdata <= 32'd0;
                endcase
            end else if (s_axi_arvalid && !s_axi_rvalid) begin
                s_axi_arready <= 1'b1;
            end

            if (s_axi_rvalid && s_axi_rready) begin
                s_axi_rvalid <= 1'b0;
            end
        end
    end

endmodule
