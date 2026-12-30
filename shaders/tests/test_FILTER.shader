# A filter in the frequency domain: FFT of a grain, product of the spectrum with a buffer of coefficients, inverse FFT
# Testbench APU_tb, test 13: test_LOAD loads the grain into IN_START and the coefficients into COEF_START first.
# The *_START parameters are rows of the a-ram, GRAIN_LEN and FREQ_LEN are in words: a grain of 256 samples is 128 words, its spectrum 256 words (1 complex value a word).
# MULC_VECTOR adds the low halves of the two words and multiplies the high halves (Q8.8).

.param IN_START
.param FREQ_START
.param COEF_START
.param FILT_START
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

MULC_VECTOR {
    output_buffer_start_reg=FILT_START
    output_buffer_length_reg=FREQ_LEN
    output_operation_start_reg=FILT_START
    input_buffer_2_start_reg=COEF_START
    input_buffer_2_length_reg=FREQ_LEN
    input_operation_2_start_reg=COEF_START
    input_buffer_1_start_reg=FREQ_START
    input_buffer_1_length_reg=FREQ_LEN
    input_operation_1_start_reg=FREQ_START
    operation_length_reg=FREQ_LEN
}

FFT {
    forward_inverse=1
    size_256_512=0
    output_buffer_start_reg=OUT_START
    output_buffer_length_reg=GRAIN_LEN
    output_operation_start_reg=OUT_START
    input_buffer_1_start_reg=FILT_START
    input_buffer_1_length_reg=FREQ_LEN
    input_operation_1_start_reg=FILT_START
    operation_length_reg=GRAIN_LEN
}

STOP
