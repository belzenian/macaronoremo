/* oremo-dsp: signal-analysis helper that replaces the non-audio parts of
 * Snack (pitch, power, spectrogram, waveform peaks, filters, tuning-fork
 * synthesis).  Pitch is the ESPS get_f0 tracker and power/spectrogram follow
 * Snack's formulas so results match the original OREMO.
 *
 * usage: oremo-dsp <command> <args...>     (see usage() below)
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <math.h>
#include "../wavio.h"
#include "esps_f0.h"

int esps_run(const float *samples, long nsamples, double sf, F0_params *par,
             long startpos, long endpos, float **out);

#define PI 3.14159265358979323846
#define SCALE16 32768.0f

static void die(const char *m){ fprintf(stderr, "oremo-dsp: %s\n", m); exit(2); }

static void usage(void)
{
  fprintf(stderr,
   "usage: oremo-dsp info IN\n"
   "       oremo-dsp convert IN OUT [--mono] [--rate R]\n"
   "       oremo-dsp filter IN OUT (--map F | --iir \"b0 b1..\" \"a0 a1..\")\n"
   "       oremo-dsp pitch IN [--start N --end N --framelength S --windowlength S --maxpitch F --minpitch F --normalize]\n"
   "       oremo-dsp power IN [--start N --end N --framelength S --windowlength N --windowtype T --preemph P]\n"
   "       oremo-dsp peaks IN --pps P --width W\n"
   "       oremo-dsp spec IN --width W --height H --pps P [--fftlen N --winlen N --window T --topfr F\n"
   "                       --contrast C --brightness B --preemph P --cmap c1,c2,...]\n"
   "       oremo-dsp synth OUT --freq F --vol V [--shape S --type triangle|sine --rate R\n"
   "                       --formants f:bw,f:bw --loop | --samples N]\n");
  exit(2);
}

/* ---- option helpers ---- */
static int ac; static char **av;
static const char *opt(const char *name, const char *def)
{
  int i; for (i = 3; i < ac - 0; i++) if (!strcmp(av[i], name) && i + 1 < ac) return av[i+1];
  return def;
}
static int flag(const char *name){ int i; for (i = 3; i < ac; i++) if (!strcmp(av[i], name)) return 1; return 0; }
static double optd(const char *n, double d){ const char *s = opt(n, NULL); return s ? atof(s) : d; }
static long   optl(const char *n, long d){ const char *s = opt(n, NULL); return s ? atol(s) : d; }

/* ---- loading: mono mix in 16-bit scale ---- */
static Wav W;
static float *mono = NULL;     /* mono mix, 16-bit scale */
static void load(const char *path)
{
  char e[128]; long i; int c;
  if (wav_read(path, &W, e, sizeof e)) { fprintf(stderr, "oremo-dsp: %s: %s\n", path, e); exit(1); }
  mono = (float *) malloc(sizeof(float) * (W.frames + 1));
  for (i = 0; i < W.frames; i++) {
    double s = 0; for (c = 0; c < W.channels; c++) s += W.data[i*W.channels + c];
    mono[i] = (float)(s / W.channels) * SCALE16;
  }
}

/* ---- FFT (radix-2, in place) ---- */
static void fft(double *re, double *im, int n)
{
  int i, j = 0, k, m;
  for (i = 1; i < n; i++) {
    int bit = n >> 1;
    for (; j & bit; bit >>= 1) j ^= bit;
    j ^= bit;
    if (i < j) { double t = re[i]; re[i] = re[j]; re[j] = t; t = im[i]; im[i] = im[j]; im[j] = t; }
  }
  for (m = 2; m <= n; m <<= 1) {
    double ang = -2.0 * PI / m, wr = cos(ang), wi = sin(ang);
    for (k = 0; k < n; k += m) {
      double cr = 1, ci = 0; int h = m >> 1;
      for (i = 0; i < h; i++) {
        int a = k + i, b = a + h;
        double tr = re[b]*cr - im[b]*ci, ti = re[b]*ci + im[b]*cr;
        re[b] = re[a] - tr; im[b] = im[a] - ti; re[a] += tr; im[a] += ti;
        { double t = cr*wr - ci*wi; ci = cr*wi + ci*wr; cr = t; }
      }
    }
  }
}

