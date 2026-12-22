# OREMO patched and updated for Linux and macOS

OREMO belongs to nwp8861. This project is not affiliated with them.

Since support for UTAU tools is pretty scarce and unpolished on non-Windows systems, this is a fork of the original program with patches applied.

Windows compilation and korede was not tested fully.

## Notable changes

- The audio backend was replaced with PortAudio, as it was readily-available in the program's code but never used.
- Snack was removed as a dependency, and any functions that used it have been ported platform-agnostically.
- Unfortunately, the AMDF pitch algorithm was removed because of the difficulty in porting it (it's not the default anyway).
- Added a different implementation of updating the waveform/F0/Power/Spectrogram during recording, which wouldn't work on non-Windows systems for whatever reason.
- Removed the `foreach` loop that would cancel all callbacks when stopping playback.
- UI display name and the app's icon were changed to MacaronOREMO to distinguish it from the official.
- Various safeguards, for example: checking if the supplied files are valid, cleanup when the app closes, better handling of temporary recording WAVs, check if the microphone exists, and correct WAV chunk calculation.
- Improvements to the auto OTO tool, fixing crashes when it tries to divide by 0, improving MFCC, and fixing sample rate mismatches.
- Memory allocation optimization.

While the auto OTO tool was updated with a better implementation, it still writes parameters incorrectly due to the differing characteristics of the human voice, so it's best to learn to OTO or commission someone to do it for you. 

## Differences
- The app now writes to `Documents/OREMO`, as the dependencies are bundled in the .app file, while oremo-init.tcl is found in `~/Library/Application Support/OREMO`.

## Building instructions

Assuming you have already done `git clone && cd macaronoremo`:

### macOS

You can grab the pre-built app from the Releases page on the right side. In case it won't open, open Terminal and run `xattr -r -d com.apple.quarantine /Applications/MacaronOREMO.app`.

```sh
xcode-select --install  # skip if you already have the Xcode Command Line Tools
make app                # builds dependencies then creates ./MacaronOREMO.app
```

If you want a universal binary, you can also do `make ARCHS="arm64 x86_64" app`.

### Linux

```sh
sudo apt install build-essential curl libasound2-dev                  # or your distro's equivalent
sudo apt install libx11-dev libxft-dev libxss-dev libfontconfig1-dev  # only if you want 'make runtime'
make                    # builds the helper programs into ./tools 
make runtime            # builds tcl/tk
make install-desktop    # optional: DE integration
./oremo                 # start OREMO
```
