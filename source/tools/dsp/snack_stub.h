/* Minimal stand-in for Snack's snack.h so the ESPS get_f0 code builds
 * without Tcl.  (Allocator and type shims only.) */
#ifndef SNACK_STUB_H
#define SNACK_STUB_H
#include <stdlib.h>
#include <string.h>
#include <stdio.h>
#include <math.h>
#define ckalloc(n)  malloc(n)
#define ckfree(p)   free(p)
#define ckrealloc(p,n) realloc((p),(n))
int eround(double flnum);
#define CONST84
#ifndef min
#define min(a,b) ((a)<(b)?(a):(b))
#define max(a,b) ((a)>(b)?(a):(b))
#endif
typedef struct Sound Sound;
typedef struct Tcl_Interp Tcl_Interp;
typedef struct Tcl_Obj Tcl_Obj;
#endif