/* Snack_InitWindow */
static void init_window(float *win, int winlen, int fftlen, const char *type)
{
  int i;
  if (winlen < 1) winlen = 1;
  if (winlen > fftlen) winlen = fftlen;
  if (winlen == 1) { win[0] = 1.0f; }
  else if (!strcasecmp(type, "Rectangle") || !strcasecmp(type, "Rect")) { for (i = 0; i < winlen; i++) win[i] = 1.0f; }
  else if (!strcasecmp(type, "Hanning")) { for (i = 0; i < winlen; i++) win[i] = (float)(0.5 * (1.0 - cos(i * 2.0 * PI / (winlen - 1)))); }
  else if (!strcasecmp(type, "Bartlett")) {
    for (i = 0; i < winlen/2; i++) win[i] = (float)((2.0 * i) / (winlen - 1));
    for (i = winlen/2; i < winlen; i++) win[i] = (float)(2.0 * (1.0 - ((float) i / (winlen - 1))));
  } else if (!strcasecmp(type, "Blackman")) {
    for (i = 0; i < winlen; i++) win[i] = (float)(0.42 - 0.5*cos(i*2.0*PI/(winlen-1)) + 0.08*cos(i*4.0*PI/(winlen-1)));
  } else { for (i = 0; i < winlen; i++) win[i] = (float)(0.54 - 0.46 * cos(i * 2.0 * PI / (winlen - 1))); }
  for (i = winlen; i < fftlen; i++) win[i] = 0.0f;
}

static float smp(long i){ return (i < 0 || i >= W.frames) ? 0.0f : mono[i]; }

/* ---------------------------------------------------------------- commands */
static int cmd_info(void)
{
  long i, n = W.frames * W.channels; float mn = 0, mx = 0;
  int bits = W.bits;
  for (i = 0; i < n; i++) { float v = W.data[i]; if (i == 0 || v < mn) mn = v; if (i == 0 || v > mx) mx = v; }
  if (W.isfloat) printf("%ld %d %d %s %g %g\n", W.frames, W.rate, W.channels, wav_encoding_name(&W), mn * SCALE16, mx * SCALE16);
  else printf("%ld %d %d %s %d %d\n", W.frames, W.rate, W.channels, wav_encoding_name(&W),
              (int) floor(mn * SCALE16 + 0.5), (int) floor(mx * SCALE16 + 0.5));
  (void) bits;
  return 0;
}

static int cmd_convert(const char *out)
{
  float *d = W.data; long frames = W.frames; int ch = W.channels, rate = W.rate;
  float *tmp = NULL, *tmp2 = NULL; long i; int c;
  if (flag("--mono") && ch > 1) {
    tmp = (float *) malloc(sizeof(float) * (frames + 1));
    for (i = 0; i < frames; i++) { double s = 0; for (c = 0; c < ch; c++) s += d[i*ch+c]; tmp[i] = (float)(s / ch); }
    d = tmp; ch = 1;
  }
  if (opt("--rate", NULL)) {
    int nr = atoi(opt("--rate", "0")); long nf; if (nr <= 0) die("bad --rate");
    if (nr != rate) {
      double ratio = (double) rate / nr; nf = (long)(frames / ratio);
      tmp2 = (float *) malloc(sizeof(float) * (nf * ch + 1));
      for (i = 0; i < nf; i++) {
        double p = i * ratio; long i0 = (long) p; double f = p - i0;
        for (c = 0; c < ch; c++) { float a = d[i0*ch+c], b = (i0+1 < frames) ? d[(i0+1)*ch+c] : a; tmp2[i*ch+c] = (float)(a + f*(b-a)); }
      }
      d = tmp2; frames = nf; rate = nr;
    }
  }
  if (wav_write(out, d, frames, ch, rate, W.isfloat ? 32 : W.bits, W.isfloat)) die("can not write output");
  free(tmp); free(tmp2);
  return 0;
}

