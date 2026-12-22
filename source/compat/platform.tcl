# platform.tcl -- OS glue for the macOS / Linux port of OREMO.
# Loaded by oremo-boot.tcl (and guideBGM/korede.tcl) before anything else.

namespace eval ::platform {}
if {![info exists ::srcdir]} { set ::srcdir [file dirname [file dirname [file normalize [info script]]]] }
if {![info exists ::startupDir]} { set ::startupDir [pwd] }

set ::platform(os)  [expr {$::tcl_platform(os) eq "Darwin" ? "macos" : "linux"}]
if {[info exists ::env(OREMO_OS)] && $::env(OREMO_OS) in {macos linux}} { set ::platform(os) $::env(OREMO_OS) }   ;# (tests)
set ::platform(ws)  [tk windowingsystem]
set ::platform(topdir)   [file dirname $::srcdir]
set ::platform(toolsdir) [file join $::platform(topdir) tools]
foreach {k exe} {recorder oremo-recorder player oremo-player dsp oremo-dsp modifyPre modifyPre} {
  set ::platform($k) [file join $::platform(toolsdir) $exe]
}
# Per-process scratch directory (recordings, snapshots).  Removed on exit.
foreach d [list [expr {[info exists ::env(OREMO_TMPDIR)] ? $::env(OREMO_TMPDIR) : ""}] \
                [expr {[info exists ::env(TMPDIR)] ? $::env(TMPDIR) : ""}] /tmp] {
  if {$d ne "" && [file isdirectory $d] && [file writable $d]} { set ::platform(tmpbase) $d; break }
}
set ::platform(tmpdir) [file join $::platform(tmpbase) oremo-[pid]]
file mkdir $::platform(tmpdir)
set ::env(OREMO_SCRATCH) $::platform(tmpdir)    ;# for modifyPre
proc ::platform::cleanup {} { catch {file delete -force $::platform(tmpdir)} }
bind . <Destroy> {+if {"%W" eq "."} ::platform::cleanup}

# ------------------------------------------------------------ where things live
#   topdir   the program's own files (read-only is fine): message/, tools/, guideBGM/ ...
#            = the folder above source/; inside OREMO.app that is Contents/Resources.
#   confdir  per-user settings (oremo-init.tcl):
#              macOS  ~/Library/Application Support/OREMO      Linux  ${XDG_CONFIG_HOME:-~/.config}/oremo
#   datadir  what the user works with: reclists, typelist, recordings (result/), BGM + configs.
#            When the program folder is writable (a normal unpacked/built folder) it is the program
#            folder itself, as in the original program.  In an app bundle or any read-only install it
#            is a per-user folder (~/Documents/OREMO) that is filled with the defaults on first run.
#   OREMO_HOME=<dir> puts both below <dir> (portable use, tests).
set ::platform(bundle) [string match {*.app/Contents/Resources} $::platform(topdir)]
if {[catch {set home [file normalize ~]}] || $home eq "~"} { set home $::platform(tmpbase) }
if {[info exists ::env(OREMO_HOME)] && $::env(OREMO_HOME) ne ""} {
  set ::platform(confdir) [file join $::env(OREMO_HOME) config]
  set ::platform(datadir) [file join $::env(OREMO_HOME) data]
} else {
  if {$::platform(os) eq "macos"} {
    set ::platform(confdir) [file join $home Library {Application Support} OREMO]
  } else {
    set cfg [expr {[info exists ::env(XDG_CONFIG_HOME)] && $::env(XDG_CONFIG_HOME) ne "" ? $::env(XDG_CONFIG_HOME) : [file join $home .config]}]
    set ::platform(confdir) [file join $cfg oremo]
  }
  if {$::platform(bundle) || ![file writable $::platform(topdir)]} {
    set ::platform(datadir) [expr {[file isdirectory [file join $home Documents]] || $::platform(os) eq "macos" ? [file join $home Documents OREMO] : [file join $home OREMO]}]
  } else {
    set ::platform(datadir) $::platform(topdir)
  }
}
catch {file mkdir $::platform(confdir)}
# a settings file left in the program folder by an earlier version is adopted once
if {![file exists [file join $::platform(confdir) oremo-init.tcl]] && [file exists [file join $::platform(topdir) oremo-init.tcl]]} {
  catch {file copy [file join $::platform(topdir) oremo-init.tcl] [file join $::platform(confdir) oremo-init.tcl]}
}
# first run with a separate data folder: copy the default lists and BGM samples there (never overwrite)
if {$::platform(datadir) ne $::platform(topdir)} {
  catch {file mkdir $::platform(datadir)}
  foreach f [concat [glob -nocomplain -directory $::platform(topdir) reclist*.txt] [list [file join $::platform(topdir) typelist.txt]]] {
    set dst [file join $::platform(datadir) [file tail $f]]
    if {[file exists $f] && ![file exists $dst]} { catch {file copy $f $dst} }
  }
  if {![file exists [file join $::platform(datadir) guideBGM]]} {
    catch {file copy [file join $::platform(topdir) guideBGM] [file join $::platform(datadir) guideBGM]}
  }

  # The default comments live beside the recording output folder.  The app
  # bundle does not write there, so seed the per-user data folder once too.
  set defaultComment [file join $::platform(topdir) result OREMO-comment.txt]
  set resultDir [file join $::platform(datadir) result]
  catch {file mkdir $resultDir}
  set commentTarget [file join $resultDir OREMO-comment.txt]
  if {[file readable $defaultComment] && ![file exists $commentTarget]} {
    catch {file copy $defaultComment $commentTarget}
  }
}

