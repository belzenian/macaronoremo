# oremo-boot.tcl -- ASCII-only bootstrap (Tcl reads the first script with the
# locale encoding, so everything after this is loaded as explicit UTF-8).
set ::srcdir [file dirname [file normalize [info script]]]
set ::startupDir [pwd]
lappend ::auto_path [file join $::srcdir compat]
source -encoding utf-8 [file join $::srcdir compat platform.tcl]
set argv0 [file join $::srcdir oremo.tcl]
source -encoding utf-8 $argv0