static double parse_list(const char *s, double *v, int max)
{
  int n = 0; char *copy = strdup(s), *p = copy, *tok;
  while ((tok = strtok(p, " ,\t")) && n < max) { v[n++] = atof(tok); p = NULL; }
  free(copy); return n;
}

static int cmd_filter(const char *out)
{
  long i, n = W.frames * W.channels; float *y = (float *) malloc(sizeof(float) * (n + 1)); int c;
  if (opt("--map", NULL)) {
    double f = atof(opt("--map", "1"));
    for (i = 0; i < n; i++) y[i] = (float)(W.data[i] * f);
  } else if (flag("--iir")) {
    double b[32], a[32]; int nb, na, k; const char *bs = NULL, *as = NULL; int idx;
    for (idx = 3; idx < ac; idx++) if (!strcmp(av[idx], "--iir") && idx + 2 < ac) { bs = av[idx+1]; as = av[idx+2]; }
    if (!bs || !as) die("--iir needs numerator and denominator");
    nb = (int) parse_list(bs, b, 32); na = (int) parse_list(as, a, 32);
    if (na < 1 || a[0] == 0) die("bad denominator");
    for (c = 0; c < W.channels; c++) {
      for (i = 0; i < W.frames; i++) {
        double acc = 0;
        for (k = 0; k < nb; k++) if (i - k >= 0) acc += b[k] * W.data[(i-k)*W.channels + c];
        for (k = 1; k < na; k++) if (i - k >= 0) acc -= a[k] * y[(i-k)*W.channels + c];
        y[i*W.channels + c] = (float)(acc / a[0]);
      }
    }
  } else die("filter: need --map or --iir");
  if (wav_write(out, y, W.frames, W.channels, W.rate, W.isfloat ? 32 : W.bits, W.isfloat)) die("can not write output");
  free(y); return 0;
}

static int cmd_pitch(void)
{
  F0_params par; float *res = NULL; int n, i;
  long start = optl("--start", 0), end = optl("--end", -1);
  if (flag("--normalize") && W.frames > 0) {
    long k; float mn = mono[0], mx = mono[0], amp;
    for (k = 1; k < W.frames; k++) {
      if (mono[k] < mn) mn = mono[k];
      if (mono[k] > mx) mx = mono[k];
    }
    amp = mx - mn;
    if (amp > 0.0f) {
      float scale = 65535.0f / amp;
      for (k = 0; k < W.frames; k++) mono[k] *= scale;
    }
  }
  memset(&par, 0, sizeof par);
  par.cand_thresh = 0.3f; par.lag_weight = 0.3f; par.freq_weight = 0.02f; par.trans_cost = 0.005f;
  par.trans_amp = 0.5f; par.trans_spec = 0.5f; par.voice_bias = 0.0f; par.double_cost = 0.35f;
  par.min_f0 = (float) optl("--minpitch", 50); par.max_f0 = (float) optl("--maxpitch", 550);
  par.frame_step = (float) optd("--framelength", 0.01); par.wind_dur = (float) optd("--windowlength", 0.0075);
  par.n_cands = 20; par.mean_f0 = 200; par.mean_f0_weight = 0.0f; par.conditioning = 0;
  n = esps_run(mono, W.frames, (double) W.rate, &par, start, end, &res);
  if (n == -2) { fprintf(stderr, "input range too small for analysis by get_f0.\n"); return 1; }
  if (n < 0) { fprintf(stderr, "invalid/inconsistent parameters -- exiting.\n"); return 1; }
  for (i = 0; i < n; i++) printf("%.9g %.9g %.9g %.9g\n", res[4*i], res[4*i+1], res[4*i+2], res[4*i+3]);
  free(res); return 0;
}

