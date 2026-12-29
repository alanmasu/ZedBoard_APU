# FFT of a grain, then the inverse FFT of the result, to get the grain back
# Testbench APU_tb, test 12: test_LOAD loads the grain into IN_START first.
# The *_START parameters are rows of the a-ram, GRAIN_LEN and FREQ_LEN are in words: a grain of 256 samples is 128 words (2 samples a word), its spectrum 256 words (1 complex value a word).
# The direction is the forward_inverse bit (0 forward, 1 inverse): the assembler has no IFFT opcode. size_256_512=0 is a 256-point transform.
# operation_length_reg is the length of the real side in both directions: what the FFT reads and what the inverse FFT writes.

.param IN_START
.param FREQ_START
.param OUT_START
.param GRAIN_LEN
.param FREQ_LEN

FFT {
    forward_inverse=0
    size_256_512=0
    output_buffer_start_reg=FREQ_START
    output_buffer_length_reg=FREQ_LEN
    output_operation_start_reg=FREQ_START
    input_buffer_1_start_reg=IN_START
    input_buffer_1_length_reg=GRAIN_LEN
    input_operation_1_start_reg=IN_START
    operation_length_reg=GRAIN_LEN
}

FFT {
    forward_inverse=1
    size_256_512=0
    output_buffer_start_reg=OUT_START
    output_buffer_length_reg=GRAIN_LEN
    output_operation_start_reg=OUT_START
    input_buffer_1_start_reg=FREQ_START
    input_buffer_1_length_reg=FREQ_LEN
    input_operation_1_start_reg=FREQ_START
    operation_length_reg=GRAIN_LEN
}

STOP
