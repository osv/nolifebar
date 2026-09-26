/*
 * Per-module event broker. Bash entry point: com_event_run in lib/nolifebar/events.
 *
 * Process/channel layout:
 *
 *   mod_collect --source-fd--> broker --stdout--> Bash worker
 *                                ^                  |
 *                                +-----stdin--------+  callback replies
 *                                |
 *                                +--output FIFO--> multiplexer --> bar
 *                                +--wait-fd------> collector (optional)
 *   auxiliary collectors --------+                 (snapshots + wait requests)
 *
 * Bash creates the collectors, worker and their pipes before execing this
 * program. The broker inherits those children and keeps the original module
 * PID, so renderer click bindings using $$ signal the broker. It does not
 * collect metrics or render: the persistent worker invokes mod_on_* hooks and
 * mod_render. There is no collector for timer-only/idle modules.
 *
 * Invariants:
 *   - One callback in flight; worker state changes serially.
 *   - Keep the latest complete source snapshot, not an unbounded input queue.
 *   - Only this process writes the module FIFO. Finish any partially written
 *     frame, retaining at most one newer pending replacement.
 *   - Pipes/processes are established at startup; poll waits for I/O, signals
 *     or deadlines without creating transport resources per update.
 *   - Source/worker failure stops the module; nothing is automatically restarted.
 *
 * Private wire protocol (lengths count bytes, not characters):
 *   collector -> broker: newline-delimited records, or NUL with --nul-source.
 *   broker -> worker:    eight ASCII length digits, then type + payload.
 *                        R=startup render, D=data, 1/2=action, T=tick, E=EOF.
 *   worker -> broker:    F<frame>\0 acknowledges a callback; X<frame>\0 also
 *                        invalidates queued data/unstarted output (CAVA pause).
 *                        Empty frames leave output unchanged; nonempty frames
 *                        must end in newline. A lone newline clears the value.
 *                        T<milliseconds>\0 rearms/disables the worker timer;
 *                        C0\0 / C1\0 requests CAVA resume/pause.
 *   snapshot collector:  \001W<milliseconds>\0 requests a collector wait.
 *   broker -> collector: length-prefixed A<auxiliary snapshot> records followed
 *                        by ! (wait complete); CAVA instead receives a raw
 *                        control byte '0'/'1' and a SIGUSR2 wakeup.
 *
 * Snapshot contents are opaque here: Bash encodes/validates array names and
 * values. Source and rendered payloads are bounded at 64 KiB. Intermediate
 * samples may coalesce, so collectors must publish complete state and perform
 * history/delta calculations before publishing.
 */
#define _POSIX_C_SOURCE 200809L
#include <errno.h>
#include <dirent.h>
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
/* Records are counted byte buffers, not C strings. Extra space accommodates
 * the event header/type; discard skips a damaged record up to its delimiter. */
struct record { char data[LIMIT + 16]; size_t len; int discard; };
/* Pending clicks are flags, so repeated signals of one kind can coalesce. */
static volatile sig_atomic_t clicks[2], stopping;
static int wakefd[2];
#define MAX_AUX 8
/* Each auxiliary has its own parser, latest snapshot and collector deadline. */
struct auxiliary {
    int source, wait, ready, eof;
    long long deadline;
    struct record input, latest;
};
static struct auxiliary auxiliaries[MAX_AUX];
static int aux_count;
/* Parser-to-loop control requests: -1 means absent (zero is a valid request).
 * controlled_source identifies which input may emit snapshot wait records. */
static int requested_command = -1;
static int requested_timer = -1, requested_wait = -1, controlled_source = -1;
static int number(const char *text);
/* Self-pipe wakeup: keep the handler async-signal-safe. A full nonblocking
 * pipe is already readable; signal flags remain authoritative. SIGCHLD only
 * wakes supervision, while TERM/INT request shutdown. Preserve caller errno. */
