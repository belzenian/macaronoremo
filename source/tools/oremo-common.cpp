#include "oremo-common.h"
#include <stdarg.h>
#include <string>
#include <vector>
#include <chrono>

static std::vector<float> g_fakeIn; static int g_fakeInCh = 1; static bool g_fakeInLoaded = false;
static bool g_paInitialized = false;
static PaError g_paInitError = paNoError;

bool fakeAudio(){ const char *e = getenv("OREMO_FAKE_AUDIO"); return e && *e && strcmp(e, "0"); }

void reply(const char *fmt, ...)
{
  va_list ap; printf("resultBegin\n"); va_start(ap, fmt); vprintf(fmt, ap); va_end(ap);
  printf("\nresultEnd\n"); fflush(stdout);
}

const char *argAfterCommand(const char *line)
{
  const char *p = line; while (*p && *p != ' ' && *p != '\t') p++;
  while (*p == ' ' || *p == '\t') p++;
  return p;
}

int initSnd(SND *s, int mode)
{
  if (s->status) stopSnd(s);
  if (s->haveWav) { wav_free(&s->wav); s->haveWav = false; }

  g_paInitError = paNoError;
  if (!fakeAudio()) {
    if (g_paInitialized) {
      Pa_Terminate();
      g_paInitialized = false;
    }
    g_paInitError = Pa_Initialize();
    g_paInitialized = (g_paInitError == paNoError);
  } else {
    g_paInitialized = false;
  }

  s->mode = mode; s->status = 0; s->haveWav = false; memset(&s->wav, 0, sizeof s->wav);
  s->st = NULL; s->sampleRate = 44100; s->frameSize = 1024; s->loop = false;
  s->playFrame = s->startFrame = s->endFrame = 0; s->outBits = 16; s->outFloat = 0; s->fake = fakeAudio();
  s->fakeRun = false; s->fakeThread = NULL; s->live = false; s->grace = 0;
  memset(&s->param, 0, sizeof s->param);
  s->param.sampleFormat = paFloat32; s->param.channelCount = 1;
  s->param.device = (s->fake || g_paInitialized) ? getDefaultDevice(mode) : -1;

  // Do not write to stdout here. The Tcl caller first sends "list" and
  // expects exactly one framed response to that command. An unsolicited
  // startup reply shifts every subsequent request/response pair out of sync.
  // A missing direction-specific device is represented by an empty list;
  // an initialization error is returned by getDevList().
  return s->param.device < 0 ? 1 : 0;
}

// Default device of the host (what the OS selects); fall back to the first usable one.
int getDefaultDevice(int mode)
{
  if (fakeAudio()) return 0;
  if (!g_paInitialized) return -1;

  PaDeviceIndex d = (mode == STATUS_REC) ? Pa_GetDefaultInputDevice() : Pa_GetDefaultOutputDevice();
  if (d != paNoDevice && d >= 0) return d;
  int n = Pa_GetDeviceCount();
  if (n < 0) return -1;
  for (int i = 0; i < n; i++) {
    const PaDeviceInfo *di = Pa_GetDeviceInfo(i);
    if (!di) continue;
    if (mode == STATUS_REC ? di->maxInputChannels > 0 : di->maxOutputChannels > 0) return i;
  }
  return -1;
}

// One device per line, default device first. "N: name, API=xxx".
// This is the first protocol response after helper startup.
void getDevList(int mode)
{
  if (fakeAudio()) {
    reply("0: Fake audio device, API=fake");
    return;
  }
  if (!g_paInitialized) {
    if (g_paInitError != paNoError)
      reply("error: Pa_Initialize(), %s", Pa_GetErrorText(g_paInitError));
    else
      reply("error: PortAudio is not initialized");
    return;
  }

  int n = Pa_GetDeviceCount();
  if (n < 0) {
    reply("error: Pa_GetDeviceCount(), %s", Pa_GetErrorText((PaError)n));
    return;
  }

  int def = getDefaultDevice(mode);
  printf("resultBegin\n");
  for (int pass = 0; pass < 2; pass++) {
    for (int i = 0; i < n; i++) {
      const PaDeviceInfo *di = Pa_GetDeviceInfo(i);
      if (!di) continue;
      if (!(mode == STATUS_REC ? di->maxInputChannels > 0 : di->maxOutputChannels > 0)) continue;
      if ((pass == 0) != (i == def)) continue;
      const PaHostApiInfo *api = Pa_GetHostApiInfo(di->hostApi);
      printf("%d: %s, API=%s\n", i, di->name ? di->name : "(unnamed)", api && api->name ? api->name : "unknown");
    }
  }
  printf("resultEnd\n"); fflush(stdout);
}

