# Runs every operation of the VPU once, each into its own output buffer, from the same two input buffers
# Testbench APU_tb, test 9: test_LOAD loads the two inputs first; every buffer and operation is one grain long.
# The *_START parameters are rows of the a-ram, GRAIN_LEN is in words (128 for a grain); SCALAR_MUL is Q8.8.
# Each operation reads IN1 (and IN2, or a scalar) and writes OUT_<operation>, so no operation changes the inputs of another.

.param IN1_START
.param IN2_START
.param GRAIN_LEN
.param OUT_ADD_VEC
.param OUT_SUB_VECTOR
.param OUT_MUL_VECTOR
.param OUT_MULC_VECTOR
.param OUT_ADD_SCALAR
.param OUT_SUB_SCALAR
.param OUT_MUL_SCALAR
.param SCALAR_ADD
.param SCALAR_SUB
.param SCALAR_MUL

ADD_VEC {
    output_buffer_start_reg=OUT_ADD_VEC
    output_buffer_length_reg=GRAIN_LEN
    output_operation_start_reg=OUT_ADD_VEC
    input_buffer_2_start_reg=IN2_START
    input_buffer_2_length_reg=GRAIN_LEN
    input_operation_2_start_reg=IN2_START
    input_buffer_1_start_reg=IN1_START
    input_buffer_1_length_reg=GRAIN_LEN
    input_operation_1_start_reg=IN1_START
    operation_length_reg=GRAIN_LEN
}

SUB_VECTOR {
    output_buffer_start_reg=OUT_SUB_VECTOR
    output_buffer_length_reg=GRAIN_LEN
    output_operation_start_reg=OUT_SUB_VECTOR
    input_buffer_2_start_reg=IN2_START
    input_buffer_2_length_reg=GRAIN_LEN
    input_operation_2_start_reg=IN2_START
    input_buffer_1_start_reg=IN1_START
    input_buffer_1_length_reg=GRAIN_LEN
    input_operation_1_start_reg=IN1_START
    operation_length_reg=GRAIN_LEN
}

MUL_VECTOR {
    output_buffer_start_reg=OUT_MUL_VECTOR
    output_buffer_length_reg=GRAIN_LEN
    output_operation_start_reg=OUT_MUL_VECTOR
    input_buffer_2_start_reg=IN2_START
    input_buffer_2_length_reg=GRAIN_LEN
    input_operation_2_start_reg=IN2_START
    input_buffer_1_start_reg=IN1_START
    input_buffer_1_length_reg=GRAIN_LEN
    input_operation_1_start_reg=IN1_START
    operation_length_reg=GRAIN_LEN
}

MULC_VECTOR {
    output_buffer_start_reg=OUT_MULC_VECTOR
    output_buffer_length_reg=GRAIN_LEN
    output_operation_start_reg=OUT_MULC_VECTOR
    input_buffer_2_start_reg=IN2_START
    input_buffer_2_length_reg=GRAIN_LEN
    input_operation_2_start_reg=IN2_START
    input_buffer_1_start_reg=IN1_START
    input_buffer_1_length_reg=GRAIN_LEN
    input_operation_1_start_reg=IN1_START
    operation_length_reg=GRAIN_LEN
}

ADD_SCALAR {
    output_buffer_start_reg=OUT_ADD_SCALAR
    output_buffer_length_reg=GRAIN_LEN
    output_operation_start_reg=OUT_ADD_SCALAR
    scalar_parameter_reg=SCALAR_ADD
    input_buffer_1_start_reg=IN1_START
    input_buffer_1_length_reg=GRAIN_LEN
    input_operation_1_start_reg=IN1_START
    operation_length_reg=GRAIN_LEN
}

SUB_SCALAR {
    output_buffer_start_reg=OUT_SUB_SCALAR
    output_buffer_length_reg=GRAIN_LEN
    output_operation_start_reg=OUT_SUB_SCALAR
    scalar_parameter_reg=SCALAR_SUB
    input_buffer_1_start_reg=IN1_START
    input_buffer_1_length_reg=GRAIN_LEN
    input_operation_1_start_reg=IN1_START
    operation_length_reg=GRAIN_LEN
}

MUL_SCALAR {
    output_buffer_start_reg=OUT_MUL_SCALAR
    output_buffer_length_reg=GRAIN_LEN
    output_operation_start_reg=OUT_MUL_SCALAR
    scalar_parameter_reg=SCALAR_MUL
    input_buffer_1_start_reg=IN1_START
    input_buffer_1_length_reg=GRAIN_LEN
    input_operation_1_start_reg=IN1_START
    operation_length_reg=GRAIN_LEN
}

STOP
