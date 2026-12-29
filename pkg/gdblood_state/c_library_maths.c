/* What GDScript's sin, cos and atan2 are: Godot calls the C library of the system. These functions stand between it and
   Blood, whose compiler could otherwise work a call out while it builds, on another computer. */
#include <math.h>

double gdblood_state_sin(double x);
double gdblood_state_cos(double x);
double gdblood_state_atan2(double y, double x);

double gdblood_state_sin(double x) { return sin(x); }
double gdblood_state_cos(double x) { return cos(x); }
double gdblood_state_atan2(double y, double x) { return atan2(y, x); }
