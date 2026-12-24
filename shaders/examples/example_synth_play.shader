# Plays back the row synth_load.shader just wrote
# Demo firmware, Synth and Keys modes: last shader of every grain, after synth_drain and synth_load.

.param S_PLAY_START
.param S_PLAY_LEN

AUDIO_OUT {
    buffer_start_reg=S_PLAY_START
    buffer_length_reg=S_PLAY_LEN
    operation_start_reg=S_PLAY_START
    operation_length_reg=S_PLAY_LEN
}

STOP
