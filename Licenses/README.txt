Third-party code in this distribution
=====================================

OREMO itself              COPYING-OREMO.txt (GPL)

Snack 2.2.10              COPYING-snack2.2.10.txt, COPYING-snack2.2.10-BSD.txt
                          Parts of source/tools/dsp are taken from Snack:
                            esps_f0.c / esps_f0.h   ESPS get_f0 pitch tracker (jkGetF0.c/.h), driver rewritten
                            esps_sigproc.c          signal-processing routines (sigproc.c)
                          and the power / spectrogram / generator / formant formulas in dsp.c follow
                          Snack's.  source/compat/snackcompat.tcl copies Snack's Tcl menu, axis and
                          icon helpers (snack.tcl).

SPTK 3.9                  LICENSE-SPTK-3.9-BSD.txt   (frame, window, mfcc; source/tools/sptk)
PortAudio 19.7.0          LICENSE-PortAudio-19.7.0.txt   (downloaded and linked statically by 'make')
Tcl/Tk 8.6.14             LICENSE-tcl8.6.14.txt, LICENSE-tk8.6.14.txt   (downloaded and built by 'make runtime')

The Windows-only components of the original distribution (tclkit, Metakit, Vlerq, TclVFS, itcl,
Tcl Thread, zlib, libsndfile, Snack's binary) are not part of this port.