static void wake(int sig) {
    int saved = errno;
    if (sig == SIGUSR1) clicks[0] = 1;
    else if (sig == SIGUSR2) clicks[1] = 1;
    else if (sig != SIGCHLD) stopping = 1;
    ssize_t ignored = write(wakefd[1], "!", 1);
    (void)ignored;
    errno = saved;
}
/* Wall-clock adjustments must not move timer/collector deadlines. */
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
/* Read at most one chunk per loop turn so a busy producer cannot monopolize
 * the broker. Partial records survive reads; every complete data record replaces
 * latest. Control records update requests without replacing data or acknowledging
 * a callback. Worker replies cannot overtake each other: only one is in flight.
 * EOF sets finished but never promotes an unterminated partial record. */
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
                if (fd == STDIN_FILENO && partial->len && partial->data[0] == 'T') {
                    partial->data[partial->len] = 0;
                    requested_timer = number(partial->data + 1);
                } else if (fd == STDIN_FILENO && partial->len == 2 && partial->data[0] == 'C' &&
                           (partial->data[1] == '0' || partial->data[1] == '1')) {
                    requested_command = partial->data[1];
                } else if (fd == controlled_source && partial->len >= 2 &&
                           partial->data[0] == 1 && partial->data[1] == 'W') {
                    partial->data[partial->len] = 0;
                    requested_wait = number(partial->data + 2);
                } else {
                    set_record(latest, partial->data, partial->len);
                    *available = 1;
                }
            }
            partial->len = 0; partial->discard = 0;
        } else if (!partial->discard) {
            /* Resynchronize bad source input at its next delimiter. A bad worker
             * reply is fatal because its callback acknowledgement is unreliable.
             * Worker records allow one extra byte for the F/X prefix. */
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
/* Graceful shutdown has a bounded grace period; then kill and reap the entire
 * descendant tree, including helpers adopted from exiting supervisors. */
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
    /* Descriptors come from the Bash launcher; source/wait pairs use fd >= 3.
     * --idle permits operation without a primary source or periodic timer. */
    int worker_pid = 0, source_pid = 0;
    int wait_fd = -1, idle = 0, deduplicate = 1;
    int source = -1, delimiter = '\n', interval = 0;
    const char *output = NULL;
    for (int i = 1; i < argc; ++i) {
        if (!strcmp(argv[i], "--nul-source")) delimiter = 0;
        else if (i + 1 < argc && !strcmp(argv[i], "--aux-source")) {
            if (aux_count == MAX_AUX) return 2;
            char *pair = argv[++i], *comma = strchr(pair, ',');
            if (!comma) return 2;
            *comma = 0;
            struct auxiliary *a = &auxiliaries[aux_count++];
            a->source = number(pair); a->wait = number(comma + 1); a->deadline = -1;
            if (a->source < 3 || a->wait < 3) return 2;
        }
        else if (!strcmp(argv[i], "--idle")) idle = 1;
        else if (!strcmp(argv[i], "--no-deduplicate-data")) deduplicate = 0;
        else if (i + 1 < argc && !strcmp(argv[i], "--wait-fd")) wait_fd = number(argv[++i]);
        else if (i + 1 < argc && !strcmp(argv[i], "--worker-pid")) worker_pid = number(argv[++i]);
        else if (i + 1 < argc && !strcmp(argv[i], "--source-pid")) source_pid = number(argv[++i]);
        else if (i + 1 < argc && !strcmp(argv[i], "--source-fd")) source = number(argv[++i]);
        else if (i + 1 < argc && !strcmp(argv[i], "--interval-ms")) interval = number(argv[++i]);
        else if (i + 1 < argc && !strcmp(argv[i], "--output")) output = argv[++i];
        else { fprintf(stderr, "module-loop: invalid argument\n"); return 2; }
    }
    if (!output || (source >= 0 && source < 3) || (source < 0 && !interval && !idle)) return 2;
    if (wait_fd >= 0 && wait_fd < 3) return 2;
    if (delimiter == 0 && wait_fd >= 0) controlled_source = source;
    /* Bash exec redirections leave originals open; retain only transport ends. */
    DIR *fds_dir = opendir("/proc/self/fd");
    if (!fds_dir) { perror("module-loop: descriptors"); return 1; }
    struct dirent *entry;
    while ((entry = readdir(fds_dir))) {
        if (entry->d_name[0] == '.') continue;
        int fd = atoi(entry->d_name);
        int keep = fd <= 2 || fd == source || fd == wait_fd || fd == dirfd(fds_dir);
        for (int j = 0; j < aux_count; ++j)
            if (fd == auxiliaries[j].source || fd == auxiliaries[j].wait) keep = 1;
        if (!keep) close(fd);
    }
    closedir(fds_dir);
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
    if (wait_fd >= 0) nonblock(wait_fd);
    for (int i = 0; i < aux_count; ++i) {
        nonblock(auxiliaries[i].source); nonblock(auxiliaries[i].wait);
    }
    /* One auxiliary snapshot per source plus the final wait-complete record.
     * Keep this batch intact across short writes to the collector control pipe. */
    char notices[MAX_AUX * (LIMIT + 9) + 9];
    size_t notices_len = 0, notices_sent = 0;
    /* ready schedules the initial render; busy spans event delivery through
     * callback acknowledgement; ending waits for acknowledgement of source EOF. */
    int out = -1, busy = 0, ready = 1, eof = 0, ending = 0;
    int data_ready = 0, reply_ready = 0, reply_eof = 0, pending_ready = 0;
    /* input/latest: partial and newest collector data; reply/frame: partial and
     * complete worker reply; event/sent: outbound worker event and write cursor.
     * active/written: FIFO frame and cursor; pending: newest replacement.
     * delivered/displayed: deduplication baselines for worker input/FIFO output
     * (displayed means written to the FIFO, not confirmed drawn by the bar). */
    struct record input = {0}, latest = {0}, reply = {0}, frame = {0};
    struct record pending = {0}, active = {0}, event = {0};
    struct record delivered = {0}, displayed = {0};
    int have_delivered = 0, have_displayed = 0;
    size_t sent = 0, written = 0;
    /* Collector waits are independent of worker ticks and remain serviceable
     * during a slow callback. A zero worker interval disables periodic ticks. */
    long long wait_deadline = -1;
    long long deadline = milliseconds() + interval;
    /* Each turn applies requests/replies, selects one event, then waits for
     * transport progress. All mutable protocol state belongs to this thread. */
    while (!stopping) {
        if (requested_timer >= 0) {
            interval = requested_timer; requested_timer = -1;
            deadline = milliseconds() + interval;
        }
        if (requested_wait >= 0) {
            wait_deadline = milliseconds() + requested_wait; requested_wait = -1;
        }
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
            if (frame.len) {
                /* Compare against the frame that will finish next. A new frame
                 * equal to it must also cancel an obsolete queued replacement. */
                const struct record *base = active.len && written ? &active : &displayed;
                int same = (active.len && written) || have_displayed;
                same = same && base->len == frame.len && !memcmp(base->data, frame.data, frame.len);
                pending_ready = !same;
                if (same) { if (!written) active.len = 0; }
                else set_record(&pending, frame.data, frame.len);
            }
            reply_ready = 0; busy = 0;
            if (ending) break;
        }
        /* An unstarted FIFO frame may be superseded. Once any byte is written,
         * complete that frame before using pending to avoid splicing frames. */
        if (!active.len && pending_ready) {
            set_record(&active, pending.data, pending.len); written = 0; pending_ready = 0;
        } else if (active.len && !written && pending_ready) {
            set_record(&active, pending.data, pending.len); pending_ready = 0;
        }
        /* Priority: startup, action 1, action 2, data, drained source EOF, tick.
         * Mask click signals around test-and-clear to avoid losing a new click.
         * Priority does not preempt an already running Bash callback. */
        if (!busy && !event.len) {
            char kind = 0;
            sigset_t mask, old;
            sigemptyset(&mask); sigaddset(&mask, SIGUSR1); sigaddset(&mask, SIGUSR2);
            sigprocmask(SIG_BLOCK, &mask, &old);
            if (ready) { kind = 'R'; ready = 0; }
            else if (clicks[0]) { kind = '1'; clicks[0] = 0; }
            else if (clicks[1]) { kind = '2'; clicks[1] = 0; }
            sigprocmask(SIG_SETMASK, &old, NULL);
            if (!kind && data_ready) {
                data_ready = 0;
                if (!deduplicate || !have_delivered || delivered.len != latest.len ||
                    memcmp(delivered.data, latest.data, latest.len)) {
                    kind = 'D'; set_record(&delivered, latest.data, latest.len); have_delivered = 1;
                }
            }
            if (!kind && eof && !active.len && !pending_ready) { kind = 'E'; ending = 1; }
            if (!kind && interval && milliseconds() >= deadline) {
                kind = 'T';
                /* Skip missed periods instead of generating a catch-up burst. */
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
        /* Deliver cached auxiliary updates before releasing the primary wait.
         * Bash merges A records in mod_collect_on_aux before seeing !. */
        if (wait_deadline >= 0 && milliseconds() >= wait_deadline && !notices_len) {
            for (int i = 0; i < aux_count; ++i) {
                struct auxiliary *a = &auxiliaries[i];
                if (!a->ready) continue;
                snprintf(notices + notices_len, 9, "%08zu", a->latest.len + 1);
                notices[notices_len + 8] = 'A';
                memcpy(notices + notices_len + 9, a->latest.data, a->latest.len);
                notices_len += 9 + a->latest.len; a->ready = 0;
            }
            memcpy(notices + notices_len, "00000001!", 9); notices_len += 9;
            notices_sent = 0; wait_deadline = -1;
        }
        /* Fixed slots: signal pipe, primary source, worker replies, worker
         * events, output FIFO, collector control. Auxiliary read/write pairs
         * follow. Negative descriptors disable currently unnecessary interests. */
        struct pollfd fds[6 + MAX_AUX * 2] = {
            {wakefd[0], POLLIN, 0}, {source >= 0 && !eof ? source : -1, POLLIN, 0},
            {STDIN_FILENO, POLLIN, 0}, {event.len ? STDOUT_FILENO : -1, POLLOUT, 0},
            {active.len ? out : -1, POLLOUT, 0},
            {requested_command >= 0 || notices_len ? wait_fd : -1, POLLOUT, 0}
        };
        /* Sleep until the nearest actionable deadline or I/O readiness. Do not
         * spin on an overdue worker tick while its previous callback is busy. */
        int timeout = -1;
        if (interval && !busy) {
            long long delay = deadline - milliseconds();
            timeout = delay > 0 ? (int)delay : 0;
        }
        if (wait_deadline >= 0) {
            long long delay = wait_deadline - milliseconds();
            int wait_timeout = delay > 0 ? (int)delay : 0;
            if (timeout < 0 || wait_timeout < timeout) timeout = wait_timeout;
        }
        for (int i = 0; i < aux_count; ++i) {
            struct auxiliary *a = &auxiliaries[i];
            fds[6+i*2] = (struct pollfd){a->source, POLLIN, 0};
            long long delay = a->deadline < 0 ? -1 : a->deadline - milliseconds();
            fds[7+i*2] = (struct pollfd){a->deadline >= 0 && delay <= 0 ? a->wait : -1, POLLOUT, 0};
            if (a->deadline >= 0 && (timeout < 0 || delay < timeout)) timeout = delay > 0 ? (int)delay : 0;
        }
        int rc = poll(fds, 6 + aux_count * 2, timeout);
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
        /* Both worker events and FIFO frames may require several writes. The
         * saved cursors preserve framing under backpressure; EAGAIN/EINTR retry
         * on a later turn without blocking the other channels. */
        if (fds[3].revents) {
            ssize_t n = write(1, event.data + sent, event.len - sent);
            if (n > 0) { sent += (size_t)n; if (sent == event.len) event.len = 0; }
            else if (n < 0 && errno != EAGAIN && errno != EINTR) return 1;
        }
        if (fds[4].revents) {
            ssize_t n = write(out, active.data + written, active.len - written);
            if (n > 0) { written += (size_t)n; if (written == active.len) {
                set_record(&displayed, active.data, active.len); have_displayed = 1;
                active.len = 0; written = 0;
            } }
            else if (n < 0 && errno != EAGAIN && errno != EINTR) { perror("module-loop: write"); return 1; }
        }
        if (fds[5].revents) {
            char notice = (char)requested_command;
            ssize_t n = requested_command >= 0 ? write(wait_fd, &notice, 1) :
                write(wait_fd, notices + notices_sent, notices_len - notices_sent);
            if (n > 0) {
                if (requested_command >= 0) {
                    requested_command = -1;
                    /* Queue the command before waking Bash: the byte survives
                     * even if the signal arrives just before its wait. */
                    if (source_pid) kill(source_pid, SIGUSR2);
                } else {
                    notices_sent += (size_t)n;
                    if (notices_sent == notices_len) notices_len = 0;
                }
            } else if (n < 0 && errno != EAGAIN && errno != EINTR) return 1;
        }
        for (int i = 0; i < aux_count; ++i) {
            struct auxiliary *a = &auxiliaries[i];
            if (fds[6+i*2].revents) {
                /* Reuse the parser while routing this source's wait request
                 * to its own deadline, preserving the primary source request. */
                int saved_source = controlled_source, saved_wait = requested_wait;
                controlled_source = a->source; requested_wait = -1;
                if (read_records(a->source, &a->input, &a->latest, 0, &a->ready, &a->eof)) return 1;
                if (requested_wait >= 0) a->deadline = milliseconds() + requested_wait;
                controlled_source = saved_source; requested_wait = saved_wait;
                if (a->eof) {
                    fprintf(stderr, "module-loop: auxiliary collector ended; no restart\n"); return 1;
                }
            }
            if (fds[7+i*2].revents) {
                /* Nine bytes fit in PIPE_BUF: a nonblocking pipe write is
                 * atomic here, so no partial-notification cursor is needed. */
                ssize_t n = write(a->wait, "00000001!", 9);
                if (n == 9) a->deadline = -1;
                else if (n < 0 && errno != EAGAIN && errno != EINTR) return 1;
            }
        }
    }
    if (out >= 0) close(out);
    return stopping ? 128 + SIGTERM : (worker_pid ? 1 : 0);
}
