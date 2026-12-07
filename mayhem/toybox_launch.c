/* mayhem/toybox_launch.c — the main() of /mayhem/toybox-launch, the same fuzz build of toybox with
 * upstream's main() renamed (main.c compiled again with -Dmain=toybox_real_main; build.sh). It only sets up
 * how the input reaches the command, then hands over to toybox's own main():
 *
 *   toybox-launch [--stdin FILE] [--argv-file INPUT] COMMAND [ARGS...]
 *
 *   --stdin FILE       stdin reads FILE instead of whatever the fuzzer left open (default: /dev/null), so
 *                      commands that fall back to reading the terminal (vi -s) end instead of waiting.
 *   --argv-file INPUT  each line of INPUT (up to MAX_ARGS) is appended to COMMAND's arguments, for commands
 *                      whose parsing is in argv (tr's sets). Empty lines become empty arguments.
 *
 * The fuzz input is read inside main(), after AFL's fork server has forked, so every exec sees its own
 * input. Nothing else of toybox is changed. */
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

int toybox_real_main(int argc, char *argv[]);

#define MAX_ARGS 4
#define MAX_INPUT 4096

static void usage(void)
{
  fprintf(stderr, "usage: toybox-launch [--stdin FILE] [--argv-file INPUT] COMMAND [ARGS...]\n");
  exit(2);
}

int main(int argc, char *argv[])
{
  static char buf[MAX_INPUT + 1];
  static char *av[256];
  const char *in = "/dev/null", *argfile = 0;
  int i = 1, n = 0, fd;

  for (; i < argc && !strncmp(argv[i], "--", 2); i += 2) {
    if (i + 1 >= argc) usage();
    if (!strcmp(argv[i], "--stdin")) in = argv[i + 1];
    else if (!strcmp(argv[i], "--argv-file")) argfile = argv[i + 1];
    else usage();
  }
  if (i >= argc || argc - i > 200) usage();

  if ((fd = open(in, O_RDONLY)) < 0) { perror(in); return 2; }
  if (fd != 0) { dup2(fd, 0); close(fd); }

  /* av[0] is a placeholder: toybox's main() points toys.argv one slot before its argv. */
  av[n++] = "toybox";
  while (i < argc) av[n++] = argv[i++];
  if (argfile) {
    ssize_t len = 0, r;
    char *p, *nl;
    int added = 0;

    if ((fd = open(argfile, O_RDONLY)) < 0) { perror(argfile); return 2; }
    while (len < MAX_INPUT && (r = read(fd, buf + len, MAX_INPUT - len)) > 0) len += r;
    close(fd);
    buf[len] = 0;
    for (p = buf; added < MAX_ARGS && p < buf + len; added++) {
      if ((nl = memchr(p, '\n', buf + len - p))) *nl = 0;
      av[n++] = p;
      if (!nl) break;
      p = nl + 1;
    }
  }
  av[n] = 0;

  return toybox_real_main(n - 1, av + 1);
}
