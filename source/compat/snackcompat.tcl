# snackcompat.tcl -- a small, Tcl-only stand-in for the parts of the Snack
# sound toolkit (2.2) that OREMO uses.  Snack has no macOS 64-bit audio driver
# and is not packaged on most systems, so the sound objects here are thin
# proxies over three helper programs built from source/tools:
#
#   oremo-dsp       analysis/synthesis (ESPS pitch + power ported from Snack,
#                   spectrogram, waveform peaks, filters, tuning-fork synth)
#   oremo-player    PortAudio playback        (line protocol on stdin/stdout)
#   oremo-recorder  PortAudio recording
#
# A sound object keeps a private WAV snapshot on disk plus cached metadata.
# Menu, axis and icon helpers below are copied from Snack's own Tcl library
# (Copyright (C) Kare Sjolander, KTH; see Licenses/).

package require Tk
package provide snackcompat 1.0

namespace eval snack {
  variable S                       ;# per-sound state:   S(name,field)
  variable F                       ;# filter specs:      F(name)
  variable snapRef                 ;# refcount for shared snapshot WAV paths
  array set snapRef {}
  variable audio                   ;# global audio state
  array set audio {active 0 owner {} startms 0 last 0.0 cmd {} token 0 rec {} recfile {} ingain 0 outgain 0 latency 0}
  variable seq 0
  variable pl {}                   ;# shared player channel
  variable rc {}                   ;# recorder channel
  variable menu
  variable icon
}

# ------------------------------------------------------------ plumbing
proc snack::_tool {key} {
  if {[info exists ::platform($key)]} { return $::platform($key) }
  return [file join [file dirname [file dirname [file normalize [info script]]]] tools oremo-$key]
}
proc snack::_tmp {ext} {
  variable seq
  set d [expr {[info exists ::platform(tmpdir)] ? $::platform(tmpdir) : "/tmp"}]
  file mkdir $d
  return [file join $d snack[incr seq]$ext]
}
proc snack::_exe {key} {
  set exe [_tool $key]
  if {![file executable $exe]} {
    error "helper program not found: $exe  (build it with 'make' in the OREMO folder)"
  }
  return $exe
}
# run oremo-dsp, return stdout
proc snack::_dsp {args} { return [exec [_exe dsp] {*}$args] }
# run oremo-dsp and return binary stdout
proc snack::_dspbin {args} {
  set ch [open [list | [_exe dsp] {*}$args] rb]
  set data [read $ch]
  if {[catch {close $ch} err]} { error $err }
  return $data
}

# ---- persistent helper processes (line protocol: resultBegin ... resultEnd)
proc snack::_ptx {ch line} {
  puts $ch $line; flush $ch
  set res {}; set on 0
  while 1 {
    if {[gets $ch l] < 0} { error "audio helper terminated unexpectedly" }
    set l [string trimright $l "\r"]
    if {$l eq "resultBegin"} { set on 1; continue }
    if {$l eq "resultEnd"} break
    if {$on} { lappend res $l }
  }
  return [join $res "\n"]
}
proc snack::_open {key args} {
  set ch [open [list | [_exe $key] {*}$args] r+]
  fconfigure $ch -buffering line -translation lf -encoding utf-8 -blocking 1
  return $ch
}
proc snack::_player {} {
  variable pl
  if {$pl eq "" || [catch {eof $pl} e] || $e} { set pl [_open player] }
  return $pl
}
proc snack::_shutdown {} {
  variable pl; variable rc
  foreach ch [list $pl $rc] { if {$ch ne ""} { catch {puts $ch exit; flush $ch; close $ch} } }
  set pl {}; set rc {}
}
bind . <Destroy> {+if {"%W" eq "."} snack::_shutdown}

