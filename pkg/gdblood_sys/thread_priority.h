// The threads that Blood starts in a game give way to the ones that Godot draws with.
#ifndef GDBLOOD_THREAD_PRIORITY_H
#define GDBLOOD_THREAD_PRIORITY_H

// From now on this library's new threads are lowered. Until then, as in `blood test`, they are like any other.
void gdblood_lower_new_threads(void);
// The next thread that this thread starts is not.
void gdblood_sys_next_thread_is_urgent(void);
// No thread is lowered from now on, until the library is loaded again.
void gdblood_sys_all_threads_are_urgent(void);

#endif
