#include "wavio.h"
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <math.h>

static uint32_t rd32(const unsigned char *p){ return p[0]|(p[1]<<8)|(p[2]<<16)|((uint32_t)p[3]<<24); }
static uint16_t rd16(const unsigned char *p){ return (uint16_t)(p[0]|(p[1]<<8)); }
static void wr32(unsigned char *p, uint32_t v){ p[0]=v;p[1]=v>>8;p[2]=v>>16;p[3]=v>>24; }
static void wr16(unsigned char *p, uint16_t v){ p[0]=v;p[1]=v>>8; }

static void seterr(char *e, size_t n, const char *m){ if (e && n) { strncpy(e, m, n-1); e[n-1]=0; } }

int wav_read(const char *path, Wav *w, char *err, size_t errlen)
{
  FILE *fp; unsigned char *buf; long sz, pos; int tag=0, ch=0, rate=0, bits=0;
  long dataoff=-1, datalen=0; long i;
  memset(w, 0, sizeof(*w));
  fp = fopen(path, "rb");
  if (!fp) { seterr(err, errlen, "can not open wav file"); return 1; }
  fseek(fp, 0, SEEK_END); sz = ftell(fp); fseek(fp, 0, SEEK_SET);
  if (sz < 44) { fclose(fp); seterr(err, errlen, "file too small"); return 1; }
  buf = (unsigned char *) malloc(sz);
  if (!buf || fread(buf, 1, sz, fp) != (size_t) sz) { fclose(fp); free(buf); seterr(err, errlen, "read error"); return 1; }
  fclose(fp);
  if (memcmp(buf, "RIFF", 4) || memcmp(buf+8, "WAVE", 4)) { free(buf); seterr(err, errlen, "not a RIFF/WAVE file"); return 1; }
  pos = 12;
  while (pos + 8 <= sz) {
    uint32_t cl = rd32(buf+pos+4); const unsigned char *c = buf+pos+8;
    if (!memcmp(buf+pos, "fmt ", 4) && pos+8+16 <= sz) {
      tag = rd16(c); ch = rd16(c+2); rate = (int) rd32(c+4); bits = rd16(c+14);
      if (tag == 0xFFFE && cl >= 26 && pos + 8 + 26 <= sz) tag = rd16(c+24);
    } else if (!memcmp(buf+pos, "data", 4)) {
      dataoff = pos + 8; datalen = cl;
      if (datalen <= 0 || dataoff + datalen > sz) datalen = sz - dataoff;   /* streamed/truncated */
      break;
    }
    if ((uint64_t) pos + 8 + (uint64_t) cl + (cl & 1) > (uint64_t) sz) break;
    pos += 8 + (long) cl + (cl & 1);
  }
  if (dataoff < 0 || ch <= 0 || rate <= 0) { free(buf); seterr(err, errlen, "bad wav header"); return 1; }
  if (!((tag == 1 && (bits == 8 || bits == 16 || bits == 24 || bits == 32)) || (tag == 3 && (bits == 32 || bits == 64)))) {
    free(buf); seterr(err, errlen, "unsupported wav encoding"); return 1;
  }
  w->channels = ch; w->rate = rate; w->bits = bits; w->isfloat = (tag == 3);
  w->frames = datalen / ((bits/8) * ch);
  w->data = (float *) malloc(sizeof(float) * (w->frames * ch + 1));
  if (!w->data) { free(buf); seterr(err, errlen, "out of memory"); return 1; }
  {
    const unsigned char *d = buf + dataoff; long n = w->frames * ch;
    for (i = 0; i < n; i++) {
      float v;
      switch (bits) {
        case 8:  v = ((int) d[i] - 128) / 128.0f; break;
        case 16: v = (int16_t) rd16(d + 2*i) / 32768.0f; break;
        case 24: { int32_t s = d[3*i] | (d[3*i+1]<<8) | (d[3*i+2]<<16); if (s & 0x800000) s |= ~0xFFFFFF; v = s / 8388608.0f; } break;
        default:
          if (tag == 3 && bits == 32) { uint32_t u = rd32(d + 4*i); float f; memcpy(&f, &u, 4); v = f; }
          else if (tag == 3) { uint64_t u = (uint64_t) rd32(d+8*i) | ((uint64_t) rd32(d+8*i+4) << 32); double f; memcpy(&f, &u, 8); v = (float) f; }
          else v = (int32_t) rd32(d + 4*i) / 2147483648.0f;
      }
      w->data[i] = v;
    }
  }
  free(buf);
  return 0;
}

void wav_free(Wav *w){ free(w->data); w->data = NULL; }

