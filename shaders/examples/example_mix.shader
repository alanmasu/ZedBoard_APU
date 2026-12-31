# Mix: out = in * M_IN_VOLUME + file * M_FILE_VOLUME (Q8.8), in place in the row of the input
# ExampleApp, Mix mode: the only shader, started at every grain with the STEREO bit, so that the LOAD of the file grain (param offsets 0-127) does not skip the right channel.

.param M_IN_START
.param M_FILE_START
.param M_LEN
.param M_IN_VOLUME
.param M_FILE_VOLUME

AUDIO_IN {
    buffer_start_reg=M_IN_START
    buffer_length_reg=M_LEN
    operation_start_reg=M_IN_START
    operation_length_reg=M_LEN
}

LOAD {
    buffer_start_reg=M_FILE_START
    buffer_length_reg=M_LEN
    operation_start_reg=M_FILE_START
    operation_length_reg=M_LEN
}

# in = in * in volume
MUL_SCALAR {
    output_buffer_start_reg=M_IN_START
    output_buffer_length_reg=M_LEN
    output_operation_start_reg=M_IN_START
    scalar_parameter_reg=M_IN_VOLUME
    input_buffer_1_start_reg=M_IN_START
    input_buffer_1_length_reg=M_LEN
    input_operation_1_start_reg=M_IN_START
    operation_length_reg=M_LEN
}

# file = file * file volume
MUL_SCALAR {
    output_buffer_start_reg=M_FILE_START
    output_buffer_length_reg=M_LEN
    output_operation_start_reg=M_FILE_START
    scalar_parameter_reg=M_FILE_VOLUME
    input_buffer_1_start_reg=M_FILE_START
    input_buffer_1_length_reg=M_LEN
    input_operation_1_start_reg=M_FILE_START
    operation_length_reg=M_LEN
}

# in = in + file
ADD_VEC {
    output_buffer_start_reg=M_IN_START
    output_buffer_length_reg=M_LEN
    output_operation_start_reg=M_IN_START
    input_buffer_2_start_reg=M_FILE_START
    input_buffer_2_length_reg=M_LEN
    input_operation_2_start_reg=M_FILE_START
    input_buffer_1_start_reg=M_IN_START
    input_buffer_1_length_reg=M_LEN
    input_operation_1_start_reg=M_IN_START
    operation_length_reg=M_LEN
}

AUDIO_OUT {
    buffer_start_reg=M_IN_START
    buffer_length_reg=M_LEN
    operation_start_reg=M_IN_START
    operation_length_reg=M_LEN
}

STOP
