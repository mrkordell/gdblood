/* The answers of asin, acos, acosh and atanh outside their range are from Godot Engine's core/math/math_funcs.h.
   Copyright (c) 2014-present Godot Engine contributors (see AUTHORS.md in Godot).
   Copyright (c) 2007-2014 Juan Linietsky, Ariel Manzur.
   SPDX-License-Identifier: MIT (see THIRD_PARTY_LICENSES.md). */
/* What GDScript's sin, pow and their like are: Godot calls the C library of the system. These functions stand between it
   and Blood, whose compiler could otherwise work a call out while it builds, on another computer. */
#include <math.h>

/* C11 has no name for these. */
static const double PI = 3.14159265358979323846;
static const double HALF_PI = 1.57079632679489661923;

double gdblood_state_sin(double x);
double gdblood_state_cos(double x);
double gdblood_state_tan(double x);
double gdblood_state_sinh(double x);
double gdblood_state_cosh(double x);
double gdblood_state_tanh(double x);
double gdblood_state_asin(double x);
double gdblood_state_acos(double x);
double gdblood_state_atan(double x);
double gdblood_state_asinh(double x);
double gdblood_state_acosh(double x);
double gdblood_state_atanh(double x);
double gdblood_state_exp(double x);
double gdblood_state_log(double x);
double gdblood_state_atan2(double y, double x);
double gdblood_state_pow(double x, double y);

double gdblood_state_sin(double x) { return sin(x); }
double gdblood_state_cos(double x) { return cos(x); }
double gdblood_state_tan(double x) { return tan(x); }
double gdblood_state_sinh(double x) { return sinh(x); }
double gdblood_state_cosh(double x) { return cosh(x); }
double gdblood_state_tanh(double x) { return tanh(x); }
/* Godot gives the nearest answer for a number that has none. */
double gdblood_state_asin(double x) { return x < -1.0 ? -HALF_PI : x > 1.0 ? HALF_PI : asin(x); }
double gdblood_state_acos(double x) { return x < -1.0 ? PI : x > 1.0 ? 0.0 : acos(x); }
double gdblood_state_atan(double x) { return atan(x); }
double gdblood_state_asinh(double x) { return asinh(x); }
double gdblood_state_acosh(double x) { return x < 1.0 ? 0.0 : acosh(x); }
double gdblood_state_atanh(double x) { return x <= -1.0 ? -INFINITY : x >= 1.0 ? INFINITY : atanh(x); }
double gdblood_state_exp(double x) { return exp(x); }
double gdblood_state_log(double x) { return log(x); }
double gdblood_state_atan2(double y, double x) { return atan2(y, x); }
double gdblood_state_pow(double x, double y) { return pow(x, y); }
