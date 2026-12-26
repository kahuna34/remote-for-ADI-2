#include "my_application.h"
#include "../../../linux/runner/audio_child.h"

int main(int argc, char** argv) {
  if (is_audio_child(argc, argv)) return run_audio_child(argv);
  if (!guard_window_parent(argc, argv)) return 125;
  g_autoptr(MyApplication) app = my_application_new();
  return g_application_run(G_APPLICATION(app), argc, argv);
}
