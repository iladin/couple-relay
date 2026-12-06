/* AFL++ harness for couple-relay.
 *
 * The relay reads relay.conf and appends to relay.dat in its CWD, so it
 * cannot run directly under one long-lived afl-fuzz CWD without relay.dat
 * growing without bound and executions influencing each other. This wrapper
 * is compiled with afl-gcc-fast (it speaks the fork-server protocol). Per
 * execution it makes a fresh temp dir, writes relay.conf (two tokens), copies
 * an optional seeded relay.dat, runs the instrumented relay with the fuzz
 * input as stdin, removes the dir, and re-raises any fatal signal so AFL++
 * records a crash. The relay child inherits the AFL shared-memory id, so its
 * coverage lands in the same bitmap (AFL_NO_FORKSRV stops it starting a
 * second fork server).
 *
 * usage (under afl-fuzz):  afl-wrapper /path/to/relay-afl [seed-relay.dat]
 */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/prctl.h>
#include <sys/resource.h>
#include <sys/wait.h>
#include <unistd.h>

#define TA "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
#define TB "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"

static void copy_file(const char *src, const char *dst) {
    int in = open(src, O_RDONLY);
    if (in < 0) return;
    int out = open(dst, O_WRONLY | O_CREAT | O_TRUNC, 0600);
    char buf[8192];
    ssize_t n;
    while (out >= 0 && (n = read(in, buf, sizeof buf)) > 0)
        if (write(out, buf, (size_t)n) != n) break;
    close(in);
    if (out >= 0) close(out);
}

int main(int argc, char **argv) {
    if (argc < 2) { fprintf(stderr, "usage: %s relay [seed.dat]\n", argv[0]); return 2; }
    const char *tmp = getenv("TMPDIR");
    char dir[512];
    snprintf(dir, sizeof dir, "%s/relayfuzz.XXXXXX", tmp ? tmp : "/tmp");
    if (!mkdtemp(dir)) { perror("mkdtemp"); return 2; }

    char path[600];
    snprintf(path, sizeof path, "%s/relay.conf", dir);
    FILE *f = fopen(path, "w");
    if (!f) { perror("relay.conf"); return 2; }
    fputs("daniel " TA "\nwife " TB "\n", f);
    fclose(f);
    if (argc > 2) {
        snprintf(path, sizeof path, "%s/relay.dat", dir);
        copy_file(argv[2], path);
    }

    pid_t pid = fork();
    if (pid < 0) { perror("fork"); return 2; }
    if (pid == 0) {
        prctl(PR_SET_PDEATHSIG, SIGKILL);
        struct rlimit rl = {0, 0};
        setrlimit(RLIMIT_CORE, &rl);
        if (chdir(dir) != 0) _exit(2);
        int dn = open("/dev/null", O_WRONLY);
        if (dn >= 0) { dup2(dn, 1); dup2(dn, 2); }
        setenv("AFL_NO_FORKSRV", "1", 1);
        char *av[] = {argv[1], NULL};
        execv(argv[1], av);
        _exit(127);
    }
    int st = 0;
    waitpid(pid, &st, 0);

    const char *files[] = {"relay.conf", "relay.dat", "relay.lock"};
    for (unsigned i = 0; i < 3; i++) {
        snprintf(path, sizeof path, "%s/%s", dir, files[i]);
        unlink(path);
    }
    rmdir(dir);

    if (WIFSIGNALED(st)) {
        signal(WTERMSIG(st), SIG_DFL);
        raise(WTERMSIG(st));
    }
    return WIFEXITED(st) ? WEXITSTATUS(st) : 1;
}
