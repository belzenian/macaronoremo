// oremo-player: reads commands from stdin and plays a wav file with PortAudio.
//   list                      list output devices (default first)
//   set [dev [fmt [ch [rate [frames]]]]]   choose device / buffer size
//   test [dev ...]            test whether the settings are usable
//   wav <path>                load a wav file (path may contain spaces)
//   play [start [end]]        play from start to end (seconds; end 0 = to the end)
//   playF [start [end]]       same, in sample frames
//   playL                     play the whole file in a loop until "stop"
//   stop / stat (0=stopped 2=playing) / reset / ver / exit
#define APPNAME "oremo-player"
#define VERSION "2.0"
#include "oremo-common.h"
#include <math.h>

static int playCallback(const void *, void *out, unsigned long frames, const PaStreamCallbackTimeInfo *, PaStreamCallbackFlags, void *ud)
{
  SND *s = (SND *) ud; int ch = s->wav.channels; float *o = (float *) out;
  memset(o, 0, frames * ch * sizeof(float));
  if (!s->haveWav) { s->live = false; s->status = STATUS_STOP; return paComplete; }
  unsigned long done = 0;
  while (done < frames) {
    long end0 = s->endFrame; long limit = (end0 > 0 && end0 < s->wav.frames) ? end0 : s->wav.frames;
    long pf = s->playFrame; long avail = limit - pf;
    if (avail <= 0) {
      if (s->loop && limit > s->startFrame) { s->playFrame = (long) s->startFrame; continue; }
      std::lock_guard<std::mutex> lk(s->m);
      long end1 = s->endFrame; long lim1 = (end1 > 0 && end1 < s->wav.frames) ? end1 : s->wav.frames;
      if (s->playFrame < lim1) continue;                 // a seek slipped in meanwhile: keep playing
      // End of the region.  Report "stopped" right away, but keep the stream alive for a
      // moment (emitting silence): an immediate restart -- the GuideBGM loop point, where the
      // wav ends exactly at the last event -- is then a gapless seek instead of a reopen.
      if (s->status == STATUS_PLAY) { s->status = STATUS_STOP; s->grace = (long) s->sampleRate; }
      s->grace = s->grace - (long)(frames - done);
      if (s->grace > 0) return paContinue;
      s->live = false;
      return paComplete;
    }
    unsigned long n = frames - done; if ((long) n > avail) n = avail;
    memcpy(o + done * ch, s->wav.data + pf * ch, n * ch * sizeof(float));
    s->playFrame = pf + (long) n; done += n;
  }
  return paContinue;
}

static int openWav(SND *s, const char *command)
{
  char e[128]; const char *path = argAfterCommand(command);
  closeStream(s); s->status = STATUS_STOP;                // (also reaps a stream kept alive after the end)
  if (s->haveWav) { wav_free(&s->wav); s->haveWav = false; }
  if (!*path || wav_read(path, &s->wav, e, sizeof e)) { reply("error: can not open wav file (%s)", path); return 1; }
  s->haveWav = true;
  s->param.channelCount = s->wav.channels; s->sampleRate = s->wav.rate;
  { char t[64]; snprintf(t, sizeof t, "test %d 0 %d %d", s->param.device, s->wav.channels, s->wav.rate);
    if (testDevice(s, t, 0, STATUS_PLAY) != paNoError) {
      wav_free(&s->wav); s->haveWav = false;
      reply("error: the output device does not support this wav format (%d ch, %d Hz)", s->wav.channels, s->wav.rate); return 1; } }
  reply("Success"); return 0;
}