# ------------------------------------------------------------ sounds
proc snack::sound {args} {
  variable S; variable seq
  set name {}
  if {[llength $args] && [string index [lindex $args 0] 0] ne "-"} {
    set name [lindex $args 0]; set args [lrange $args 1 end]
  }
  if {$name eq ""} { set name sound[incr seq] }
  _drop $name
  array set S [list $name,path {} $name,frames 0 $name,rate 16000 $name,channels 1 \
    $name,enc Lin16 $name,min 0 $name,max 0 $name,load {} $name,buf 0 $name,fmt WAV]
  interp alias {} $name {} ::snack::_do $name
  if {[llength $args]} { _configure $name $args }
  return $name
}
proc snack::_isReferenced {path} {
  variable S; variable snapRef
  if {[info exists snapRef($path)] && $snapRef($path) > 0} { return 1 }
  foreach k [array names S *,path] {
    if {$S($k) eq $path} { return 1 }
  }
  return 0
}
proc snack::_deleteIfUnref {path} {
  if {$path ne "" && ![_isReferenced $path]} {
    catch {file delete $path}
  }
}
proc snack::retainSnapshot {name} {
  variable S; variable snapRef
  if {![info exists S($name,path)] || $S($name,path) eq ""} { return "" }
  set p $S($name,path)
  if {[info exists snapRef($p)]} { incr snapRef($p) } else { set snapRef($p) 1 }
  return $p
}
proc snack::releaseSnapshot {path} {
  variable snapRef
  if {$path eq ""} return
  if {[info exists snapRef($path)]} {
    incr snapRef($path) -1
    if {$snapRef($path) <= 0} { unset snapRef($path) }
  }
  _deleteIfUnref $path
}
proc snack::soundInfo {name} {
  variable S
  if {![info exists S($name,frames)]} { return {0 16000 1} }
  return [list $S($name,frames) $S($name,rate) $S($name,channels)]
}
proc snack::_drop {name} {
  variable S
  if {[info exists S($name,path)]} {
    set old $S($name,path)
    foreach k [array names S $name,*] { unset S($k) }
    _deleteIfUnref $old
  }
}
proc snack::_chan {v} {
  switch -nocase -- $v { mono - 1 {return 1} stereo - 2 {return 2} default {return $v} }
}
proc snack::_configure {name opts} {
  variable S
  foreach {k v} $opts {
    switch -- $k {
      -rate - -frequency { set S($name,rate) $v }
      -channels          { set S($name,channels) [_chan $v] }
      -encoding          { set S($name,enc) $v }
      -fileformat        { set S($name,fmt) $v }
      -buffersize        { set S($name,buf) $v }
      default            { }
    }
  }
}
# refresh cached metadata from the snapshot
proc snack::_refresh {name} {
  variable S
  lassign [_dsp info $S($name,path)] fr rate ch enc mn mx
  set S($name,frames) $fr; set S($name,rate) $rate; set S($name,channels) $ch
  set S($name,enc) $enc;   set S($name,min) $mn;    set S($name,max) $mx
}
proc snack::_setdata {name file} {
  variable S
  set old $S($name,path)
  set S($name,path) $file
  if {$old ne "" && $old ne $file} { _deleteIfUnref $old }
  _refresh $name
}
proc snack::_need {name} {
  variable S
  if {$S($name,path) eq ""} { error "sound $name is empty" }
}
proc snack::_opts {spec given} {
  upvar 1 o o
  array set o $spec
  foreach {k v} $given {
    if {![info exists o($k)]} { error "bad option \"$k\"" }
    set o($k) $v
  }
}

