/* One in-flight Bash callback, latest source snapshot, one pending output frame.
 * Events have an eight-digit byte length header; callback replies end in NUL.
 * Source records are newline terminated by default (--nul-source for structured snapshots). */
#define _POSIX_C_SOURCE 200809L
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <limits.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include <sys/prctl.h>
#include <sys/wait.h>

#define LIMIT 65536
struct record { char data[LIMIT + 16]; size_t len; int discard; };
static volatile sig_atomic_t clicks[2], stopping;
static int wakefd[2];
static void wake(int sig) {
    int saved = errno;
    if (sig == SIGUSR1) clicks[0] = 1;
    else if (sig == SIGUSR2) clicks[1] = 1;
    else if (sig != SIGCHLD) stopping = 1;
    ssize_t ignored = write(wakefd[1], "!", 1);
    (void)ignored;
    errno = saved;
}
static long long milliseconds(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return (long long)t.tv_sec * 1000 + t.tv_nsec / 1000000;
}
static void nonblock(int fd) {
    int flags = fcntl(fd, F_GETFL);
    if (flags < 0 || fcntl(fd, F_SETFL, flags | O_NONBLOCK) < 0) {
        perror("module-loop: nonblock"); exit(1);
    }
}
static void set_record(struct record *r, const char *p, size_t n) {
    memcpy(r->data, p, n); r->len = n;
}
/* A chunk is bounded, even for a producer that never pauses. */
static int read_records(int fd, struct record *partial, struct record *latest,
                        int delimiter, int *available, int *finished) {
    char bytes[4096];
    ssize_t n = read(fd, bytes, sizeof bytes);
    if (n < 0) return errno == EAGAIN || errno == EINTR ? 0 : -1;
    if (!n) { *finished = 1; return 0; }
    for (ssize_t i = 0; i < n; ++i) {
        unsigned char c = (unsigned char)bytes[i];
        if (c == delimiter) {
            if (!partial->discard) {
                set_record(latest, partial->data, partial->len);
                *available = 1;
            }
            partial->len = 0; partial->discard = 0;
        } else if (!partial->discard) {
            if ((!c && delimiter != 0) || partial->len == LIMIT + (fd == STDIN_FILENO)) {
                fprintf(stderr, "module-loop: invalid or oversized record dropped\n");
                partial->len = 0; partial->discard = 1;
                if (fd == STDIN_FILENO) return -1;
            } else partial->data[partial->len++] = (char)c;
        }
    }
    return 0;
}
static int number(const char *text) {
    char *end;
    errno = 0;
    long value = strtol(text, &end, 10);
    if (errno || !*text || *end || value < 0 || value > INT_MAX) {
        fprintf(stderr, "module-loop: invalid number: %s\n", text);
        exit(2);
    }
    return (int)value;
}
/* Becoming a subreaper keeps orphaned helper processes owned by this module.
 * No process is restarted. Cleanup is outside the update path. */
