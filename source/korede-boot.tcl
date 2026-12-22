# korede-boot.tcl -- ASCII-only bootstrap for the GuideBGM config editor.
set ::srcdir [file dirname [file normalize [info script]]]
set ::startupDir [pwd]
lappend ::auto_path [file join $::srcdir compat]
source -encoding utf-8 [file join $::srcdir compat platform.tcl]
set argv0 [file join $::srcdir guideBGM korede.tcl]
source -encoding utf-8 $argv0
