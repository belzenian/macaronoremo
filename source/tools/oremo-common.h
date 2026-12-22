// Shared code for oremo-player / oremo-recorder (PortAudio based, POSIX).
// Protocol: one command per line on stdin; every reply on stdout is wrapped
// as "resultBegin\n...\nresultEnd\n" so stray library output is ignored.
#ifndef OREMO_COMMON_H
#define OREMO_COMMON_H
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <atomic>
#include <thread>
#include <mutex>
#include <portaudio.h>
#include "wavio.h"

#define STATUS_STOP 0
#define STATUS_REC  1
#define STATUS_PLAY 2

struct SND {
  int  mode;                       // STATUS_REC or STATUS_PLAY (what this process does)
  std::atomic<int> status;         // 0=stopped 1=recording 2=playing
  // wav side
  Wav  wav; bool haveWav;
  WavWriter ww; int outBits, outFloat;
  char outPath[4096];
  std::atomic<long> playFrame, startFrame, endFrame;   // endFrame 0 = to end of file
  std::atomic<bool> loop;           // (atomics: the audio thread reads them while a seek rewrites them)
  std::atomic<bool> live;           // a stream is open and its callback has not finished
  std::atomic<long> grace;          // frames of silence still to emit after the end (keeps the stream reusable)
  std::mutex m;                     // serialises 'end of region' decisions against a seek
  // PortAudio side
  PaStream *st;
  PaStreamParameters param;
  int  sampleRate;
  unsigned long frameSize;
  // fake backend (OREMO_FAKE_AUDIO=1): a real-time paced thread instead of a device
  bool fake;
  std::atomic<bool> fakeRun;
  std::thread *fakeThread;
};

typedef int (*StreamCb)(const void *, void *, unsigned long, const PaStreamCallbackTimeInfo *, PaStreamCallbackFlags, void *);

bool fakeAudio();
int  initSnd(SND *, int mode);
int  getDefaultDevice(int mode);
void getDevList(int mode);
int  testDevice(SND *, const char *command, int show, int mode);
int  openStream(SND *, StreamCb cb);      // opens + starts; 0 = ok (prints error and returns 1)
void closeStream(SND *);
int  stopSnd(SND *);
void myExit(SND *);
void statusSnd(SND *);
void version(const char *appname, const char *ver);
void reply(const char *fmt, ...);          // wraps text in resultBegin/resultEnd
const char *argAfterCommand(const char *line);   // text after the first word, trimmed
#endif
