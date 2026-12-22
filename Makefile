.DEFAULT_GOAL := all
#   make runtime       also build a private Tcl/Tk 8.6 into ./runtime (no system Tk needed)
#   make app           builds everything
#   make install-desktop  shell integration
#   make clean | distclean

UNAME_S := $(shell uname -s)
CC      ?= cc
CXX     ?= c++
OPT     ?= -O2
PA      ?= bundled
ARCHFLAGS := $(foreach a,$(ARCHS),-arch $(a))

SRC     := source/tools
TOOLS   := tools
BUILD   := build
ABS     := $(CURDIR)

# PortAudio 19.7.0 fixes
PA_NOERR := $(shell echo 'int x;' | $(CC) -Wno-error=implicit-const-int-float-conversion -x c -c - -o /dev/null 2>/dev/null && echo -Wno-error=implicit-const-int-float-conversion)

PA_VER  := 19.7.0
PA_URL  := https://github.com/PortAudio/portaudio/archive/refs/tags/v$(PA_VER).tar.gz
PA_DIR  := $(BUILD)/portaudio-$(PA_VER)

TCL_VER := 8.6.14
TCL_TAG := core-8-6-14
TCL_URL := https://github.com/tcltk/tcl/archive/refs/tags/$(TCL_TAG).tar.gz
TK_URL  := https://github.com/tcltk/tk/archive/refs/tags/$(TCL_TAG).tar.gz
RT      := $(ABS)/runtime

ifeq ($(PA),system)
  PA_CFLAGS := $(shell pkg-config --cflags portaudio-2.0)
  PA_LIBS   := $(shell pkg-config --libs portaudio-2.0)
  PA_DEP    :=
else
  PA_CFLAGS := -I$(ABS)/$(PA_DIR)/include
  PA_LIB_A  := $(ABS)/$(PA_DIR)/lib/.libs/libportaudio.a
  ifeq ($(UNAME_S),Darwin)
    PA_LIBS := $(PA_LIB_A) -framework CoreAudio -framework AudioToolbox -framework AudioUnit \
               -framework CoreFoundation -framework CoreServices
  else
    PA_LIBS := $(PA_LIB_A) -lasound -lm -lpthread -static-libstdc++ -static-libgcc
  endif
  PA_DEP := $(PA_LIB_A)
endif

CFLAGS_ALL   := $(OPT) $(ARCHFLAGS)
CXXFLAGS_ALL := $(OPT) -std=c++11 $(ARCHFLAGS) $(PA_CFLAGS)

HELPERS := $(TOOLS)/oremo-dsp $(TOOLS)/oremo-player $(TOOLS)/oremo-recorder \
           $(TOOLS)/modifyPre $(TOOLS)/wavdump
SPTK    := $(TOOLS)/frame $(TOOLS)/window $(TOOLS)/mfcc

# The source archive may contain prebuilt helpers from another OS/CPU (for
# example, arm64 Mach-O files on Linux).  Their timestamps can be newer than
# the sources, so ordinary make dependency checks would incorrectly reuse
# them.  A host/config stamp forces one native rebuild per build configuration.
empty :=
space := $(empty) $(empty)
ARCH_KEY := $(subst $(space),_,$(strip $(ARCHS)))
HOST_STAMP := $(BUILD)/toolchain-$(UNAME_S)-$(shell uname -m)-$(PA)-$(ARCH_KEY).stamp
$(HOST_STAMP): | $(BUILD)
	rm -f $(BUILD)/toolchain-*.stamp
	touch $@
$(HELPERS) $(SPTK): $(HOST_STAMP)

.PHONY: all runtime app test install-desktop clean distclean
all: $(HELPERS) $(SPTK)
	@echo "built: $(HELPERS) $(SPTK)"

$(TOOLS) $(BUILD):
	mkdir -p $@

# ---- PortAudio (static, built from source) -------------------------------
$(BUILD)/portaudio.tar.gz: | $(BUILD)
	curl -fL --retry 3 -o $@ $(PA_URL)
$(PA_LIB_A): $(BUILD)/portaudio.tar.gz
	cd $(BUILD) && tar xzf portaudio.tar.gz
