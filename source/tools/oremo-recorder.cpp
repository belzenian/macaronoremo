// oremo-recorder: reads commands from stdin and records with PortAudio into a
// wav file.  Usage: oremo-recorder [output.wav]   (default: ./tmp.wav)
//   list / set [dev [fmt [ch [rate [frames]]]]] / test / rec / stop / stat / reset / ver / exit
// fmt uses PortAudio's numbers: 8=Int16 4=Int24 2=Int32 1=Float32.
#define APPNAME "oremo-recorder"
#define VERSION "2.0"
#include "oremo-common.h"

static int recCallback(const void *in, void *, unsigned long frames, const PaStreamCallbackTimeInfo *, PaStreamCallbackFlags, void *ud)
{
  SND *s = (SND *) ud;
  if (in) {
    std::lock_guard<std::mutex> lk(s->m);
    if (s->ww.fp) wavw_write(&s->ww, (const float *) in, (long) frames);
  }
  return paContinue;
}

static int recStart(SND *s)
{
  if (s->status) { reply("error: already recording now"); return 0; }
  if (wavw_open(&s->ww, s->outPath, s->param.channelCount, s->sampleRate, s->outBits, s->outFloat)) {
    reply("error: can not start recording (%s)", s->outPath); return 1; }
  s->status = STATUS_REC;
  if (openStream(s, recCallback)) { wavw_close(&s->ww); s->status = STATUS_STOP; return 1; }
  reply("Success"); return 0;
}

static int setInDevice(SND *s, const char *command, int show)
{
  int dev = s->param.device, fmt = 8, ch = s->param.channelCount, sr = s->sampleRate; unsigned long fs = s->frameSize;
  int n = sscanf(command, "%*s %d %d %d %d %lu", &dev, &fmt, &ch, &sr, &fs);
  if (n <= 0) { reply("dID=%d, format=%d, channel=%d, sampleRate=%d", s->param.device, s->outFloat ? 1 : (s->outBits == 16 ? 8 : s->outBits == 24 ? 4 : 2), s->param.channelCount, s->sampleRate); return 1; }
  SND t; memcpy((void *) &t.param, &s->param, sizeof t.param); t.param.device = dev; t.param.channelCount = ch; t.sampleRate = sr; t.frameSize = fs;
  char tc[128]; snprintf(tc, sizeof tc, "test %d %d %d %d %lu", dev, fmt, ch, sr, fs);
  PaError err = testDevice(s, tc, 0, STATUS_REC);
  if (show) reply("%s", Pa_GetErrorText(err));
  if (err != paNoError) return 1;
  s->param.device = dev; s->param.channelCount = ch; s->sampleRate = sr; if (fs > 0) s->frameSize = fs;
  switch (fmt) { case 4: s->outBits = 24; s->outFloat = 0; break; case 2: s->outBits = 32; s->outFloat = 0; break;
                 case 1: s->outBits = 32; s->outFloat = 1; break; default: s->outBits = 16; s->outFloat = 0; }
  return 0;
}

int main(int argc, char **argv)
{
  char command[8192]; static SND rec;
  memset((void *) &rec.ww, 0, sizeof rec.ww); rec.status = STATUS_STOP;
  snprintf(rec.outPath, sizeof rec.outPath, "%s", argc > 1 ? argv[1] : "tmp.wav");
  initSnd(&rec, STATUS_REC);
  while (fgets(command, sizeof command, stdin)) {
    size_t l = strlen(command);
    if (l && command[l-1] != '\n') { int c; while ((c = getchar()) != '\n' && c != EOF) ; }
    while (l && (command[l-1] == '\n' || command[l-1] == '\r')) command[--l] = 0;
    if      (!strcmp(command, "rec"))      recStart(&rec);
    else if (!strcmp(command, "stop"))     stopSnd(&rec);
    else if (!strcmp(command, "snapshot")) {
      std::lock_guard<std::mutex> lk(rec.m);
      if (rec.status != STATUS_REC || !rec.ww.fp) reply("error: not recording");
      else if (wavw_snapshot(&rec.ww)) reply("error: could not flush recording snapshot");
      else reply("Success");
    }
    else if (!strcmp(command, "list"))     getDevList(STATUS_REC);
    else if (!strncmp(command, "set", 3))  setInDevice(&rec, command, 1);
    else if (!strncmp(command, "test", 4)) testDevice(&rec, command, 1, STATUS_REC);
    else if (!strcmp(command, "stat"))     statusSnd(&rec);
    else if (!strcmp(command, "ver"))      version(APPNAME, VERSION);
    else if (!strcmp(command, "reset"))    initSnd(&rec, STATUS_REC);
    else if (!strcmp(command, "exit"))     myExit(&rec);
    else if (*command)                     reply("error: unknown command");
  }
  myExit(&rec);
  return 0;
}