static int cmd_power(void)
{
  long start = optl("--start", 0), end = optl("--end", -1);
  int winlen = (int) optl("--windowlength", 256); double dframe = optd("--framelength", 0.01);
  float preemph = (float) optd("--preemph", 0.0); const char *wt = opt("--windowtype", "Hamming");
  float *win, *x; int framelen, n, j, i;
  if (winlen < 1) { fprintf(stderr, "-windowlength must be > 0\n"); return 1; }
  if (start < 0) start = 0;
  if (end >= W.frames - 1 || end == -1) end = W.frames - 1;
  if (start > end) return 0;
  win = (float *) calloc(winlen + 1, sizeof(float)); x = (float *) calloc(winlen + 1, sizeof(float));
  init_window(win, winlen, winlen, wt);
  framelen = (int)(dframe * W.rate);
  if (framelen < 1) framelen = 1;
  n = (int)((end - start - winlen / 2) / framelen + 1);
  if (n < 1) n = 1;
  for (j = 0; j < n; j++) {
    long p = start + (long) j * framelen - winlen / 2; int winstart = 0; float power = 0.0f;
    if (p < 0) p = 0;
    if (p < winlen / 2) winstart = (int)(winlen / 2 - p);
    for (i = winstart; i < winlen; i++) { x[i] = (float)((smp(p + 1) - preemph * smp(p)) * win[i]); p++; }
    for (i = winstart; i < winlen; i++) power += x[i] * x[i];
    if (power < 1.0f) power = 1.0f;
    printf("%.9g\n", (float)(4.34294481903251830000 * log(power / (float)(winlen - winstart))));
  }
  free(win); free(x); return 0;
}

static int cmd_peaks(void)
{
  double pps = optd("--pps", 100); long width = optl("--width", 100), x; double spp;
  if (pps <= 0 || width < 1) die("bad --pps/--width");
  spp = (double) W.rate / pps;
  for (x = 0; x < width; x++) {
    long a = (long)(x * spp), b = (long)((x + 1) * spp), i; float mn = 0, mx = 0; int first = 1;
    if (b <= a) b = a + 1;
    if (b > W.frames) b = W.frames;
    for (i = a; i < b; i++) { float v = mono[i]; if (first || v < mn) mn = v; if (first || v > mx) mx = v; first = 0; }
    printf("%d %d\n", (int) floor(mn + 0.5), (int) floor(mx + 0.5));
  }
  return 0;
}

/* colour map parsing: "#rgb" or "#rrggbb" */
static int parse_cmap(const char *s, unsigned char (*rgb)[3], int max)
{
  int n = 0; char *copy = strdup(s), *p = copy, *tok;
  while ((tok = strtok(p, ", \t\n")) && n < max) {
    unsigned v; p = NULL;
    if (tok[0] != '#') continue;
    if (strlen(tok) == 4 && sscanf(tok + 1, "%x", &v) == 1) { rgb[n][0] = ((v>>8)&15)*17; rgb[n][1] = ((v>>4)&15)*17; rgb[n][2] = (v&15)*17; n++; }
    else if (strlen(tok) == 7 && sscanf(tok + 1, "%x", &v) == 1) { rgb[n][0] = (v>>16)&255; rgb[n][1] = (v>>8)&255; rgb[n][2] = v&255; n++; }
  }
  free(copy); return n;
}