proc snack::_do {name method args} {
  variable S; variable F
  switch -- $method {
    read {
      set f [lindex $args 0]
      if {![file readable $f]} { error "Couldn't open file \"$f\"" }
      set snap [_tmp .wav]
      file copy -force $f $snap
      if {[catch {_setdata $name $snap} err]} { catch {file delete $snap}; error "Unsupported or corrupt sound file \"$f\": $err" }
      set S($name,load) $f
      return $name
    }
    write {
      _need $name
      file copy -force $S($name,path) [lindex $args 0]
      return
    }
    length {
      array set o {-unit samples}; array set o $args
      if {[string match -nocase s* $o(-unit)] && ![string match -nocase sa* $o(-unit)]} {
        return [expr {$S($name,frames) / double($S($name,rate))}]
      }
      return $S($name,frames)
    }
    cget {
      switch -- [lindex $args 0] {
        -rate - -frequency { return $S($name,rate) }
        -channels   { return $S($name,channels) }
        -encoding   { return $S($name,enc) }
        -fileformat { return $S($name,fmt) }
        -buffersize { return $S($name,buf) }
        -load       { return $S($name,load) }
        default     { error "unknown option \"[lindex $args 0]\"" }
      }
    }
    configure { _configure $name $args; return }
    max { return $S($name,max) }
    min { return $S($name,min) }
    flush {
      set old $S($name,path)
      set S($name,path) {}; set S($name,frames) 0; set S($name,load) {}; set S($name,min) 0; set S($name,max) 0
      _deleteIfUnref $old
      return
    }
    destroy { _drop $name; interp alias {} $name {}; return }
    copy {
      set src [lindex $args 0]
      if {$S($src,path) eq ""} { $name flush; return $name }
      set snap [_tmp .wav]; file copy -force $S($src,path) $snap
      _setdata $name $snap; set S($name,load) {}
      return $name
    }
    convert {
      if {$S($name,path) eq ""} { return $name }
      array set o {-channels {} -rate {} -encoding {}}; array set o $args
      set out [_tmp .wav]; set a {}
      if {$o(-channels) ne "" && [_chan $o(-channels)] == 1} { lappend a --mono }
      if {$o(-rate) ne ""} { lappend a --rate $o(-rate) }
      _dsp convert $S($name,path) $out {*}$a
      _setdata $name $out
      return $name
    }
    filter {
      if {$S($name,path) eq ""} { return $name }
      set f [lindex $args 0]; set spec $F($f); set out [_tmp .wav]
      switch -- [lindex $spec 0] {
        iir { _dsp filter $S($name,path) $out --iir [lindex $spec 1] [lindex $spec 2] }
        map { _dsp filter $S($name,path) $out --map [lindex $spec 1] }
        default { error "unsupported filter type [lindex $spec 0]" }
      }
      _setdata $name $out
      return $name
    }
    pitch {
      if {$S($name,path) eq ""} { error "input range too small for analysis by get_f0." }
      _opts {-start 0 -end -1 -framelength 0.01 -windowlength 0.0075 -maxpitch 400 -minpitch 60 -method ESPS -progress {} -analysistype {} -normalize 0} $args
      if {$o(-progress) ne ""} { uplevel #0 [linsert $o(-progress) end "Computing pitch" 0.0] }
      set cmd [list pitch $S($name,path) --start $o(-start) --end $o(-end) --framelength $o(-framelength) \
                 --windowlength $o(-windowlength) --maxpitch $o(-maxpitch) --minpitch $o(-minpitch)]
      if {$o(-normalize)} { lappend cmd --normalize }
      set rc [catch {_dsp {*}$cmd} out opts]
      if {$o(-progress) ne ""} { uplevel #0 [linsert $o(-progress) end "Computing pitch" 1.0] }
      if {$rc} { return -options $opts $out }
      return [split $out "\n"]
    }
    power {
      if {$S($name,path) eq ""} { return {} }
      _opts {-start 0 -end -1 -framelength 0.01 -windowlength 256 -windowtype Hamming -preemphasisfactor 0.0 -fftlength 256 -analysistype {} -channel 0} $args
      set out [_dsp power $S($name,path) --start $o(-start) --end $o(-end) --framelength $o(-framelength) \
                 --windowlength $o(-windowlength) --windowtype $o(-windowtype) --preemph $o(-preemphasisfactor)]
      return [split $out "\n"]
    }
    play   { return [_play $name $args] }
    stop   { return [_stop $name] }
    record { return [_record $name] }
    default { error "bad option \"$method\" for sound $name" }
  }
}

# ------------------------------------------------------------ filters
proc snack::filter {type args} {
  variable F; variable seq
  set name filter[incr seq]
  switch -- $type {
    iir {
      array set o {-numerator {} -denominator {}}; array set o $args
      set F($name) [list iir $o(-numerator) $o(-denominator)]
    }
    map       { set F($name) [list map [lindex $args 0]] }
    generator { set F($name) [list generator {*}$args] }
    formant   { set F($name) [list formant {*}$args] }
    compose   { set F($name) [list compose {*}$args] }
    default   { error "unsupported filter type \"$type\"" }
  }
  interp alias {} $name {} ::snack::_fdo $name
  return $name
}
proc snack::_fdo {name method args} {
  variable F
  if {$method eq "destroy"} { unset -nocomplain F($name); interp alias {} $name {}; return }
  error "bad filter method \"$method\""
}

# ------------------------------------------------------------ audio state
proc snack::audio {method args} {
  variable audio; variable pl
  switch -- $method {
    active {
      if {$audio(active) && $audio(rec) eq ""} {         ;# lazily notice playback that ended by itself
        if {[catch {_ptx [_player] stat} st] || $st != 2} { _finish }
      }
      return [expr {$audio(active) || $audio(rec) ne ""}]
    }
    elapsedTime {
      if {$audio(active)} { return [expr {([clock milliseconds] - $audio(startms)) / 1000.0}] }
      return $audio(last)
    }
    inputDevices - outputDevices { return [list "PortAudio default"] }
    selectInput - selectOutput - debug { return }
    record_gain { if {[llength $args]} { set audio(ingain) [lindex $args 0] }; return $audio(ingain) }
    play_gain   { if {[llength $args]} { set audio(outgain) [lindex $args 0] }; return $audio(outgain) }
    playLatency { if {[llength $args]} { set audio(latency) [lindex $args 0] }; return $audio(latency) }
    default { error "unsupported snack::audio option \"$method\"" }
  }
}

# playback finished (naturally or by stop): run the -command once
proc snack::_finish {} {
  variable audio
  if {!$audio(active)} return
  set audio(last) [expr {([clock milliseconds] - $audio(startms)) / 1000.0}]
  set audio(active) 0; incr audio(token)
  set cmd $audio(cmd); set audio(cmd) {}
  if {$cmd ne ""} { uplevel #0 $cmd }
}
proc snack::_poll {tok} {
  variable audio
  if {$tok != $audio(token) || !$audio(active)} return
  if {[catch {_ptx [_player] stat} st] || $st != 2} { _finish; return }
  after 20 [list snack::_poll $tok]
}

# Render a filter chain (generator + formants) to a wav; returns {path loop}
proc snack::_render {filt rate} {
  variable F
  set spec $F($filt); set gen {}; set forms {}
  switch -- [lindex $spec 0] {
    compose { foreach f [lrange $spec 1 end] {
                set s $F($f)
                if {[lindex $s 0] eq "generator"} { set gen $s } elseif {[lindex $s 0] eq "formant"} { lappend forms [lindex $s 1]:[lindex $s 2] } } }
    generator { set gen $spec }
    default { error "cannot play with filter type [lindex $spec 0]" }
  }
  if {$gen eq ""} { error "play -filter needs a generator filter" }
  lassign [lrange $gen 1 end] freq ampl shape type length
  if {$shape eq ""} { set shape 0.5 }; if {$type eq ""} { set type triangle }; if {$length eq ""} { set length -1 }
  set out [_tmp .wav]
  set a [list --freq $freq --vol $ampl --shape $shape --type $type --rate $rate]
  if {$forms ne ""} { lappend a --formants [join $forms ,] }
  if {$length < 0} { lappend a --loop } else { lappend a --samples $length }
  _dsp synth $out {*}$a
  return [list $out [expr {$length < 0}]]
}

proc snack::_play {name args} {
  variable S; variable audio
  set args [lindex $args 0]
  array set o {-start 0 -end -1 -command {} -filter {} -blocking 0 -device {} -output {}}
  array set o $args
  if {$audio(active) || $audio(rec) ne ""} { audio active; _stop_any }
  set loop 0; set tmpfile {}
  if {$o(-filter) ne ""} {
    lassign [_render $o(-filter) $S($name,rate)] path loop; set tmpfile $path
  } else {
    if {$S($name,path) eq ""} { return }
    set path $S($name,path)
  }
  set pl [_player]
  set rc [catch {_ptx $pl "wav $path"} r opts]
  # oremo-player loads the entire WAV into memory during "wav", so any temporary
  # rendered file can be removed right away (whether loading succeeded or failed).
  if {$tmpfile ne ""} { catch {file delete $tmpfile} }
  if {$rc} { return -options $opts $r }
  if {![string match Success* $r]} { error "can not play: $r" }
  if {$loop} { set cmd playL } else {
    set e [expr {$o(-end) < 0 ? 0 : $o(-end)}]
    set cmd "playF $o(-start) $e"
  }
  set r [_ptx $pl $cmd]
  if {![string match Success* $r]} { error "can not play: $r" }
  set audio(active) 1; set audio(owner) $name; set audio(startms) [clock milliseconds]
  set audio(cmd) $o(-command); incr audio(token)
  if {$o(-command) ne "" && !$loop} { after 20 [list snack::_poll $audio(token)] }
  return
}
proc snack::_stop_any {} {
  variable audio
  if {$audio(rec) ne ""} { _stoprec; return }
  if {$audio(active)} { catch {_ptx [_player] stop}; _finish }
}
proc snack::_stop {name} {
  variable audio
  if {$audio(rec) eq $name} { _stoprec; return }
  if {$audio(active)} { catch {_ptx [_player] stop}; _finish }
}

# ---- recording (used only when the PortAudio mode of the app is switched off)
proc snack::_record {name} {
  variable S; variable audio; variable rc
  if {$audio(active) || $audio(rec) ne ""} return
  set file [_tmp .wav]
  set rc [_open recorder $file]
  set r [_ptx $rc "set 0 8 $S($name,channels) $S($name,rate) 1024"]
  if {![string match Success* $r]} { catch {close $rc}; set rc {}; error "can not record: $r" }
  set r [_ptx $rc rec]
  if {![string match Success* $r]} { catch {close $rc}; set rc {}; error "can not record: $r" }
  set audio(rec) $name; set audio(recfile) $file; set audio(startms) [clock milliseconds]
}
proc snack::_stoprec {} {
  variable audio; variable S; variable rc
  set name $audio(rec); set file $audio(recfile)
  set audio(rec) {}
  catch {_ptx $rc stop}
  catch {puts $rc exit; flush $rc; close $rc}; set rc {}
  if {[file exists $file]} { _setdata $name $file; set S($name,load) {} }
}

# Make a stable copy of an in-progress recording for the waveform renderer.
# The recorder updates its WAV header while holding the same lock as its audio
# callback, so this copy never races a partially written sample block.
proc snack::snapshot {name} {
  variable audio; variable rc; variable S
  if {$audio(rec) ne $name || $audio(recfile) eq "" || $rc eq ""} { return 0 }
  if {[catch {set r [_ptx $rc snapshot]}] || ![string match Success* $r]} { return 0 }
  if {![file exists $audio(recfile)] || [file size $audio(recfile)] <= 44} { return 0 }
  set snap [_tmp .wav]
  if {[catch {file copy -force $audio(recfile) $snap; _setdata $name $snap} err]} {
    catch {file delete $snap}
    return 0
  }
  set S($name,load) {}
  return 1
}

# ------------------------------------------------------------ drawing
# Replacements for Snack's "waveform" and "spectrogram" canvas item types.

# draw the waveform of a sound into canvas c at (x,y); returns the item id
proc snack::drawWaveform {c sname x y width height args} {
  variable S
  array set o {-tags {} -fill black -limit 0}; array set o $args
  if {$S($sname,frames) <= 0 || $width < 1 || $height < 1} return
  set pps [expr {$width / ($S($sname,frames) / double($S($sname,rate)))}]
  set pk [split [_dsp peaks $S($sname,path) --pps $pps --width $width] "\n"]
  set lim $o(-limit)
  if {$lim > 0} { set top [expr {double($lim)}]; set bot [expr {-double($lim)}] } else {
    set top $S($sname,max); set bot $S($sname,min)
    if {$top == $bot} { set top [expr {$top + 1}] }
  }
  set k [expr {$height / double($top - $bot)}]
  set i 0; set id {}
  foreach l $pk {
    lassign $l mn mx
    set y1 [expr {$y + ($top - $mx) * $k}]; set y2 [expr {$y + ($top - $mn) * $k}]
    foreach yy {y1 y2} { if {[set $yy] < $y} { set $yy $y } elseif {[set $yy] > $y + $height} { set $yy [expr {$y + $height}] } }
    if {$y2 - $y1 < 1} { set y2 [expr {$y1 + 1}] }
    set id [$c create line [expr {$x + $i}] $y1 [expr {$x + $i}] $y2 -fill $o(-fill) -tags $o(-tags)]
    incr i
  }
  return $id
}

# update a canvas spectrogram image from raw binary PPM bytes
proc snack::setSpectrogramPPM {c x y ppm args} {
  array set o {-tags {}}
  array set o $args
  set img ::snack::specimg[string map {. _} $c]
  if {[lsearch -exact [image names] $img] < 0} { image create photo $img }
  $img configure -data $ppm -format ppm
  return [$c create image $x $y -image $img -anchor nw -tags $o(-tags)]
}

# draw the spectrogram of a sound into canvas c at (x,y)
proc snack::drawSpectrogram {c sname x y width height args} {
  variable S
  array set o {-tags {} -fftlength 512 -winlength 128 -windowtype Hamming -topfr {} -topfrequency {} \
               -contrast 0 -brightness 0 -preemph 0.97 -colormap {}}
  array set o $args
  if {$S($sname,frames) <= 0 || $width < 1 || $height < 1} return
  set pps [expr {$width / ($S($sname,frames) / double($S($sname,rate)))}]
  set top [expr {$o(-topfrequency) ne "" ? $o(-topfrequency) : ($o(-topfr) ne "" ? $o(-topfr) : $S($sname,rate) / 2.0)}]
  set cmap [string trim [join $o(-colormap) ,]]
  if {$cmap eq ""} { set cmap grey }
  set ppm [_dspbin spec $S($sname,path) --width $width --height $height --pps $pps \
    --fftlen $o(-fftlength) --winlen $o(-winlength) --window $o(-windowtype) --topfr $top \
    --contrast $o(-contrast) --brightness $o(-brightness) --preemph $o(-preemph) --cmap $cmap]
  return [setSpectrogramPPM $c $x $y $ppm -tags $o(-tags)]
}

# ------------------------------------------------------------ menus / axes / icons
namespace eval snack {
    set icon(new) R0lGODlhEAAQALMAAAAAAMbGxv///////////////////////////////////////////////////////yH5BAEAAAEALAAAAAAQABAAAAQwMMhJ6wQ4YyuB+OBmeeDnAWNpZhWpmu0bxrKAUu57X7VNy7tOLxjIqYiapIjDbDYjADs=
    set icon(open) R0lGODlhEAAQALMAAAAAAISEAMbGxv//AP///////////////////////////////////////////////yH5BAEAAAIALAAAAAAQABAAAAQ4UMhJq6Ug3wpm7xsHZqBFCsBADGTLrbCqllIaxzSKt3wmA4GgUPhZAYfDEQuZ9ByZAVqPF6paLxEAOw==
    set icon(save) R0lGODlhEAAQALMAAAAAAISEAMbGxv///////////////////////////////////////////////////yH5BAEAAAIALAAAAAAQABAAAAQ3UMhJqwQ4a30DsJfwiR4oYt1oASWpVuwYm7NLt6y3YQHe/8CfrLfL+HQcGwmZSXWYKOWpmDSBIgA7
    set icon(print) R0lGODlhEAAQALMAAAAAAISEhMbGxv//AP///////////////////////////////////////////////yH5BAEAAAIALAAAAAAQABAAAAQ5UMhJqwU450u67wCnAURYkZ9nUuRYbhKalkJoj1pdYxar40ATrxIoxn6WgTLGC4500J6N5Vz1roIIADs=
 set icon(cut) R0lGODlhEAAQALMAAAAAAAAAhMbGxv///////////////////////////////////////////////////yH5BAEAAAIALAAAAAAQABAAAAQvUMhJqwUTW6pF314GZhjwgeXImSrXTgEQvMIc3ONtS7PV77XNL0isDGs9YZKmigAAOw==
 set icon(copy) R0lGODlhEAAQALMAAAAAAAAAhMbGxv///////////////////////////////////////////////////yH5BAEAAAIALAAAAAAQABAAAAQ+UMhJqwA4WwqGH9gmdV8HiKYZrCz3ecG7TikWf3EwvkOM9a0a4MbTkXCgTMeoHPJgG5+yF31SLazsTMTtViIAOw==
 set icon(paste) R0lGODlhEAAQALMAAAAAAAAAhISEAISEhMbGxv//AP///////////////////////////////////////yH5BAEAAAQALAAAAAAQABAAAARMkMhJqwUYWJlxKZ3GCYMAgCdQDqLKXmUrGGE2vIRK7usu94GgMNDqDQKGZDI4AiqXhkDOiMxEhQCeAPlUEqm0UDTX4XbHlaFaumlHAAA7
 set icon(undo) R0lGODlhEAAQALMAAAAAhMbGxv///////////////////////////////////////////////////////yH5BAEAAAEALAAAAAAQABAAAAQgMMhJq704622BB93kUSAJlhUafJj6qaLJklxc33iuXxEAOw==
    set icon(redo) R0lGODlhFAATAKEAAMzMzGZmZgAAAAAAACH5BAEAAAAALAAAAAAUABMAAAI4hI+py+0fhBQhPDCztCzSkzWS4nFJZCLTMqrGxgrJBistmKUHqmo3jvBMdC9Z73MBEZPMpvOpKAAAOw==
    set icon(gain) R0lGODlhFAATAOMAAAAAAFpaWjMzZjMAmZlmmapV/729vY+Pj5mZ/+/v78zM/wAAAAAAAAAAAAAAAAAAACH5BAEAAAUALAAAAAAUABMAAARnsMhJqwU4a32T/6AHdF8WjhUAAoa6kqwhtyW8uUlG4Tl2DqoJjzUcIAIeyZAmAiBwyhUNADQCAsHCUoVBKBTERLQ0RRiftLGoPGgDk1qpC+N2qXPM5lscL/lAAj5CIYQ5gShaN4oVEQA7
    set icon(zoom) R0lGODlhFAATAMIAAAAAAF9fXwAA/8zM/8zMzP///wAAAAAAACH5BAEAAAQALAAAAAAUABMAAAM/SLrc/jBKGYAFYapaes0U0I0VIIkjaUZo2q1Q68IP5r5UcFtgbL8YTOhS+mgWFcFAeCQEBMre8WlpLqrWrCYBADs=
    set icon(zoomIn) R0lGODlhFAATAMIAAMzMzF9fXwAAAP///wAA/8zM/wAAAAAAACH5BAEAAAAALAAAAAAUABMAAANBCLrc/jBKGYQVYao6es2U0FlDJUjimFbocF1u+5JnhKldHAUB7mKom+oTupiImo2AUAAmAQECE/SMWp6LK3arSQAAOw==
    set icon(zoomOut) R0lGODlhFAATAMIAAMzMzF9fXwAAAP///wAA/8zM/wAAAAAAACH5BAEAAAAALAAAAAAUABMAAANCCLrc/jBKGYQVYao6es2U0I2VIIkjaUbidQ0r1LrtGaRj/AQ3boEyTA6DCV1KH82iQigUlYAAoQlUSi3QBTbL1SQAADs=
    set icon(play) R0lGODlhFQAVAKEAANnZ2QAAAP///////yH+FUNyZWF0ZWQgd2l0aCBUaGUgR0lNUAAh+QQBCgAAACwAAAAAFQAVAAACJISPqcvtD10IUc1Zz7157+h5Txg2pMicmESCqLt2VEbX9o1XBQA7
    set icon(pause) R0lGODlhFQAVAKEAANnZ2QAAAP///////yH+FUNyZWF0ZWQgd2l0aCBUaGUgR0lNUAAh+QQBCgAAACwAAAAAFQAVAAACLISPqcvtD12Y09DKbrC3aU55HfBlY7mUqKKO6emycGjSa9LSrx1H/g8MCiMFADs=
    set icon(stop) R0lGODlhFQAVAKEAANnZ2QAAAP///////yH+FUNyZWF0ZWQgd2l0aCBUaGUgR0lNUAAh+QQBCgAAACwAAAAAFQAVAAACJISPqcvtD12YtM5mc8C68n4xIPWBZXdqabZarSeOW0TX9o3bBQA7
    set icon(record) R0lGODlhFQAVAKEAANnZ2f8AAP///////yH+FUNyZWF0ZWQgd2l0aCBUaGUgR0lNUAAh+QQBCgAAACwAAAAAFQAVAAACJoSPqcvtDyMINMhZM8zcuq41ICeOVWl6S0p95pNu4BVe9o3n+lIAADs=

    proc menuInit { {m .menubar} } {
	variable menu

	menu $m
	[winfo parent $m] configure -menu $m
	set menu(menubar) $m
	set menu(uid) 0
    }

    proc menuPane {label {u 0} {postcommand ""}} {
	variable menu
	
	if [info exists menu(menu,$label)] {
	    error "Menu $label already defined"
	}
	if {$label == "Help"} {
	    set name $menu(menubar).help
	} else {
	    set name $menu(menubar).mb$menu(uid)
	}
	set m [menu $name -tearoff [expr {[tk windowingsystem] eq "aqua" ? 0 : 1}] -postcommand $postcommand]
	$menu(menubar) add cascade -label $label -menu $name -underline $u
	incr menu(uid)
	set menu(menu,$label) $m
	return $m
    }

    proc menuCommand {menuName label command} {
	[menuGet $menuName] add command -label $label -command $command
    }

    proc menuCheck {menuName label var {command {}} } {
	variable menu

	[menuGet $menuName] add check -label $label -command $command \
		-variable $var
    }

    proc menuCascade {menuName label} {
	variable menu

	set m [menuGet $menuName]
	if [info exists menu(menu,$label)] {
	    error "Menu $label already defined"
	}
	set sub $m.sub$menu(uid)
	incr menu(uid)
	menu $sub -tearoff 0
	$m add cascade -label $label -menu $sub
	set menu(menu,$label) $sub
	return $sub
    }

    proc menuGet menuName {
	variable menu
	if [catch {set menu(menu,$menuName)} m] {
	    return -code error "No such menu: $menuName"
	}
	return $m
    }

    proc timeAxis {canvas ox oy width height pps args} {
	array set a [list \
		-tags snack_t_axis \
		-font {Helvetica 8} \
		-starttime 0.0 \
		-fill black \
		-format time \
		-draw0 0 \
		-drawvisible 0
	]
        if {[string match unix $::tcl_platform(platform)] } {
	 set a(-font) {Helvetica 10}
	}
	array set a $args

	if {$pps <= 0.004} return

        switch -- $a(-format) {
	 time -
	 seconds {
	  set deltalist [list .0001 .0002 .0005 .001 .002 .005 \
			     .01 .02 .05 .1 .2 .5 1 2 5 \
			     10 20 30 60 120 240 360 600 900 1800 3600 7200 14400]
	 }
	 "PAL frames" {
	  set deltalist [list .04 .08 .4 .8 2 4 \
			     10 20 50 100 200 500 1000 2000 5000 10000 20000]
	 }
	 "NTSC frames" {
	  set deltalist [list .03333333333334 .0666666666667 \
			     .3333333333334 .666666666667 1 2 4 \
			     10 20 50 100 200 500 1000 2000 5000 10000 20000]
	 }
	 "10ms frames" {
	  set deltalist [list .01 .02 .05 .1 .2 .5 1 2 5 \
			     10 20 50 100 200 500 1000 2000 5000 10000 20000]
	 }
	}

	set majTickH [expr {$height - [font metrics $a(-font) -linespace]}]
	set minTickH [expr {$majTickH / 2}]

# Create a typical time label

	set maxtime [expr {double($width) / $pps + $a(-starttime)}]
	if {$maxtime < 60} {
	    set wtime 00
	} elseif {$maxtime < 3600} {
	    set wtime 00:00
	} else {
	    set wtime 00:00:00
	}
	if {$pps > 50} {
	    append wtime .0
	} elseif {$pps > 500} {
	    append wtime .00
	} elseif {$pps > 5000} {
	    append wtime .000
	} elseif {$pps > 50000} {
	    append wtime .0000
	}

# Compute the distance in pixels (and time) between tick marks

	set dx [expr {10+[font measure $a(-font) $wtime]}]
        set dt [expr {double($dx) / $pps}]

	foreach elem $deltalist {
	    if {$elem <= $dt} {
		continue
	    }
	    set dt $elem
	    break
	}
	set dx [expr {$pps * $dt}]

	if {$dt < 0.00099} {
	    set ndec 4
	} elseif {$dt < 0.0099} {
	    set ndec 3
	} elseif {$dt < 0.099} {
	    set ndec 2
	} else {
	    set ndec 1
	}
	
	if {$a(-starttime) > 0.0} {
	    set ft [expr {(int($a(-starttime) / $dt) + 1) * $dt}]
	    set fx [expr {$pps * ($ft - $a(-starttime))}]
	} else {
	    set ft 0
	    set fx 0.0
	}
	
	set lx [expr {($ox + $width) * [lindex [$canvas xview] 0] - 50}]
	set rx [expr {($ox + $width) * [lindex [$canvas xview] 1] + 50}]

	set jinit 0

	if {$a(-drawvisible)} {
         set jinit [expr {int($lx/$dx)}]
         set fx [expr {$fx + $jinit * $dx}]
	}

	for {set x $fx;set j $jinit} {$x < $width} \
		{set x [expr {$x+$dx}];incr j} {

	    if {$a(-drawvisible) && $x < $lx} continue
	    if {$a(-drawvisible) && $x > $rx} break

	    switch -- $a(-format) {
	     time {
	      set t [expr {$j * $dt + $ft}]
	      
	      if {$maxtime < 60} {
	       set tmp [expr {int($t)}]
	      } elseif {$maxtime < 3600} {
	       set tmp x[clock format [expr {int($t)}] -format "%M:%S" -gmt 1]
	       regsub x0 $tmp "" tmp
	       regsub x $tmp "" tmp
	      } else {
	       set tmp [clock format [expr {int($t)}] -format "%H:%M:%S" -gmt 1]
	      }	    
	      if {$dt < 1.0} {
	       set t $tmp[string trimleft [format "%.${ndec}f" \
					       [expr {($t-int($t))}]] 0]
	      } else {
	       set t $tmp
	      }
	     }
	     "PAL frames" {
	      set t [expr {int($j * $dt * 25.0 + $ft)}]
	     }
	     "NTSC frames" {
	      set t [expr {int($j * $dt * 30.0 + $ft)}]
	     }
	     "10ms frames" {
	      set t [expr {int($j * $dt * 100.0 + $ft)}]
	     }
	     seconds {
	      set t [expr {double($j * $dt * 1.0 + $ft)}]
	     }
	    }
	    if {$a(-draw0) == 1 || $j > 0 || $a(-starttime) > 0.0} {
		$canvas create text [expr {$ox+$x}] [expr {$oy+$height}] \
			-text $t -font $a(-font) -anchor s -tags $a(-tags) \
			-fill $a(-fill)
	    }
	    $canvas create line [expr {$ox+$x}] $oy [expr {$ox+$x}] \
		    [expr {$oy+$majTickH}] -tags $a(-tags) -fill $a(-fill)

	    if {[string match *5 $dt] || [string match 5* $dt]} {
		set nt 5
	    } else {
		set nt 2
	    }
	    for {set k 1} {$k < $nt} {incr k} {
		set xc [expr {$k * $dx / $nt}]
		$canvas create line [expr {$ox+$x+$xc}] $oy \
			[expr {$ox+$x+$xc}] [expr {$oy+$minTickH}]\
			-tags $a(-tags) -fill $a(-fill)
	    }
	    
	}
    }

    proc frequencyAxis {canvas x y width height args} {
	array set a [list \
		-tags snack_y_axis \
		-font {Helvetica 8} \
		-topfr 8000 \
		-fill black \
		-draw0 0
	]
        if {[string match unix $::tcl_platform(platform)] } {
	 set a(-font) {Helvetica 10}
	}
	array set a $args

	if {$height <= 0 || $a(-topfr) <= 0} return
	set ticklist [list 10 20 50 100 200 500 1000 2000 5000 \
		10000 20000 50000 100000 200000 500000 1000000]
	set npt 10
	set dy [expr {double($height * $npt) / $a(-topfr)}]

	while {$dy < [font metrics $a(-font) -linespace]} {
	    foreach elem $ticklist {
		if {$elem <= $npt} {
		    continue
		}
		set npt $elem
		break
	    }
	    set dy [expr {double($height * $npt) / $a(-topfr)}]
	}

	if {$npt < 1000} { 
	    set hztext Hz
	} else {
	    set hztext kHz
	}

	if $a(-draw0) {
	    set i0 0
	    set j0 0
	} else {
	    set i0 $dy
	    set j0 1
	}

	for {set i $i0; set j $j0} {$i < $height} {set i [expr {$i+$dy}]; incr j} {
	    set yc [expr {$height + $y - $i}]

	    if {$npt < 1000} { 
		set t [expr {$j * $npt}]
	    } else {
		set t [expr {$j * $npt / 1000}]
	    }
	    if {$yc > [expr {8 + $y}]} {
		if {[expr {$yc - [font metrics $a(-font) -ascent]}] > \
			[expr {$y + [font metrics $a(-font) -linespace]}] ||
		[font measure $a(-font) $hztext]  < \
			[expr {$width - 8 - [font measure $a(-font) $t]}]} {
		    $canvas create text [expr {$x +$width - 8}] [expr {$yc-2}]\
			    -text $t -fill $a(-fill)\
			    -font $a(-font) -anchor e -tags $a(-tags)
		}
		$canvas create line [expr {$x + $width - 5}] $yc \
			[expr {$x + $width}]\
			$yc -tags $a(-tags) -fill $a(-fill)
	    }
	}
	$canvas create text [expr {$x + 2}] [expr {$y + 1}] -text $hztext \
		-font $a(-font) -anchor nw -tags $a(-tags) -fill $a(-fill)

	return $npt
    }

    proc createIcons {} {
	variable icon

	image create photo snackOpen  -data $icon(open)
	image create photo snackSave  -data $icon(save)
	image create photo snackPrint -data $icon(print)
	image create photo snackCut   -data $icon(cut)
	image create photo snackCopy  -data $icon(copy)
	image create photo snackPaste -data $icon(paste)
	image create photo snackUndo  -data $icon(undo)
	image create photo snackRedo  -data $icon(redo)
	image create photo snackGain  -data $icon(gain)
	image create photo snackZoom  -data $icon(zoom)
	image create photo snackZoomIn -data $icon(zoomIn)
	image create photo snackZoomOut -data $icon(zoomOut)
	image create photo snackPlay  -data $icon(play)
	image create photo snackPause  -data $icon(pause)
	image create photo snackStop  -data $icon(stop)
	image create photo snackRecord  -data $icon(record)
    }

    proc menuDelete {menuName label} {
	variable menu

	set m [menuGet $menuName]
	if [catch {$m index $label} index] {
	    error "$label not in menu $menuName"
	}
	[menuGet $menuName] delete $index
    }

    proc menuEntryOn {menuName label} {
	variable menu
	
	set m [menuGet $menuName]
	if [catch {$m index $label} index] {
	    error "$label not in menu $menuName"
	}
	$m entryconfigure $index -state normal
    }

    proc menuEntryOff {menuName label} {
	variable menu
	
	set m [menuGet $menuName]
	if [catch {$m index $label} index] {
	    error "$label not in menu $menuName"
	}
	$m entryconfigure $index -state disabled
    }

    proc menuRadio {menuName label var {val {}} {command {}} } {
	variable menu
	
	if {[string length $val] == 0} {
	    set val $label
	}
	[menuGet $menuName] add radio -label $label -command $command \
		-value $val -variable $var
    }

    proc menuSeparator menuName {
	variable menu

	[menuGet $menuName] add separator
    }
}

