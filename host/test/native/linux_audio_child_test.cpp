// Linux only: g++ -std=c++14 -Wall -Werror linux_audio_child_test.cpp -o /tmp/audio-child-test
#include "../../../linux/runner/audio_child.h"
#include <cassert>
#include <cstdio>
#include <string>
#include <sys/wait.h>

int main(int argc, char** argv) {
  if (is_audio_child(argc, argv)) return run_audio_child(argv);
  int result = 0;
  // The parent PID check rejects a child whose parent already exited.
  const pid_t wrong_parent = fork();
  assert(wrong_parent >= 0);
  if (wrong_parent == 0) {
    char* args[] = {argv[0], const_cast<char*>("--linux-audio-child"),
      const_cast<char*>("1"), const_cast<char*>("/bin/true"), nullptr};
    _exit(run_audio_child(args));
  }
  assert(waitpid(wrong_parent, &result, 0) == wrong_parent);
  assert(WIFEXITED(result) && WEXITSTATUS(result) == 125);

  // Act as a subreaper so the orphaned guarded process can be waited on here.
  assert(prctl(PR_SET_CHILD_SUBREAPER, 1) == 0);
  int info[2], release[2];
  assert(pipe(info) == 0 && pipe(release) == 0);
  const pid_t parent = fork();
  assert(parent >= 0);
  if (parent == 0) {
    close(info[0]); close(release[1]);
    const pid_t child = fork();
    assert(child >= 0);
    if (child == 0) {
      const std::string expected = std::to_string(getppid());
      execl(argv[0], argv[0], "--linux-audio-child", expected.c_str(),
          "/bin/sleep", "60", static_cast<char*>(nullptr));
      _exit(126);
    }
    assert(write(info[1], &child, sizeof(child)) == sizeof(child));
    char byte;
    assert(read(release[0], &byte, 1) == 1);
    _exit(0);
  }
  close(info[1]); close(release[0]);
  pid_t guarded;
  assert(read(info[0], &guarded, sizeof(guarded)) == sizeof(guarded));
  // Wait until exec reached sleep: test the installed kernel guard, not just
  // the early parent-race check. /proc is part of the supported Linux runtime.
  bool ready = false;
  for (int attempt = 0; attempt < 200; ++attempt) {
    const std::string path = "/proc/" + std::to_string(guarded) + "/comm";
    FILE* comm = fopen(path.c_str(), "r");
    char name[64] = {};
    if (comm) { ready = fgets(name, sizeof(name), comm) && std::strcmp(name, "sleep\n") == 0; fclose(comm); }
    if (ready) break;
    usleep(10000);
  }
  assert(ready);
  assert(write(release[1], "x", 1) == 1);
  assert(waitpid(parent, &result, 0) == parent);
  bool killed = false;
  for (int attempt = 0; attempt < 200; ++attempt) {
    if (waitpid(guarded, &result, WNOHANG) == guarded) { killed = true; break; }
    usleep(10000);
  }
  if (!killed) kill(guarded, SIGKILL);
  assert(killed && WIFSIGNALED(result) && WTERMSIG(result) == SIGKILL);
  close(info[0]); close(release[1]);
  std::puts("PASS: parent race rejected; recorder killed by kernel after parent exit");
}