static int cmd_spec(void)
{
  int width = (int) optl("--width", 600), height = (int) optl("--height", 100);
  double pps = optd("--pps", 100); int fftlen = (int) optl("--fftlen", 512), winlen = (int) optl("--winlen", 128);
  const char *wt = opt("--window", "Hamming"); double topfr = optd("--topfr", W.rate / 2.0);
  double contrast = optd("--contrast", 0), bright = optd("--brightness", 0); float preemph = (float) optd("--preemph", 0.97);
  const char *cm = opt("--cmap", "grey");
  unsigned char (*rgb)[3] = malloc(256 * 3); int ncolors = 0, nbins, x, j, i, p2;
  double spacing, k, offset, cs; float g = 1.0f, abmax = 0; short *db; int fftmin = 10000, fftmax = -10000;
  float *win; double *re, *im; unsigned char *img; long b;
  if (width < 1 || height < 1 || pps <= 0) die("bad spec dimensions");
  if (fftlen > 65536) fftlen = 65536;
  for (p2 = 1; p2 < fftlen; p2 <<= 1) ;
  fftlen = p2; if (fftlen < 16) fftlen = 16;
  if (winlen < 1) winlen = 1;
  if (winlen > fftlen) winlen = fftlen;
  if (strcmp(cm, "grey") && strcmp(cm, "gray")) ncolors = parse_cmap(cm, rgb, 256);
  if (ncolors < 2) { ncolors = 256; for (i = 0; i < 256; i++) rgb[i][0] = rgb[i][1] = rgb[i][2] = (unsigned char)(255 - i); }
  nbins = fftlen / 2; spacing = W.rate / pps;
  for (b = 0; b < W.frames; b++) { float a = fabsf(mono[b]); if (a > abmax) abmax = a; }
  if (abmax > 0.0f && abmax < 16384.0f) g = 16384.0f / abmax;
  win = (float *) calloc(fftlen, sizeof(float)); init_window(win, winlen, fftlen, wt);
  re = (double *) malloc(sizeof(double) * fftlen); im = (double *) malloc(sizeof(double) * fftlen);
  db = (short *) malloc(sizeof(short) * (size_t) width * nbins);
  for (x = 0; x < width; x++) {
    long pos = (long)(x * spacing), p = pos - winlen / 2;
    int ok = (pos - fftlen / 2) >= 0 && (pos + fftlen - winlen / 2 + 1) < W.frames;
    if (ok) for (i = 0; i < fftlen; i++) { re[i] = (double)((smp(p + 1) - preemph * smp(p)) * win[i]) * g; im[i] = 0; p++; }
    else for (i = 0; i < fftlen; i++) { re[i] = 0; im[i] = 0; }
    fft(re, im, fftlen);
    for (i = 0; i < nbins; i++) {
      double pw = re[i]*re[i] + im[i]*im[i]; double v; short t;
      if (pw < 1.0) pw = 1.0;
      v = 4.34294481903251830000 * log(pw) - 138.308998699;
      t = (short)(v + .5);
      if (t == 0 && (int) v < -200) t = (short) fftmin;
      db[(size_t) x * nbins + i] = t;
      if (t < fftmin) fftmin = t;
      if (t > fftmax) fftmax = t;
    }
  }
  if (fftmax == fftmin) fftmax++;
  cs = (contrast > 100) ? 100 : (contrast < -100 ? -100 : contrast);
  cs = (cs >= 0) ? 2.3 + cs * 0.04 : 2.3 + cs * 0.023;
  { double bb = (bright > 100) ? 100 : (bright < -100 ? -100 : bright); offset = bb * 0.3 + 60.0 + fftmin; }
  k = cs * ncolors / (double)(fftmax - fftmin);
  img = (unsigned char *) malloc((size_t) width * height * 3 + 1);
  { double yscale = (topfr * nbins / (W.rate / 2.0)) / height;
    short *v = (short *) malloc(sizeof(short) * (nbins + 2));
    for (x = 0; x < width; x++) {
      for (i = 0; i < nbins; i++) v[i] = (short)(k * ((double) db[(size_t) x * nbins + i] - offset));
      v[nbins] = v[nbins - 1];
      for (j = 0; j < height; j++) {
        double fy = yscale * j; int iy = (int) fy, c;
        if (iy > nbins - 1) iy = nbins - 1;
        if (height <= nbins) c = v[iy]; else c = (int)(v[iy] + (fy - iy) * (v[iy+1] - v[iy]));
        if (c >= ncolors) c = ncolors - 1;
        if (c < 0) c = 0;
        { size_t o = ((size_t)(height - 1 - j) * width + x) * 3; img[o] = rgb[c][0]; img[o+1] = rgb[c][1]; img[o+2] = rgb[c][2]; }
      }
    }
    free(v); }
  printf("P6\n%d %d\n255\n", width, height); fflush(stdout);
  fwrite(img, 1, (size_t) width * height * 3, stdout);
  free(img); free(db); free(re); free(im); free(win); free(rgb);
  return 0;
}

