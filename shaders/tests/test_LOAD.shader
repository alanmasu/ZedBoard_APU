# Copies the grain the CPU wrote in param positions 0-127 into an a-ram buffer with LOAD
# Testbench APU_tb: the four parameters choose the ring buffer and the rows the grain is written to.
# BUF_START and OP_START are rows of the a-ram, BUF_LEN and OP_LEN are in words (4 in a row, 128 for a grain).

.param BUF_START
.param BUF_LEN
.param OP_START
.param OP_LEN

LOAD {
    buffer_start_reg=BUF_START
    buffer_length_reg=BUF_LEN
    operation_start_reg=OP_START
    operation_length_reg=OP_LEN
}

STOP