// "test [dev [fmt [channels [rate [frame]]]]]"  (fmt is accepted but ignored)
int testDevice(SND *s, const char *command, int show, int mode)
{
  SND t; PaError err;
  memcpy((void *) &t.param, &s->param, sizeof t.param); t.sampleRate = s->sampleRate; t.frameSize = s->frameSize;
  int fmt;
  sscanf(command, "%*s %d %d %d %d %lu", &t.param.device, &fmt, &t.param.channelCount, &t.sampleRate, &t.frameSize);
  if (fakeAudio()) err = paNoError;
  else if (!g_paInitialized) err = g_paInitError != paNoError ? g_paInitError : paNotInitialized;
  else if (mode == STATUS_REC) err = Pa_IsFormatSupported(&t.param, NULL, t.sampleRate);
  else err = Pa_IsFormatSupported(NULL, &t.param, t.sampleRate);
  if (show) reply("%s", Pa_GetErrorText(err));
  return err;
}

// ---- fake backend -------------------------------------------------------
static void loadFakeInput()
{
  if (g_fakeInLoaded) return; g_fakeInLoaded = true;
  const char *p = getenv("OREMO_FAKE_INPUT"); if (!p || !*p) return;
  Wav w; char e[64];
  if (wav_read(p, &w, e, sizeof e)) return;
  g_fakeIn.assign(w.data, w.data + w.frames * w.channels); g_fakeInCh = w.channels; wav_free(&w);
}

static void fakeThreadMain(SND *s, StreamCb cb)
{
  loadFakeInput();
  int ch = s->param.channelCount; unsigned long fs = s->frameSize;
  std::vector<float> in(fs * ch, 0.0f), out(fs * ch, 0.0f);
  size_t pos = 0; auto next = std::chrono::steady_clock::now();
  while (s->fakeRun) {
    if (s->mode == STATUS_REC && !g_fakeIn.empty()) {
      size_t nfr = g_fakeIn.size() / g_fakeInCh;
      for (unsigned long i = 0; i < fs; i++, pos++)
        for (int c = 0; c < ch; c++) in[i * ch + c] = g_fakeIn[(pos % nfr) * g_fakeInCh + (c < g_fakeInCh ? c : 0)];
    }
    int r = cb(in.data(), out.data(), fs, NULL, 0, s);
    next += std::chrono::microseconds((long long)(fs * 1e6 / s->sampleRate));
    std::this_thread::sleep_until(next);
    if (r != paContinue) break;
  }
}

int openStream(SND *s, StreamCb cb)
{
  s->live = true;
  if (s->fake) {
    s->fakeRun = true; s->fakeThread = new std::thread(fakeThreadMain, s, cb); return 0;
  }
  if (!g_paInitialized) {
    s->live = false;
    reply("error: PortAudio is not initialized");
    return 1;
  }
  PaError err = (s->mode == STATUS_REC)
    ? Pa_OpenStream(&s->st, &s->param, NULL, s->sampleRate, s->frameSize, paNoFlag, cb, s)
    : Pa_OpenStream(&s->st, NULL, &s->param, s->sampleRate, s->frameSize, paNoFlag, cb, s);
  if (err != paNoError) { s->st = NULL; s->live = false; reply("error: Pa_OpenStream(), %s", Pa_GetErrorText(err)); return 1; }
  err = Pa_StartStream(s->st);
  if (err != paNoError) { Pa_CloseStream(s->st); s->st = NULL; s->live = false; reply("error: Pa_StartStream(), %s", Pa_GetErrorText(err)); return 1; }
  return 0;
}

// Always safe to call; also reaps streams that finished by themselves.
void closeStream(SND *s)
{
  s->live = false;
  if (s->fake) {
    s->fakeRun = false;
    if (s->fakeThread) { s->fakeThread->join(); delete s->fakeThread; s->fakeThread = NULL; }
    return;
  }
  if (s->st) { Pa_StopStream(s->st); Pa_CloseStream(s->st); s->st = NULL; }
}

// stop recording/playback.  Prints Success (or an error) like the original tool.
int stopSnd(SND *s)
{
  if (s->status == STATUS_STOP && !s->st && !s->fakeThread) { reply("error: already stopped"); return 0; }
  int wasRec = (s->mode == STATUS_REC);
  closeStream(s);
  if (wasRec && s->ww.fp && wavw_close(&s->ww)) { reply("error: File closing error."); return 1; }
  s->status = STATUS_STOP;
  reply("Success");
  return 0;
}

void myExit(SND *s)
{
  if (s->status || s->st || s->fakeThread) { closeStream(s); if (s->ww.fp) wavw_close(&s->ww); }
  if (g_paInitialized) {
    Pa_Terminate();
    g_paInitialized = false;
  }
  exit(0);
}

void statusSnd(SND *s) { reply("%d", (int) s->status); }
void version(const char *a, const char *v) { reply("%s ver. %s", a, v); }
