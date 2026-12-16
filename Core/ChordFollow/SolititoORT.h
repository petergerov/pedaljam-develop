#pragma once

#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct SolititoORTSession SolititoORTSession;

/// Load Solitito chord ONNX. Returns NULL on failure.
SolititoORTSession *solitito_ort_create(const char *model_path);

void solitito_ort_destroy(SolititoORTSession *session);

/// Run one window. `features` is 48×168 row-major. Outputs root(13), quality(11), pitch(12).
/// Returns 0 on success.
int solitito_ort_predict(SolititoORTSession *session,
                         const float *features,
                         float *root13,
                         float *qual11,
                         float *pitch12);

/// Spotify Basic Pitch (Apache 2.0): polyphonic note activations.
typedef struct BasicPitchORTSession BasicPitchORTSession;

/// Load the Basic Pitch ONNX (nmp.onnx). Returns NULL on failure.
BasicPitchORTSession *basicpitch_ort_create(const char *model_path);

void basicpitch_ort_destroy(BasicPitchORTSession *session);

/// Run one window: `audio` is 43844 mono samples at 22.05 kHz; `notes` receives 172 frames × 88
/// pitches (MIDI 21…108) of note activations, row-major. Returns 0 on success.
int basicpitch_ort_predict(BasicPitchORTSession *session, const float *audio, float *notes);

#ifdef __cplusplus
}
#endif