# Relative paths in the original app (./tools, -d tools) assume cwd = app dir.
cd $::platform(topdir)

# Linux window/taskbar icon. macOS uses the .icns resource registered in Info.plist.
if {$::platform(os) eq "linux"} {
  set iconFile [file join $::platform(topdir) icon.png]
  if {[file readable $iconFile]} {
    if {![catch {image create photo -file $iconFile} ::platform(appIcon)]} {
      catch {wm iconphoto . -default $::platform(appIcon)}
    }
  }
}

# ------------------------------------------------------------ light appearance only (macOS)
# Dark mode is not supported by this program's colour scheme.  The app bundle also sets
# NSRequiresAquaSystemAppearance, which covers the native dialogs; this covers every Tk window.
if {$::platform(ws) eq "aqua"} {
  catch {::tk::unsupported::MacWindowStyle appearance . aqua}
  bind all <Map> {+if {"[winfo toplevel %W]" eq "%W"} { catch {::tk::unsupported::MacWindowStyle appearance %W aqua} }}
}

# Start the PortAudio helpers automatically (set to 0 to start them from the
# Audio I/O settings window only).
set ::platform(autoPortAudio) 1
set ::platform(audioInitError) ""

# ------------------------------------------------------------------ text files
# OREMO's data files (reclist, typelist, oto.ini, BGM configs ...) are Shift JIS
# (cp932) by UTAU convention, but may be UTF-8 when edited on macOS/Linux.
# Reading auto-detects; writing keeps the detected encoding, defaulting to cp932.
array set ::fileEnc {}

proc detectEncoding {bytes} {
  if {[string range $bytes 0 1] eq "\xFF\xFE"} { return unicode }          ;# UTF-16LE with BOM (Notepad "Unicode")
  if {[string range $bytes 0 2] eq "\xEF\xBB\xBF"} { return utf-8 }
  if {![regexp {[\x80-\xFF]} $bytes]} { return cp932 }       ;# plain ASCII
  if {[encoding convertto utf-8 [encoding convertfrom utf-8 $bytes]] eq $bytes} { return utf-8 }
  return cp932
}

# Read a whole file as text. Returns the decoded string.
proc readText {path} {
  set f [open $path rb]; set b [read $f]; close $f
  set enc [detectEncoding $b]
  set ::fileEnc([file normalize $path]) $enc
  if {[string range $b 0 2] eq "\xEF\xBB\xBF"} { set b [string range $b 3 end] }
  if {$enc eq "unicode"} { set b [string range $b 2 end] }
  return [encoding convertfrom $enc $b]
}

# open for text with an explicit encoding.  args: ?-encoding e? ?-translation t?
proc openText {path mode args} {
  array set o {-encoding {} -translation {}}
  array set o $args
  set key [file normalize $path]
  if {[string match r* $mode]} {
    set f [open $path rb]; set head [read $f 65536]; close $f
    set enc [detectEncoding $head]
    # a multibyte char may be cut at the 64k boundary: re-check on the whole file when needed
    if {$enc eq "cp932" && [regexp {[\x80-\xFF]} $head] && [file size $path] > 65536} { set enc [detectEncoding [readBinary $path]] }
    set ::fileEnc($key) $enc
    set fp [open $path $mode]
    fconfigure $fp -encoding $enc
    if {$enc eq "utf-8" && [string range $head 0 2] eq "\xEF\xBB\xBF"} { read $fp 1 }   ;# skip BOM
    if {$enc eq "unicode"} { read $fp 1 }                                                   ;# UTF-16 BOM = U+FEFF
  } else {
    set enc [expr {$o(-encoding) ne "" ? $o(-encoding) : [info exists ::fileEnc($key)] ? $::fileEnc($key) : "cp932"}]
    set fp [open $path $mode]
    fconfigure $fp -encoding $enc
    if {$o(-translation) ne ""} { fconfigure $fp -translation $o(-translation) }
  }
  return $fp
}
proc readBinary {path} { set f [open $path rb]; set b [read $f]; close $f; return $b }

# Write a whole text file without losing characters: keep the file's known encoding
# (default Shift JIS, which UTAU-era tools expect) unless the text does not fit, then UTF-8.
proc writeTextAuto {path text args} {
  array set o {-translation lf}
  array set o $args
  set key [file normalize $path]
  set enc [expr {[info exists ::fileEnc($key)] && $::fileEnc($key) ne "unicode" ? $::fileEnc($key) : "cp932"}]
  if {$enc ne "utf-8" && [encoding convertfrom $enc [encoding convertto $enc $text]] ne $text} { set enc utf-8 }
  if {$o(-translation) eq "crlf"} { set text [string map [list \n \r\n] $text] }
  set fp [open $path wb]
  puts -nonewline $fp [encoding convertto $enc $text]
  close $fp
  set ::fileEnc($key) $enc
}