static int cmd_synth(const char *out)
{
  double freq = optd("--freq", 440), vol = optd("--vol", 4000) / 32768.0, shape = optd("--shape", 0.01);
  int rate = (int) optl("--rate", 44100); const char *type = opt("--type", "triangle");
  const char *fm = opt("--formants", ""); double fa[8], fb[8], fc[8], mem[8][2]; int nf = 0, sine = !strcmp(type, "sine");
  long n, reps = 1, total, i; float *x, *y; int f; double ph = 0, ffreq = freq; long period;
  if (freq < 1) die("bad --freq");
  if (flag("--loop")) {
    long k = (long) floor(freq + 0.5); if (k < 1) k = 1;
    period = (long) floor(k * (double) rate / freq + 0.5);
    ffreq = k * (double) rate / period;     /* make the loop exactly periodic */
    n = period; reps = 6;
  } else { n = optl("--samples", rate); period = n; }
  { char *copy = strdup(fm), *p = copy, *tok;
    while ((tok = strtok(p, ", ")) && nf < 8) { double f1, bw; p = NULL;
      if (sscanf(tok, "%lf:%lf", &f1, &bw) == 2) {
        double t = exp(-PI * (bw / rate)); fc[nf] = -t * t; fb[nf] = 2.0 * t * cos(2 * PI * (f1 / rate)); fa[nf] = 1.0 - fb[nf] - fc[nf];
        mem[nf][0] = mem[nf][1] = 0; nf++; } }
    free(copy); }
  total = n * reps;
  x = (float *) malloc(sizeof(float) * (total + 1)); y = (float *) malloc(sizeof(float) * (total + 1));
  for (i = 0; i < total; i++) {
    double v;
    ph = fmod(ph + ffreq / rate, 1.0);
    if (sine) { double a = sin(ph * 2 * PI), b = 2 * shape - 1; a = a > b ? a : b; v = (1 - b == 0.0) ? 0.0 : vol * (a - .5 - .5 * b) / (1 - b); }
    else if (ph < shape) v = vol * (-1 + 2 * ph / shape);
    else if (ph > shape) v = vol * (1 - 2 * (ph - shape) / (1 - shape));
    else v = vol;
    for (f = 0; f < nf; f++) { double o = fa[f] * v + fb[f] * mem[f][0] + fc[f] * mem[f][1]; mem[f][1] = mem[f][0]; mem[f][0] = o; v = o; }
    x[i] = (float) v;
  }
  memcpy(y, x + (total - n), sizeof(float) * n);     /* last repetition = steady state */
  if (wav_write(out, y, n, 1, rate, 16, 0)) die("can not write output");
  printf("%ld\n", n);
  free(x); free(y); return 0;
}

int main(int argc, char **argv)
{
  const char *cmd;
  ac = argc; av = argv;
  if (argc < 3) usage();
  cmd = argv[1];
  if (!strcmp(cmd, "synth")) return cmd_synth(argv[2]);
  load(argv[2]);
  if (!strcmp(cmd, "info"))    return cmd_info();
  if (!strcmp(cmd, "convert")) { if (argc < 4) usage(); return cmd_convert(argv[3]); }
  if (!strcmp(cmd, "filter"))  { if (argc < 4) usage(); return cmd_filter(argv[3]); }
  if (!strcmp(cmd, "pitch"))   return cmd_pitch();
  if (!strcmp(cmd, "power"))   return cmd_power();
  if (!strcmp(cmd, "peaks"))   return cmd_peaks();
  if (!strcmp(cmd, "spec"))    return cmd_spec();
  usage(); return 2;
}
