/* Minimal WAV reader/writer shared by oremo-dsp, oremo-player and
 * oremo-recorder.  Replaces libsndfile so the helpers have no dependency
 * besides PortAudio (which is built statically by the Makefile).
 * Reads 8/16/24/32-bit PCM and 32/64-bit float; writes 16/24/32-bit PCM
 * and 32-bit float. Samples are held as interleaved floats in [-1, 1). */
#ifndef OREMO_WAVIO_H
#define OREMO_WAVIO_H
#include <stdio.h>
#ifdef __cplusplus
extern "C" {
#endif
typedef struct {
  float *data;       /* interleaved, normalised */
  long   frames;
  int    channels;
  int    rate;
  int    bits;       /* bits per sample in the file */
  int    isfloat;    /* 1 = IEEE float in file */
} Wav;

int  wav_read(const char *path, Wav *w, char *err, size_t errlen);
void wav_free(Wav *w);
int  wav_write(const char *path, const float *data, long frames, int channels,
               int rate, int bits, int isfloat);
const char *wav_encoding_name(const Wav *w);   /* Lin16, Lin24, Lin32, Float, Lin8offset */

typedef struct {
  FILE *fp; int channels, rate, bits, isfloat; long frames;
} WavWriter;
int  wavw_open(WavWriter *w, const char *path, int channels, int rate, int bits, int isfloat);
int  wavw_write(WavWriter *w, const float *interleaved, long frames);
/* Flush sample data and update the RIFF header without closing the writer. */
int  wavw_snapshot(WavWriter *w);
int  wavw_close(WavWriter *w);
#ifdef __cplusplus
}
#endif
#endif
