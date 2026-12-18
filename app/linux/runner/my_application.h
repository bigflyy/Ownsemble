#ifndef FLUTTER_MY_APPLICATION_H_
#define FLUTTER_MY_APPLICATION_H_

#include <gtk/gtk.h>

G_DECLARE_FINAL_TYPE(MyApplication,
                     my_application,
                     MY,
                     APPLICATION,
                     GtkApplication)

/**
 * my_application_new:
 * @argc: the command line's length.
 * @argv: the command line.
 *
 * Creates the app. One copy runs per data folder (plan 23 B3), as on Windows
 * (the named mutex in windows/runner/main.cpp): a second start with the same
 * folder shows the first copy's window and ends.
 *
 * Returns: a new #MyApplication.
 */
MyApplication* my_application_new(int argc, char** argv);

#endif  // FLUTTER_MY_APPLICATION_H_
