#ifndef ADI2_AUDIO_CHILD_H_
#define ADI2_AUDIO_CHILD_H_

#include <cerrno>
#include <csignal>
#include <cstdlib>
#include <cstring>
#include <sys/prctl.h>
#include <unistd.h>

// Called before creating GTK or Flutter. The expected parent PID closes the
// race where the parent exits between Process.start and prctl. SIGKILL also
// handles a recorder that ignores SIGTERM after its parent crashes.
inline bool is_audio_child(int argc, char** argv) {
  return argc >= 4 && std::strcmp(argv[1], "--linux-audio-child") == 0;
}

inline int run_audio_child(char** argv) {
  const pid_t parent = static_cast<pid_t>(std::strtol(argv[2], nullptr, 10));
  if (parent <= 1 || prctl(PR_SET_PDEATHSIG, SIGKILL) != 0 ||
      getppid() != parent) return 125;
  execv(argv[3], argv + 3);
  return errno == ENOENT ? 127 : 126;
}
// AppImage runtimes may fork before executing AppRun. Re-arm the guard in the
// actual window runner too, so death of that intermediate parent propagates.
inline bool guard_window_parent(int argc, char** argv) {
  for (int i = 1; i < argc; ++i) {
    if (std::strncmp(argv[i], "--window=", 9) == 0) {
      const pid_t parent = getppid();
      return parent > 1 && prctl(PR_SET_PDEATHSIG, SIGKILL) == 0 &&
          getppid() == parent;
    }
  }
  return true;
}
#endif
