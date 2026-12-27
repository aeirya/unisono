#ifndef UNISONO_CORE_H
#define UNISONO_CORE_H
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
typedef struct { double rms_dbfs; double peak_dbfs; int32_t range; } UnisonoInputLevel;
bool unisono_estimate_pitch(const float *samples, size_t count, double sample_rate, double *frequency_out, double *confidence_out);
bool unisono_input_level(const float *samples, size_t count, UnisonoInputLevel *output);
bool unisono_pitch_note(double frequency, int32_t *midi_out, double *cents_out);
#endif