const char *wav_encoding_name(const Wav *w)
{
  if (w->isfloat) return "Float";
  switch (w->bits) { case 8: return "Lin8offset"; case 24: return "Lin24"; case 32: return "Lin32"; default: return "Lin16"; }
}

static void put_header(unsigned char *h, int ch, int rate, int bits, int isfloat, uint32_t datalen)
{
  memcpy(h, "RIFF", 4); wr32(h+4, 36 + datalen); memcpy(h+8, "WAVEfmt ", 8); wr32(h+16, 16);
  wr16(h+20, isfloat ? 3 : 1); wr16(h+22, ch); wr32(h+24, rate); wr32(h+28, rate * ch * (bits/8));
  wr16(h+32, ch * (bits/8)); wr16(h+34, bits); memcpy(h+36, "data", 4); wr32(h+40, datalen);
}

static long encode(unsigned char *o, const float *x, long n, int bits, int isfloat)
{
  long i;
  for (i = 0; i < n; i++) {
    float v = x[i];
    if (isfloat) { uint32_t u; memcpy(&u, &v, 4); wr32(o + 4*i, u); continue; }
    if (v > 1.0f) v = 1.0f;
    if (v < -1.0f) v = -1.0f;
    switch (bits) {
      case 16: { double s = floor(v * 32768.0 + 0.5); if (s > 32767) s = 32767; wr16(o + 2*i, (uint16_t)(int16_t) s); } break;
      case 24: { double s = floor(v * 8388608.0 + 0.5); int32_t k; if (s > 8388607) s = 8388607; k = (int32_t) s; o[3*i]=k; o[3*i+1]=k>>8; o[3*i+2]=k>>16; } break;
      default: { double s = floor(v * 2147483648.0 + 0.5); if (s > 2147483647.0) s = 2147483647.0; wr32(o + 4*i, (uint32_t)(int32_t) s); }
    }
  }
  return n * (isfloat ? 4 : bits/8);
}

int wavw_open(WavWriter *w, const char *path, int channels, int rate, int bits, int isfloat)
{
  unsigned char h[44];
  memset(w, 0, sizeof(*w));
  if (isfloat) bits = 32;
  w->fp = fopen(path, "wb");
  if (!w->fp) return 1;
  w->channels = channels; w->rate = rate; w->bits = bits; w->isfloat = isfloat;
  put_header(h, channels, rate, bits, isfloat, 0);
  if (fwrite(h, 1, 44, w->fp) != 44) { fclose(w->fp); w->fp = NULL; return 1; }
  return 0;
}

int wavw_write(WavWriter *w, const float *x, long frames)
{
  long n = frames * w->channels, bytes; unsigned char *o;
  if (!w->fp) return 1;
  o = (unsigned char *) malloc(n * 4 + 4);
  if (!o) return 1;
  bytes = encode(o, x, n, w->bits, w->isfloat);
  if (fwrite(o, 1, bytes, w->fp) != (size_t) bytes) { free(o); return 1; }
  free(o); w->frames += frames;
  return 0;
}

int wavw_snapshot(WavWriter *w)
{
  unsigned char h[44]; uint32_t dl; long end;
  if (!w->fp) return 1;
  if (fflush(w->fp)) return 1;
  end = ftell(w->fp);
  if (end < 44 || fseek(w->fp, 0, SEEK_SET)) return 1;
  dl = (uint32_t)(w->frames * w->channels * (w->bits/8));
  put_header(h, w->channels, w->rate, w->bits, w->isfloat, dl);
  if (fwrite(h, 1, 44, w->fp) != 44 || fflush(w->fp)) {
    (void) fseek(w->fp, end, SEEK_SET);
    return 1;
  }
  return fseek(w->fp, end, SEEK_SET) ? 1 : 0;
}

int wavw_close(WavWriter *w)
{
  unsigned char h[44]; uint32_t dl;
  if (!w->fp) return 1;
  dl = (uint32_t)(w->frames * w->channels * (w->bits/8));
  put_header(h, w->channels, w->rate, w->bits, w->isfloat, dl);
  fseek(w->fp, 0, SEEK_SET);
  fwrite(h, 1, 44, w->fp);
  { int r = fclose(w->fp); w->fp = NULL; return r; }
}

int wav_write(const char *path, const float *data, long frames, int channels, int rate, int bits, int isfloat)
{
  WavWriter w;
  if (wavw_open(&w, path, channels, rate, bits, isfloat)) return 1;
  if (wavw_write(&w, data, frames)) { fclose(w.fp); return 1; }
  return wavw_close(&w);
}