ifeq ($(UNAME_S),Darwin)
	cd $(PA_DIR) && CFLAGS="$(ARCHFLAGS) -O2 $(PA_NOERR)" ./configure --disable-shared --enable-static --with-pic \
	    --disable-mac-universal >/dev/null
else
	cd $(PA_DIR) && CFLAGS="-O2 $(PA_NOERR)" ./configure --disable-shared --enable-static --with-pic \
	    --without-jack --without-oss >/dev/null
endif
	$(MAKE) -C $(PA_DIR) -j4 >/dev/null

# ---- helpers -------------------------------------------------------------
$(BUILD)/wavio.o: $(SRC)/wavio.c $(SRC)/wavio.h | $(BUILD)
	$(CC) $(CFLAGS_ALL) -std=gnu99 -c $< -o $@
$(BUILD)/oremo-common.o: $(SRC)/oremo-common.cpp $(SRC)/oremo-common.h $(PA_DEP) | $(BUILD)
	$(CXX) $(CXXFLAGS_ALL) -c $< -o $@
$(TOOLS)/oremo-player: $(SRC)/oremo-player.cpp $(BUILD)/oremo-common.o $(BUILD)/wavio.o $(PA_DEP) | $(TOOLS) $(BUILD)
	$(CXX) $(CXXFLAGS_ALL) $< $(BUILD)/oremo-common.o $(BUILD)/wavio.o $(PA_LIBS) -lpthread -o $@
$(TOOLS)/oremo-recorder: $(SRC)/oremo-recorder.cpp $(BUILD)/oremo-common.o $(BUILD)/wavio.o $(PA_DEP) | $(TOOLS)
	$(CXX) $(CXXFLAGS_ALL) $< $(BUILD)/oremo-common.o $(BUILD)/wavio.o $(PA_LIBS) -lpthread -o $@