static int playStart(SND *s, const char *command, bool frames, bool loop)
{
  double a = 0, b = 0; long fa = 0, fb = 0;
  if (!s->haveWav) { reply("error: file open error"); return 1; }
  if (frames) sscanf(argAfterCommand(command), "%ld %ld", &fa, &fb);
  else { sscanf(argAfterCommand(command), "%lf %lf", &a, &b); fa = (long)(a * s->sampleRate); fb = (b > 0) ? (long)(b * s->sampleRate) : 0; }
  if (fb < 0) fb = 0;
  if (fa < 0 || fa >= s->wav.frames) { reply("error: file open error"); return 1; }
  // Stream still open (playing, or kept alive just after the end)?  Then just move the play
  // position: restarting the guide BGM at a loop point is gapless and costs no device open/close.
  {
    std::lock_guard<std::mutex> lk(s->m);
    if (s->live && (s->st || s->fakeThread)) {
      s->grace = 0; s->startFrame = fa; s->endFrame = fb; s->loop = loop; s->playFrame = fa;
      s->status = STATUS_PLAY;
      reply("Success"); return 0;
    }
  }
  closeStream(s);                                      // finish any previous stream, then open a new one
  s->playFrame = s->startFrame = fa; s->endFrame = fb; s->loop = loop;
  s->status = STATUS_PLAY;
  if (openStream(s, playCallback)) { s->status = STATUS_STOP; return 1; }
  reply("Success"); return 0;
}

static int setOutDevice(SND *s, const char *command, int show)
{
  int dev = s->param.device, fmt = 0, ch = s->param.channelCount, sr = s->sampleRate; unsigned long fs = s->frameSize;
  int n = sscanf(command, "%*s %d %d %d %d %lu", &dev, &fmt, &ch, &sr, &fs);
  if (n <= 0) { reply("dID=%d, format=%d, channel=%d, sampleRate=%d", s->param.device, 1, s->param.channelCount, s->sampleRate); return 1; }
  SND t; memcpy((void *) &t.param, &s->param, sizeof t.param); t.param.device = dev; t.param.channelCount = ch;
  t.sampleRate = sr; t.frameSize = fs;
  char tc[128]; snprintf(tc, sizeof tc, "test %d %d %d %d %lu", dev, fmt, ch, sr, fs);
  PaError err = testDevice(s, tc, 0, STATUS_PLAY);
  if (show) reply("%s", Pa_GetErrorText(err));
  if (err != paNoError) return 1;
  s->param.device = dev; s->param.channelCount = ch; s->sampleRate = sr; if (fs > 0) s->frameSize = fs;
  return 0;
}

int main()
{
  char command[8192]; static SND play;
  play.status = STATUS_STOP; memset((void *) &play.ww, 0, sizeof play.ww);
  initSnd(&play, STATUS_PLAY);
  while (fgets(command, sizeof command, stdin)) {
    size_t l = strlen(command);
    if (l && command[l-1] != '\n') { int c; while ((c = getchar()) != '\n' && c != EOF) ; }
    while (l && (command[l-1] == '\n' || command[l-1] == '\r')) command[--l] = 0;
    if      (!strncmp(command, "playF", 5)) playStart(&play, command, true, false);
    else if (!strncmp(command, "playL", 5)) playStart(&play, command, false, true);
    else if (!strncmp(command, "play", 4))  playStart(&play, command, false, false);
    else if (!strcmp(command, "stop"))      stopSnd(&play);
    else if (!strcmp(command, "list"))      getDevList(STATUS_PLAY);
    else if (!strncmp(command, "set", 3))   setOutDevice(&play, command, 1);
    else if (!strncmp(command, "test", 4))  testDevice(&play, command, 1, STATUS_PLAY);
    else if (!strncmp(command, "wav", 3))   openWav(&play, command);
    else if (!strcmp(command, "stat"))      statusSnd(&play);
    else if (!strcmp(command, "ver"))       version(APPNAME, VERSION);
    else if (!strcmp(command, "reset"))     initSnd(&play, STATUS_PLAY);
    else if (!strcmp(command, "exit"))      myExit(&play);
    else if (*command)                      reply("error: unknown command");
  }
  myExit(&play);
  return 0;
}