# source a text file in the *caller's* scope (like `source`, but encoding aware)
proc sourceText {path} {
  set script [readText $path]
  uplevel 1 $script
}

# ------------------------------------------------------------------ misc glue
proc ::platform::openURL {url} {
  set cmd [expr {$::platform(os) eq "macos" ? "open" : "xdg-open"}]
  catch {exec $cmd $url &}
}

# Pick a Japanese-capable UI font that exists on this machine.
proc ::platform::pickFont {} {
  if {$::platform(os) eq "macos"} {
    set cand {"Hiragino Sans" "Hiragino Kaku Gothic ProN" "Osaka" "Helvetica"}
  } else {
    set cand {"Noto Sans CJK JP" "Noto Sans JP" "IPAexGothic" "IPAGothic" "TakaoPGothic" "VL PGothic"
              "Source Han Sans" "Droid Sans Japanese" "WenQuanYi Micro Hei" "DejaVu Sans"}
  }
  set have [font families]
  foreach f $cand { if {[lsearch -exact $have $f] >= 0} { return $f } }
  return TkDefaultFont
}

# Tk 8.6 on X11 reports the wheel as Button-4/5; give it MouseWheel semantics so
# the original <MouseWheel> bindings (incl. Control-/Shift- variants) work.
if {$::platform(ws) eq "x11"} {
  bind all <Button-4> {+event generate %W <MouseWheel> -delta  120 -state %s -x %x -y %y -rootx %X -rooty %Y}
  bind all <Button-5> {+event generate %W <MouseWheel> -delta -120 -state %s -x %x -y %y -rootx %X -rooty %Y}
  # Tk's widget classes on X11 handle the same wheel twice (Button-4/5 *and* MouseWheel).
  # Drop the legacy Button-4/5 class bindings so a notch scrolls exactly as on Windows.
  foreach cls {Listbox Text Scrollbar Spinbox Scale} {
    if {[bind $cls <MouseWheel>] eq ""} continue
    foreach seq [bind $cls] {
      if {[regexp {Button-[45]>$|<[45]>$|-[45]>$} $seq]} { bind $cls $seq {} }
    }
  }
}

# ------------------------------------------------------------ hold-to-record key
# "Hold r to record" relies on KeyPress/KeyRelease.  Windows (and Aqua) send repeated
# KeyPress events while a key is held, but X11 sends a KeyRelease+KeyPress *pair* for every
# auto-repeat, which would chop the recording into pieces.  These handlers act on a release
# only when no press follows right behind it, and ignore presses while the key is down.
array set ::recKey {down 0 timer {}}
proc ::recKeyTimerPending {} {
  expr {$::recKey(timer) ne "" && ![catch {after info $::recKey(timer)}]}
}
proc recKeyPress {} {
  if {[::recKeyTimerPending]} {                      ;# release+press pair = auto-repeat
    after cancel $::recKey(timer); set ::recKey(timer) {}
    return
  }
  if {$::recKey(timer) ne ""} { set ::recKey(timer) {}; set ::recKey(down) 0 }   ;# stale: timer was cancelled elsewhere
  if {$::recKey(down)} return                         ;# repeated press (Windows/Aqua)
  set ::recKey(down) 1
  recStart
}
proc recKeyRelease {} {
  if {!$::recKey(down) || [::recKeyTimerPending]} return
  set ::recKey(timer) [after 20 ::recKeyReleased]
}
proc ::recKeyReleased {} {
  set ::recKey(timer) {}; set ::recKey(down) 0
  recStop
}

# ------------------------------------------------------------ dynamic messages
# The original code builds messages with [eval format $t(key)].  That only displays the whole
# sentence if the message text is wrapped in escaped quotes, which just 3 of the 20 messages with
# placeholders in the English message file are -- the others lost everything after the first word
# ("Loaded", or a bare path instead of "... is saved.").  msgf substitutes $variables (and \n)
# in the caller's scope and accepts both forms.
proc msgf {s} {
  if {[string length $s] > 1 && [string index $s 0] eq "\"" && [string index $s end] eq "\""} {
    set s [string range $s 1 end-1]
  }
  uplevel 1 [list subst -nocommands $s]
}

# ------------------------------------------------------------ listing wav files
# [glob "$dir/*.wav"] treats the folder name as a pattern (a folder called "Bank [v2]" matches nothing),
# is case-sensitive and unsorted on macOS/Linux, but case-insensitive and sorted on Windows,
# which the original program was written for.  This lists the files of one folder literally, sorted,
# with the extension matched case-insensitively -- keeping only files that the program's own
# "$dir/$name.$ext" paths can open (on a case-sensitive Linux disk "A.WAV" would not be found).
proc globWavs {dir ext} {
  set out {}
  foreach f [glob -nocomplain -types f -directory $dir *] {
    if {[string match -nocase "*.$ext" $f] && [file exists "[file rootname $f].$ext"]} { lappend out $f }
  }
  return [lsort -dictionary $out]
}
