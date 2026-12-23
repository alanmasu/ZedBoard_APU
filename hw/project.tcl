# Project configuration. Only plain `set` commands: every script in
# hw/scripts sources this file, nothing else parses it.

set project_name    my_project

# FPGA part and, optionally, board part: set for the ZedBoard, the board of
# the example. The board part needs the Digilent board files; leave it empty
# when no board files are used. List the installed ones with
# `get_board_parts` in the Vivado Tcl console.
set part            xc7z020clg484-1
set board_part      digilentinc.com:zedboard:part0:1.1

set target_language Verilog

# Vendor field of the VLNV of the IPs packaged in hw/ip/.
set ip_vendor       example.com

# Top module. Leave empty to use the wrapper of the first block design.
set top             ""

# Parallel jobs for synthesis and implementation runs.
set jobs            4

# Oldest Vivado this template supports. The version actually used is pinned
# in hw/VIVADO_VERSION when the project is created for the first time.
set vivado_min      2019.2

# prj::sim_all (make sim_all): a regular expression that matches the lines
# the testbenches of the product print for each test, for example
# {^(Note: )?Test|: (OK|FAILED)} for lines such as "Test #1: OK" of a
# SystemVerilog testbench and "Note: Test 1 OK" of a VHDL report. When it
# is set, prj::sim_all also writes, for each
# simulation set, only these lines of its log, to compare two runs test by
# test. Empty: only the whole logs.
set sim_result_lines ""