DSP_SRC := $(SRC)/dsp/dsp.c $(SRC)/dsp/esps_f0.c $(SRC)/dsp/esps_sigproc.c $(SRC)/wavio.c
$(TOOLS)/oremo-dsp: $(DSP_SRC) $(wildcard $(SRC)/dsp/*.h) $(BUILD)/wavio.o | $(TOOLS) $(BUILD)
	$(CC) $(CFLAGS_ALL) -std=gnu89 -w -c $(SRC)/dsp/esps_f0.c      -o $(BUILD)/esps_f0.o
	$(CC) $(CFLAGS_ALL) -std=gnu89 -w -c $(SRC)/dsp/esps_sigproc.c -o $(BUILD)/esps_sigproc.o
	$(CC) $(CFLAGS_ALL) -std=gnu99 -c $(SRC)/dsp/dsp.c -o $(BUILD)/dsp.o
	$(CC) $(CFLAGS_ALL) $(BUILD)/dsp.o $(BUILD)/esps_f0.o $(BUILD)/esps_sigproc.o $(BUILD)/wavio.o -lm -o $@

$(TOOLS)/modifyPre: $(SRC)/modifyPre.c | $(TOOLS)
	$(CC) $(CFLAGS_ALL) -w $< -lm -o $@
$(TOOLS)/wavdump: $(SRC)/wavdump.c | $(TOOLS)
	$(CC) $(CFLAGS_ALL) -w $< -lm -o $@

# ---- SPTK 3.9 subset (BSD): frame / window / mfcc -------------------------
SPTKD := $(SRC)/sptk
SPTKF := $(CFLAGS_ALL) -w -DFORMAT=\"float\" -I$(SPTKD)
$(TOOLS)/frame: $(SPTKD)/bin/frame.c $(wildcard $(SPTKD)/lib/*.c) | $(TOOLS)
	$(CC) $(SPTKF) $< $(SPTKD)/lib/*.c -lm -o $@
$(TOOLS)/window: $(SPTKD)/bin/window.c $(SPTKD)/bin/_window.c $(wildcard $(SPTKD)/lib/*.c) | $(TOOLS)
	$(CC) $(SPTKF) $< $(SPTKD)/bin/_window.c $(SPTKD)/lib/*.c -lm -o $@
$(TOOLS)/mfcc: $(SPTKD)/bin/mfcc.c $(wildcard $(SPTKD)/bin/_*.c) $(wildcard $(SPTKD)/lib/*.c) | $(TOOLS)
	$(CC) $(SPTKF) $< $(SPTKD)/bin/_mfcc.c $(SPTKD)/bin/_dct.c $(SPTKD)/bin/_fftr.c $(SPTKD)/bin/_fft.c \
	    $(SPTKD)/bin/_window.c $(SPTKD)/lib/*.c -lm -o $@

# ---- private Tcl/Tk 8.6 ------------------------------------------------------
# Builds Tcl and Tk into ./runtime so no system Tcl/Tk is required.  The launcher
# ('oremo') prefers runtime/bin/wish8.6.  On Linux Tk still uses the system's X11,
# fontconfig and Xft libraries (present on every desktop).
$(BUILD)/tcl.tar.gz: | $(BUILD)
	curl -fL --retry 3 -o $@ $(TCL_URL)
$(BUILD)/tk.tar.gz: | $(BUILD)
	curl -fL --retry 3 -o $@ $(TK_URL)

ifeq ($(UNAME_S),Darwin)
TK_AQUA := --enable-aqua=yes
RPATH   :=
else
TK_AQUA :=
RPATH   := LDFLAGS='-Wl,-rpath,\$$$$ORIGIN/../lib'   # => literal \$$ORIGIN in the generated Makefiles
endif

runtime: $(RT)/bin/wish8.6
$(BUILD)/tcl.installed: $(BUILD)/tcl.tar.gz
	cd $(BUILD) && tar xzf tcl.tar.gz
	cd $(BUILD)/tcl-$(TCL_TAG)/unix && $(RPATH) CFLAGS="$(ARCHFLAGS) -O2" ./configure --prefix=$(RT) \
	    --enable-threads --enable-64bit --disable-rpath >/dev/null && $(MAKE) -j4 >/dev/null && $(MAKE) install >/dev/null
	touch $@
$(RT)/bin/wish8.6: $(BUILD)/tcl.installed $(BUILD)/tk.tar.gz
	cd $(BUILD) && tar xzf tk.tar.gz
	cd $(BUILD)/tk-$(TCL_TAG)/unix && $(RPATH) CFLAGS="$(ARCHFLAGS) -O2" ./configure --prefix=$(RT) \
	    --with-tcl=$(RT)/lib --enable-threads --enable-64bit --disable-rpath $(TK_AQUA) >/dev/null \
	    && $(MAKE) -j4 >/dev/null && $(MAKE) install >/dev/null
ifeq ($(UNAME_S),Darwin)
	# make the dylibs relocatable (resolved relative to the wish binary)
	for f in $(RT)/bin/wish8.6 $(RT)/lib/libtk8.6.dylib; do \
	  install_name_tool -change $(RT)/lib/libtcl8.6.dylib @executable_path/../lib/libtcl8.6.dylib $$f; \
	  install_name_tool -change $(RT)/lib/libtk8.6.dylib  @executable_path/../lib/libtk8.6.dylib  $$f; done || true
endif
	@echo "private Tcl/Tk installed in $(RT)"

# ---- macOS application bundle ------------------------------------------------
# MacaronOREMO.app is self-contained: Tcl/Tk, the helper programs, the application and its default data are
# all inside the bundle (nothing for the user to install or copy).  Settings go to
# ~/Library/Application Support/OREMO, recordings and lists to ~/Documents/OREMO.
app: all runtime
ifeq ($(UNAME_S),Darwin)
	sh scripts/make-app.sh
else
	@echo "'make app' is only for macOS (it needs install_name_tool and codesign)"
endif

# ---- Linux desktop launcher ------------------------------------------------------
install-desktop:
	@if [ "$(UNAME_S)" != Linux ]; then echo "'make install-desktop' is for Linux" >&2; exit 1; fi
	sh scripts/install-linux-desktop.sh

# ---- tests -----------------------------------------------------------------------
test: all
	sh tests/run.sh

clean:
	rm -rf $(BUILD)/*.o $(TOOLS)
distclean: clean
	rm -rf $(BUILD) runtime OREMO.app MacaronOREMO.app
