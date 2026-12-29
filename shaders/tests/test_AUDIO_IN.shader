# Reads the waiting grain of the codec into the a-ram, left channel then right
# Testbench APU_tb and the board test suite: it clears NEW_GRAIN, so that the next grain raises the interrupt again.

.param BUF_START
.param BUF_LEN

AUDIO_IN {
    buffer_start_reg=BUF_START
    buffer_length_reg=BUF_LEN
    operation_start_reg=BUF_START
    operation_length_reg=BUF_LEN
}

STOP