static void signal_descendants(pid_t parent, int sig) {
    char path[96];
    snprintf(path, sizeof path, "/proc/%ld/task/%ld/children", (long)parent, (long)parent);
    FILE *file = fopen(path, "r");
    if (!file) return;
    long child;
    while (fscanf(file, "%ld", &child) == 1) {
        signal_descendants((pid_t)child, sig);
        kill((pid_t)child, sig);
    }
    fclose(file);
}
static void cleanup_children(void) {
    signal_descendants(getpid(), SIGTERM);
    long long deadline = milliseconds() + 100;
    for (;;) {
        int status;
        pid_t pid;
        do { pid = waitpid(-1, &status, WNOHANG); } while (pid > 0);
        if (pid < 0 && errno == ECHILD) return;
        if (milliseconds() >= deadline) break;
        struct timespec pause = {0, 1000000};
        nanosleep(&pause, NULL);
    }
    signal_descendants(getpid(), SIGKILL);
    /* Reap descendants adopted after killing a supervisor as well. */
    while (waitpid(-1, NULL, 0) > 0 || errno == EINTR)
        signal_descendants(getpid(), SIGKILL);
}
int main(int argc, char **argv) {
    int worker_pid = 0, source_pid = 0;
    int source = -1, delimiter = '\n', interval = 0;
    const char *output = NULL;
    for (int i = 1; i < argc; ++i) {
        if (!strcmp(argv[i], "--nul-source")) delimiter = 0;
        else if (i + 1 < argc && !strcmp(argv[i], "--worker-pid")) worker_pid = number(argv[++i]);
        else if (i + 1 < argc && !strcmp(argv[i], "--source-pid")) source_pid = number(argv[++i]);
        else if (i + 1 < argc && !strcmp(argv[i], "--source-fd")) source = number(argv[++i]);
        else if (i + 1 < argc && !strcmp(argv[i], "--interval-ms")) interval = number(argv[++i]);
        else if (i + 1 < argc && !strcmp(argv[i], "--output")) output = argv[++i];
        else { fprintf(stderr, "module-loop: invalid argument\n"); return 2; }
    }
    if (!output || (source >= 0 && source < 3) || (source < 0 && !interval)) return 2;
    if (worker_pid) {
        if (prctl(PR_SET_CHILD_SUBREAPER, 1)) { perror("module-loop: subreaper"); return 1; }
        atexit(cleanup_children);
    }
    if (pipe(wakefd)) { perror("module-loop: pipe"); return 1; }
    nonblock(wakefd[0]); nonblock(wakefd[1]);
    struct sigaction sa = {0};
    sa.sa_handler = wake; sigemptyset(&sa.sa_mask);
    sigaction(SIGUSR1, &sa, NULL); sigaction(SIGUSR2, &sa, NULL);
    sigaction(SIGCHLD, &sa, NULL);
    sigaction(SIGTERM, &sa, NULL); sigaction(SIGINT, &sa, NULL);
    signal(SIGPIPE, SIG_IGN);
    nonblock(STDIN_FILENO); nonblock(STDOUT_FILENO);
    if (source >= 0) nonblock(source);
    int out = -1, busy = 0, ready = 1, eof = 0, ending = 0;
    int data_ready = 0, reply_ready = 0, reply_eof = 0, pending_ready = 0;
    struct record input = {0}, latest = {0}, reply = {0}, frame = {0};
    struct record pending = {0}, active = {0}, event = {0};
    size_t sent = 0, written = 0;
    long long deadline = milliseconds() + interval;
    while (!stopping) {
        if (worker_pid) {
            int status;
            pid_t child;
            while ((child = waitpid(-1, &status, WNOHANG)) > 0) {
                if (child == worker_pid && !ending) {
                    fprintf(stderr, "module-loop: Bash worker exited; module stopped\n");
                    return 1;
                }
                if (child == source_pid && (!WIFEXITED(status) || WEXITSTATUS(status)))
                    fprintf(stderr, "module-loop: collector exited with status %d; no restart\n",
                            WIFEXITED(status) ? WEXITSTATUS(status) : 128 + WTERMSIG(status));
            }
        }
        if (reply_ready) {
            /* F acknowledges a callback; X also invalidates queued source data
             * and an output frame not yet started (e.g. pausing CAVA). */
            if (!frame.len || (frame.data[0] != 'F' && frame.data[0] != 'X')) {
                fprintf(stderr, "module-loop: invalid callback reply\n");
                return 1;
            }
            if (frame.data[0] == 'X') {
                data_ready = 0;
                input.discard = input.discard || input.len != 0; input.len = 0;
                pending_ready = 0;
                if (!written) active.len = 0;
            }
            --frame.len;
            memmove(frame.data, frame.data + 1, frame.len);
            /* Each frame contains zero or more complete newline records. */
            if (frame.len && frame.data[frame.len - 1] != '\n') {
                fprintf(stderr, "module-loop: renderer returned an incomplete frame\n");
                return 1;
            }
            if (frame.len) { set_record(&pending, frame.data, frame.len); pending_ready = 1; }
            reply_ready = 0; busy = 0;
            if (ending) break;
        }
        if (!active.len && pending_ready) {
            set_record(&active, pending.data, pending.len); written = 0; pending_ready = 0;
        } else if (active.len && !written && pending_ready) {
            set_record(&active, pending.data, pending.len); pending_ready = 0;
        }
        if (!busy && !event.len) {
            char kind = 0;
            sigset_t mask, old;
            sigemptyset(&mask); sigaddset(&mask, SIGUSR1); sigaddset(&mask, SIGUSR2);
            sigprocmask(SIG_BLOCK, &mask, &old);
            if (ready) { kind = 'R'; ready = 0; }
            else if (clicks[0]) { kind = '1'; clicks[0] = 0; }
            else if (clicks[1]) { kind = '2'; clicks[1] = 0; }
            sigprocmask(SIG_SETMASK, &old, NULL);
            if (!kind && data_ready) { kind = 'D'; data_ready = 0; }
            if (!kind && eof && !active.len && !pending_ready) { kind = 'E'; ending = 1; }
            if (!kind && interval && milliseconds() >= deadline) {
                kind = 'T';
                long long now = milliseconds();
                deadline += ((now - deadline) / interval + 1) * interval;
            }
            if (kind) {
                size_t payload = 1 + (kind == 'D' ? latest.len : 0);
                snprintf(event.data, 9, "%08zu", payload);
                event.data[8] = kind;
                if (kind == 'D') memcpy(event.data + 9, latest.data, latest.len);
                event.len = 8 + payload; sent = 0; busy = 1;
            }
        }
        /* Modules start before the multiplexer. Hold a read endpoint so opening
         * the FIFO does not fail with ENXIO before the consumer attaches. We
         * never read it; a missing/slow consumer applies bounded backpressure,
         * while the launcher owns shutdown when the bar pipeline exits. */
        if (out < 0 && active.len) {
            out = open(output, O_RDWR | O_NONBLOCK | O_CLOEXEC);
            if (out < 0) { perror("module-loop: output"); return 1; }
        }
        struct pollfd fds[] = {
            {wakefd[0], POLLIN, 0}, {source >= 0 && !eof ? source : -1, POLLIN, 0},
            {STDIN_FILENO, POLLIN, 0}, {event.len ? STDOUT_FILENO : -1, POLLOUT, 0},
            {active.len ? out : -1, POLLOUT, 0}
        };
        int timeout = -1;
        if (interval && !busy) {
            long long delay = deadline - milliseconds();
            timeout = delay > 0 ? (int)delay : 0;
        }
        int rc = poll(fds, 5, timeout);
        if (rc < 0) { if (errno == EINTR) continue; perror("module-loop: poll"); return 1; }
        if (fds[0].revents) {
            char b[4096];
            ssize_t ignored = read(wakefd[0], b, sizeof b);
            (void)ignored;
        }
        if (fds[1].revents && read_records(source, &input, &latest, delimiter, &data_ready, &eof)) return 1;
        if (fds[2].revents) {
            if (read_records(0, &reply, &frame, 0, &reply_ready, &reply_eof)) return 1;
            if (reply.discard) return 1;
            if (reply_eof) {
                if (worker_pid && !ending)
                    fprintf(stderr, "module-loop: Bash worker output closed unexpectedly\n");
                break;
            }
        }
        if (fds[3].revents) {
            ssize_t n = write(1, event.data + sent, event.len - sent);
            if (n > 0) { sent += (size_t)n; if (sent == event.len) event.len = 0; }
            else if (n < 0 && errno != EAGAIN && errno != EINTR) return 1;
        }
        if (fds[4].revents) {
            ssize_t n = write(out, active.data + written, active.len - written);
            if (n > 0) { written += (size_t)n; if (written == active.len) active.len = 0; }
            else if (n < 0 && errno != EAGAIN && errno != EINTR) { perror("module-loop: write"); return 1; }
        }
    }
    if (out >= 0) close(out);
    return stopping ? 128 + SIGTERM : (worker_pid ? 1 : 0);
}
