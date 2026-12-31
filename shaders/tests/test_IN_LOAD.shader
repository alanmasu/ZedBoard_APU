# Reads the waiting grain of the codec with AUDIO_IN, then copies the grain of the CPU into the a-ram with LOAD
# Testbench APU_tb and the board test suite, test 14: started with the STEREO bit, it runs on both channels, so both grains of the codec are read and the next one raises the interrupt again.
# The *_START parameters are rows of the a-ram, the *_LEN ones are in words (4 in a row, 128 for a grain).

.param IN_BUF_START
.param IN_BUF_LEN
.param LOAD_BUF_START
.param LOAD_BUF_LEN
.param LOAD_OP_START
.param LOAD_OP_LEN

AUDIO_IN {
    buffer_start_reg=IN_BUF_START
    buffer_length_reg=IN_BUF_LEN
    operation_start_reg=IN_BUF_START
    operation_length_reg=IN_BUF_LEN
}

LOAD {
    buffer_start_reg=LOAD_BUF_START
    buffer_length_reg=LOAD_BUF_LEN
    operation_start_reg=LOAD_OP_START
    operation_length_reg=LOAD_OP_LEN
}

STOP
