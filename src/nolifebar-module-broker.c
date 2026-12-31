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
 *   message FIFO ----------------+                 (one message per line)
 *   auxiliary collectors --------+                 (snapshots + wait requests)
 *
 * Bash creates the collectors, worker and their pipes before execing this
 * program. The broker inherits those children and keeps the original module
 * PID. The panel writes clicks and script lines to the message FIFO. It does not
 * collect metrics or render: the persistent worker invokes mod_on_* hooks and
 * mod_render. There is no collector for timer-only/idle modules.
 *
 * Invariants:
 *   - One callback in flight; worker state changes serially.
 *   - Keep the latest complete source snapshot, not an unbounded input queue.
 *   - Messages keep their order and never merge. The message FIFO is always
 *     drained: what does not fit the queue is dropped, no writer waits.
 *   - Only this process writes the module FIFO. Finish any partially written
 *     frame, retaining at most one newer pending replacement.
 *   - Pipes/processes are established at startup; poll waits for I/O, signals
 *     or deadlines without creating transport resources per update.
 *   - Source/worker failure stops the module; nothing is automatically restarted.
 *
 * Private wire protocol (lengths count bytes, not characters):
 *   collector -> broker: newline-delimited records, or NUL with --nul-source.
 *   broker -> worker:    eight ASCII length digits, then type + payload.
 *                        R=startup render, D=data, M=message, T=tick, E=EOF.
 *   worker -> broker:    F<frame>\0 acknowledges a callback; X<frame>\0 also
 *                        invalidates queued data/unstarted output.
 *                        Empty frames leave output unchanged; nonempty frames
 *                        must end in newline. A lone newline clears the value.
 *                        T<milliseconds>\0 rearms/disables the worker timer;
 *                        S<0|1>\0 requests source control only when
 *                        --source-control is enabled for a line collector.
 *   snapshot collector:  \001W<milliseconds>\0 requests a collector wait.
 *   broker -> collector: length-prefixed A<auxiliary snapshot> records followed
 *                        by ! (wait complete); source control forwards one raw
 *                        '0'/'1' byte and sends SIGUSR2 to wake the collector.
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

/* All broker diagnostics are genuine errors; [ERROR] lets the launcher
 * highlight them. */
#define BROKER_LOG_ERROR(fmt, ...) \
    fprintf(stderr, "[ERROR] module-broker: " fmt, ##__VA_ARGS__)
#include <unistd.h>
#include <sys/prctl.h>
#include <sys/wait.h>

/* Shared wire/resource limits. Keep the protocol sizes in sync with events. */
enum {
    MAX_RECORD_BYTES = 64 * 1024,
    RECORD_STORAGE_OVERHEAD = 16,
    IO_READ_CHUNK_BYTES = 4096,
    PROC_CHILDREN_PATH_BYTES = 96,
    MESSAGE_BUFFER_BYTES = 4096, /* PIPE_BUF: the longest line with its newline */

    EVENT_LENGTH_DIGITS = 8,
    EVENT_TYPE_BYTES = 1,
    EVENT_PREFIX_BYTES = EVENT_LENGTH_DIGITS + EVENT_TYPE_BYTES,
    EVENT_HEADER_STRING_BYTES = EVENT_LENGTH_DIGITS + 1,
    CONTROL_RECORD_BYTES = EVENT_PREFIX_BYTES,
    WORKER_REPLY_PREFIX_BYTES = 1,
    WORKER_COMMAND_BYTES = 2,
    COLLECTOR_WAIT_PREFIX_BYTES = 2,
    SOURCE_CONTROL_VALUE_BYTES = 1,
    WAKEUP_BYTE_COUNT = 1,

    MAX_AUXILIARY_COLLECTORS = 8,
    POLL_AUXILIARY_SLOTS = 2,
    POLL_AUXILIARY_WAIT_OFFSET = 1,
    CHILD_SHUTDOWN_GRACE_MS = 100,
    CHILD_REAP_POLL_NS = 1000000,
    NANOSECONDS_PER_MILLISECOND = 1000000,
    MILLISECONDS_PER_SECOND = 1000,
    SIGNAL_EXIT_STATUS_BASE = 128,
    INVALID_ARGUMENT_EXIT_STATUS = 2,
    FIRST_APPLICATION_FD = STDERR_FILENO + 1,
};

enum source_delimiter {
    SOURCE_DELIMITER_NUL = 0,
    SOURCE_DELIMITER_NEWLINE = '\n',
};

enum record_read_status {
    RECORD_READ_ERROR = -1,
    RECORD_READ_OK = 0,
};

enum broker_event_type {
    BROKER_EVENT_NONE = 0,
    BROKER_EVENT_RENDER = 'R',
    BROKER_EVENT_DATA = 'D',
    BROKER_EVENT_MESSAGE = 'M',
    BROKER_EVENT_TICK = 'T',
    BROKER_EVENT_EOF = 'E',
};

enum worker_reply_type {
    WORKER_REPLY_FRAME = 'F',
    WORKER_REPLY_DISCARD = 'X',
};

enum worker_command_type {
    WORKER_COMMAND_TIMER = 'T',
    WORKER_COMMAND_SOURCE_CONTROL = 'S',
    COLLECTOR_WAIT_MARKER = '\001',
    COLLECTOR_WAIT_COMMAND = 'W',
    COLLECTOR_AUXILIARY_NOTICE = 'A',
    COLLECTOR_WAIT_COMPLETE = '!',
};

/* The collector assigns meaning to these values; the broker only routes them. */
enum source_control_user_value {
    SOURCE_CONTROL_USER_VALUE_0 = '0',
    SOURCE_CONTROL_USER_VALUE_1 = '1',
};

enum poll_slot {
    POLL_WAKEUP,
    POLL_PRIMARY_SOURCE,
    POLL_WORKER_REPLY,
    POLL_WORKER_EVENT,
    POLL_OUTPUT,
    POLL_COLLECTOR_CONTROL,
    POLL_MESSAGE,
    POLL_FIXED_SLOTS,
};

/* Records are counted byte buffers, not C strings. Extra space accommodates
 * the event header/type; discard skips a damaged record up to its delimiter. */
struct record { char data[MAX_RECORD_BYTES + RECORD_STORAGE_OVERHEAD]; size_t len; int discard; };
/* Messages waiting for the worker: whole lines, then the one still arriving. */
static struct {
    char data[MESSAGE_BUFFER_BYTES];
    size_t len, lines; /* bytes used, bytes of the whole lines */
    int skip, reported; /* drop the rest of a line; a dropped line is logged */
} messages;
static volatile sig_atomic_t stopping;
static int wakefd[2];
/* Each auxiliary has its own parser, latest snapshot and collector deadline. */
struct auxiliary {
    int source, wait, ready, eof;
    long long deadline;
    struct record input, latest;
};
static struct auxiliary auxiliaries[MAX_AUXILIARY_COLLECTORS];
static int aux_count;
/* Parser-to-loop control requests: -1 means absent (zero is a valid request).
 * controlled_source identifies which input may emit snapshot wait records. */
static int requested_source_control = -1, source_control_enabled;
static int requested_timer = -1, requested_wait = -1, controlled_source = -1;
static int number(const char *text);
/* Self-pipe wakeup: keep the handler async-signal-safe. A full nonblocking
 * pipe is already readable; signal flags remain authoritative. SIGCHLD only
 * wakes supervision, while TERM/INT request shutdown. Preserve caller errno. */
static void wake(int sig) {
    int saved = errno;
    if (sig != SIGCHLD) stopping = 1;
    ssize_t ignored = write(wakefd[1], "!", WAKEUP_BYTE_COUNT);
    (void)ignored;
    errno = saved;
}
/* Wall-clock adjustments must not move timer/collector deadlines. */
static long long milliseconds(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return (long long)t.tv_sec * MILLISECONDS_PER_SECOND +
           t.tv_nsec / NANOSECONDS_PER_MILLISECOND;
}
static void nonblock(int fd) {
    int flags = fcntl(fd, F_GETFL);
    if (flags < 0 || fcntl(fd, F_SETFL, flags | O_NONBLOCK) < 0) {
        perror("module-broker: nonblock"); exit(1);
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
    char bytes[IO_READ_CHUNK_BYTES];
    ssize_t n = read(fd, bytes, sizeof bytes);
    if (n < 0) return errno == EAGAIN || errno == EINTR ?
                         RECORD_READ_OK : RECORD_READ_ERROR;
    if (!n) { *finished = 1; return RECORD_READ_OK; }
    for (ssize_t i = 0; i < n; ++i) {
        unsigned char c = (unsigned char)bytes[i];
        if (c == delimiter) {
            if (!partial->discard) {
                if (fd == STDIN_FILENO && partial->len && partial->data[0] == WORKER_COMMAND_TIMER) {
                    partial->data[partial->len] = 0;
                    requested_timer = number(partial->data + 1);
                } else if (fd == STDIN_FILENO && partial->len &&
                           partial->data[0] == WORKER_COMMAND_SOURCE_CONTROL) {
                    if (!source_control_enabled || partial->len != WORKER_COMMAND_BYTES ||
                        (partial->data[1] != SOURCE_CONTROL_USER_VALUE_0 &&
                         partial->data[1] != SOURCE_CONTROL_USER_VALUE_1)) {
                        BROKER_LOG_ERROR("invalid source control command or mode\n");
                        return RECORD_READ_ERROR;
                    }
                    requested_source_control = partial->data[1];
                } else if (fd == controlled_source && partial->len >= COLLECTOR_WAIT_PREFIX_BYTES &&
                           partial->data[0] == COLLECTOR_WAIT_MARKER &&
                           partial->data[1] == COLLECTOR_WAIT_COMMAND) {
                    partial->data[partial->len] = 0;
                    requested_wait = number(partial->data + COLLECTOR_WAIT_PREFIX_BYTES);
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
            if ((!c && delimiter != SOURCE_DELIMITER_NUL) ||
                partial->len == MAX_RECORD_BYTES +
                                (fd == STDIN_FILENO ? WORKER_REPLY_PREFIX_BYTES : 0)) {
                BROKER_LOG_ERROR("invalid or oversized record dropped\n");
                partial->len = 0; partial->discard = 1;
                if (fd == STDIN_FILENO) return RECORD_READ_ERROR;
            } else partial->data[partial->len++] = (char)c;
        }
    }
    return RECORD_READ_OK;
}
/* Append input to the queue. Empty lines are no messages. Bash loses NUL bytes,
 * the announced length of such a line would never arrive. */
static void queue_messages(const char *bytes, size_t n) {
    for (size_t i = 0; i < n; ++i) {
        char c = bytes[i];
        if (c == '\n') {
            if (!messages.skip && messages.len > messages.lines) {
                messages.data[messages.len++] = c;
                messages.lines = messages.len;
                messages.reported = 0;
            }
            messages.skip = 0;
        } else if (!messages.skip) {
            /* Keep room for the newline. */
            if (c && messages.len < sizeof messages.data - 1) {
                messages.data[messages.len++] = c;
                continue;
            }
            /* One line until the next good message: the log must not fill up. */
            if (!messages.reported) {
                if (!c || !messages.lines)
                    BROKER_LOG_ERROR("message with NUL or over 4095 bytes dropped\n");
                else BROKER_LOG_ERROR("message queue is full, new messages are dropped\n");
                messages.reported = 1;
            }
            messages.len = messages.lines;
            messages.skip = 1;
        }
    }
}
static int number(const char *text) {
    char *end;
    errno = 0;
    long value = strtol(text, &end, 10);
    if (errno || !*text || *end || value < 0 || value > INT_MAX) {
        BROKER_LOG_ERROR("invalid number: %s\n", text);
        exit(INVALID_ARGUMENT_EXIT_STATUS);
    }
    return (int)value;
}
/* Becoming a subreaper keeps orphaned helper processes owned by this module.
 * No process is restarted. Cleanup is outside the update path. */
static void signal_descendants(pid_t parent, int sig) {
    char path[PROC_CHILDREN_PATH_BYTES];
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
    long long deadline = milliseconds() + CHILD_SHUTDOWN_GRACE_MS;
    for (;;) {
        int status;
        pid_t pid;
        do { pid = waitpid(-1, &status, WNOHANG); } while (pid > 0);
        if (pid < 0 && errno == ECHILD) return;
        if (milliseconds() >= deadline) break;
        struct timespec pause = {0, CHILD_REAP_POLL_NS};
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
    int source = -1, delimiter = SOURCE_DELIMITER_NEWLINE, interval = 0;
    const char *output = NULL, *message_path = NULL;
    for (int i = 1; i < argc; ++i) {
        if (!strcmp(argv[i], "--nul-source")) delimiter = SOURCE_DELIMITER_NUL;
        else if (i + 1 < argc && !strcmp(argv[i], "--aux-source")) {
            if (aux_count == MAX_AUXILIARY_COLLECTORS) return INVALID_ARGUMENT_EXIT_STATUS;
            char *pair = argv[++i], *comma = strchr(pair, ',');
            if (!comma) return INVALID_ARGUMENT_EXIT_STATUS;
            *comma = 0;
            struct auxiliary *a = &auxiliaries[aux_count++];
            a->source = number(pair); a->wait = number(comma + 1); a->deadline = -1;
            if (a->source < FIRST_APPLICATION_FD || a->wait < FIRST_APPLICATION_FD)
                return INVALID_ARGUMENT_EXIT_STATUS;
        }
        else if (!strcmp(argv[i], "--idle")) idle = 1;
        else if (!strcmp(argv[i], "--source-control")) source_control_enabled = 1;
        else if (!strcmp(argv[i], "--no-deduplicate-data")) deduplicate = 0;
        else if (i + 1 < argc && !strcmp(argv[i], "--wait-fd")) wait_fd = number(argv[++i]);
        else if (i + 1 < argc && !strcmp(argv[i], "--worker-pid")) worker_pid = number(argv[++i]);
        else if (i + 1 < argc && !strcmp(argv[i], "--source-pid")) source_pid = number(argv[++i]);
        else if (i + 1 < argc && !strcmp(argv[i], "--source-fd")) source = number(argv[++i]);
        else if (i + 1 < argc && !strcmp(argv[i], "--interval-ms")) interval = number(argv[++i]);
        else if (i + 1 < argc && !strcmp(argv[i], "--output")) output = argv[++i];
        else if (i + 1 < argc && !strcmp(argv[i], "--messages")) message_path = argv[++i];
        else {
            BROKER_LOG_ERROR("invalid argument\n");
            return INVALID_ARGUMENT_EXIT_STATUS;
        }
    }
    if (!output || (source >= 0 && source < FIRST_APPLICATION_FD) ||
        (source < 0 && !interval && !idle)) return INVALID_ARGUMENT_EXIT_STATUS;
    if (wait_fd >= 0 && wait_fd < FIRST_APPLICATION_FD)
        return INVALID_ARGUMENT_EXIT_STATUS;
    if (source_control_enabled &&
        (source < FIRST_APPLICATION_FD || wait_fd < FIRST_APPLICATION_FD ||
         source_pid <= 0 || delimiter != SOURCE_DELIMITER_NEWLINE || idle)) {
        BROKER_LOG_ERROR("source control requires a line collector and wait channel\n");
        return INVALID_ARGUMENT_EXIT_STATUS;
    }
    if (delimiter == SOURCE_DELIMITER_NUL && wait_fd >= 0) controlled_source = source;
    /* Bash exec redirections leave originals open; retain only transport ends. */
    DIR *fds_dir = opendir("/proc/self/fd");
    if (!fds_dir) { perror("module-broker: descriptors"); return EXIT_FAILURE; }
    struct dirent *entry;
    while ((entry = readdir(fds_dir))) {
        if (entry->d_name[0] == '.') continue;
        int fd = atoi(entry->d_name);
        int keep = fd <= STDERR_FILENO || fd == source || fd == wait_fd || fd == dirfd(fds_dir);
        for (int j = 0; j < aux_count; ++j)
            if (fd == auxiliaries[j].source || fd == auxiliaries[j].wait) keep = 1;
        if (!keep) close(fd);
    }
    closedir(fds_dir);
    if (worker_pid) {
        if (prctl(PR_SET_CHILD_SUBREAPER, 1)) {
            perror("module-broker: subreaper"); return EXIT_FAILURE;
        }
        atexit(cleanup_children);
    }
    /* O_RDWR: no EOF when a writer closes. */
    int message_fd = -1;
    if (message_path) {
        message_fd = open(message_path, O_RDWR | O_NONBLOCK | O_CLOEXEC);
        if (message_fd < 0) { perror("module-broker: messages"); return EXIT_FAILURE; }
    }
    if (pipe(wakefd)) { perror("module-broker: pipe"); return EXIT_FAILURE; }
    nonblock(wakefd[0]); nonblock(wakefd[1]);
    struct sigaction sa = {0};
    sa.sa_handler = wake; sigemptyset(&sa.sa_mask);
    /* Clicks by signal are gone; an old binding must not kill the module. */
    signal(SIGUSR1, SIG_IGN); signal(SIGUSR2, SIG_IGN);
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
    char notices[MAX_AUXILIARY_COLLECTORS *
                  (MAX_RECORD_BYTES + EVENT_PREFIX_BYTES) + CONTROL_RECORD_BYTES];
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
    /* Static: .bss pages take memory only once used, while zeroing these
     * records on the stack would touch all 590 KB in every module. */
    static struct record input, latest, reply, frame;
    static struct record pending, active, event;
    static struct record delivered, displayed;
    int have_delivered = 0, have_displayed = 0, after_message = 0, tick_owed = 0;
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
                    BROKER_LOG_ERROR("Bash worker exited; module stopped\n");
                    return EXIT_FAILURE;
                }
                if (child == source_pid && (!WIFEXITED(status) || WEXITSTATUS(status)))
                    BROKER_LOG_ERROR("collector exited with status %d; no restart\n",
                            WIFEXITED(status) ? WEXITSTATUS(status) :
                                                SIGNAL_EXIT_STATUS_BASE + WTERMSIG(status));
            }
        }
        if (reply_ready) {
            /* F acknowledges a callback; X also invalidates queued source data
             * and an output frame not yet started. */
            if (!frame.len || (frame.data[0] != WORKER_REPLY_FRAME &&
                               frame.data[0] != WORKER_REPLY_DISCARD)) {
                BROKER_LOG_ERROR("invalid callback reply\n");
                return EXIT_FAILURE;
            }
            if (frame.data[0] == WORKER_REPLY_DISCARD) {
                data_ready = 0;
                input.discard = input.discard || input.len != 0; input.len = 0;
                pending_ready = 0;
                if (!written) active.len = 0;
            }
            --frame.len;
            memmove(frame.data, frame.data + 1, frame.len);
            /* Each frame contains zero or more complete newline records. */
            if (frame.len && frame.data[frame.len - 1] != SOURCE_DELIMITER_NEWLINE) {
                BROKER_LOG_ERROR("renderer returned an incomplete frame\n");
                return EXIT_FAILURE;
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
        /* Priority: startup, message, data, drained source EOF, tick. After a
         * message, waiting data or an overdue tick go first. A late tick which
         * already let such data go first is next, so none of the streams holds
         * back another. After source EOF there is no new message or tick.
         * Priority does not preempt an already running Bash callback. */
        if (!busy && !event.len) {
            char kind = BROKER_EVENT_NONE;
            const char *newline = memchr(messages.data, '\n', messages.lines);
            size_t message_len = newline ? (size_t)(newline - messages.data) : 0;
            /* A repeated record is no event: drop it before the choice, or it
             * would hold back a message with nothing left to wake the loop. */
            if (data_ready && deduplicate && have_delivered && delivered.len == latest.len &&
                !memcmp(delivered.data, latest.data, latest.len)) data_ready = 0;
            int tick_due = !eof && interval && milliseconds() >= deadline;
            int tick_turn = tick_due && tick_owed && !after_message;
            if (ready) { kind = BROKER_EVENT_RENDER; ready = 0; }
            else if (newline && !eof && !tick_turn && !(after_message && (data_ready || tick_due)))
                kind = BROKER_EVENT_MESSAGE;
            else if (data_ready && !tick_turn) {
                kind = BROKER_EVENT_DATA; data_ready = 0;
                set_record(&delivered, latest.data, latest.len); have_delivered = 1;
            }
            else if (eof && !active.len && !pending_ready) {
                kind = BROKER_EVENT_EOF; ending = 1;
            }
            else if (tick_due) {
                kind = BROKER_EVENT_TICK;
                /* Skip missed periods instead of generating a catch-up burst. */
                long long now = milliseconds();
                deadline += ((now - deadline) / interval + 1) * interval;
            }
            if (kind != BROKER_EVENT_NONE) after_message = kind == BROKER_EVENT_MESSAGE;
            if (kind == BROKER_EVENT_MESSAGE) tick_owed = 1;
            if (kind == BROKER_EVENT_TICK) tick_owed = 0;
            if (kind != BROKER_EVENT_NONE) {
                size_t payload = EVENT_TYPE_BYTES +
                                 (kind == BROKER_EVENT_DATA ? latest.len :
                                  kind == BROKER_EVENT_MESSAGE ? message_len : 0);
                snprintf(event.data, EVENT_HEADER_STRING_BYTES, "%0*zu",
                         EVENT_LENGTH_DIGITS, payload);
                event.data[EVENT_LENGTH_DIGITS] = kind;
                if (kind == BROKER_EVENT_DATA)
                    memcpy(event.data + EVENT_PREFIX_BYTES, latest.data, latest.len);
                if (kind == BROKER_EVENT_MESSAGE) {
                    memcpy(event.data + EVENT_PREFIX_BYTES, messages.data, message_len);
                    messages.len -= message_len + 1;
                    messages.lines -= message_len + 1;
                    memmove(messages.data, messages.data + message_len + 1, messages.len);
                }
                event.len = EVENT_LENGTH_DIGITS + payload; sent = 0; busy = 1;
            }
        }
        /* Modules start before the multiplexer. Hold a read endpoint so opening
         * the FIFO does not fail with ENXIO before the consumer attaches. We
         * never read it; a missing/slow consumer applies bounded backpressure,
         * while the launcher owns shutdown when the bar pipeline exits. */
        if (out < 0 && active.len) {
            out = open(output, O_RDWR | O_NONBLOCK | O_CLOEXEC);
            if (out < 0) { perror("module-broker: output"); return EXIT_FAILURE; }
        }
        /* Deliver cached auxiliary updates before releasing the primary wait.
         * Bash merges A records in mod_collect_on_aux before seeing !. */
        if (wait_deadline >= 0 && milliseconds() >= wait_deadline && !notices_len) {
            for (int i = 0; i < aux_count; ++i) {
                struct auxiliary *a = &auxiliaries[i];
                if (!a->ready) continue;
                snprintf(notices + notices_len, EVENT_HEADER_STRING_BYTES, "%0*zu",
                         EVENT_LENGTH_DIGITS, a->latest.len + EVENT_TYPE_BYTES);
                notices[notices_len + EVENT_LENGTH_DIGITS] = COLLECTOR_AUXILIARY_NOTICE;
                memcpy(notices + notices_len + EVENT_PREFIX_BYTES,
                       a->latest.data, a->latest.len);
                notices_len += EVENT_PREFIX_BYTES + a->latest.len; a->ready = 0;
            }
            snprintf(notices + notices_len, EVENT_HEADER_STRING_BYTES,
                     "%0*d", EVENT_LENGTH_DIGITS, EVENT_TYPE_BYTES);
            notices[notices_len + EVENT_LENGTH_DIGITS] = COLLECTOR_WAIT_COMPLETE;
            notices_len += CONTROL_RECORD_BYTES;
            notices_sent = 0; wait_deadline = -1;
        }
        /* Fixed slots: signal pipe, primary source, worker replies, worker
         * events, output FIFO, collector control, messages. Auxiliary read/write pairs
         * follow. Negative descriptors disable currently unnecessary interests. */
        struct pollfd fds[POLL_FIXED_SLOTS + MAX_AUXILIARY_COLLECTORS * POLL_AUXILIARY_SLOTS] = {
            [POLL_WAKEUP] = {wakefd[0], POLLIN, 0},
            [POLL_PRIMARY_SOURCE] = {source >= 0 && !eof ? source : -1, POLLIN, 0},
            [POLL_WORKER_REPLY] = {STDIN_FILENO, POLLIN, 0},
            [POLL_WORKER_EVENT] = {event.len ? STDOUT_FILENO : -1, POLLOUT, 0},
            [POLL_OUTPUT] = {active.len ? out : -1, POLLOUT, 0},
            [POLL_COLLECTOR_CONTROL] = {
                requested_source_control >= 0 || notices_len ? wait_fd : -1, POLLOUT, 0
            },
            [POLL_MESSAGE] = {message_fd, POLLIN, 0}
        };
        /* Sleep until the nearest actionable deadline or I/O readiness. Do not
         * spin on an overdue worker tick while its previous callback is busy. */
        int timeout = -1;
        if (interval && !busy && !eof) {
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
            int aux_slot = POLL_FIXED_SLOTS + i * POLL_AUXILIARY_SLOTS;
            fds[aux_slot] = (struct pollfd){a->source, POLLIN, 0};
            long long delay = a->deadline < 0 ? -1 : a->deadline - milliseconds();
            fds[aux_slot + POLL_AUXILIARY_WAIT_OFFSET] = (struct pollfd){
                a->deadline >= 0 && delay <= 0 ? a->wait : -1, POLLOUT, 0
            };
            if (a->deadline >= 0 && (timeout < 0 || delay < timeout)) timeout = delay > 0 ? (int)delay : 0;
        }
        int rc = poll(fds, POLL_FIXED_SLOTS + aux_count * POLL_AUXILIARY_SLOTS, timeout);
        if (rc < 0) {
            if (errno == EINTR) continue;
            perror("module-broker: poll"); return EXIT_FAILURE;
        }
        if (fds[POLL_WAKEUP].revents) {
            char b[IO_READ_CHUNK_BYTES];
            ssize_t ignored = read(wakefd[0], b, sizeof b);
            (void)ignored;
        }
        if (fds[POLL_MESSAGE].revents) {
            char bytes[IO_READ_CHUNK_BYTES];
            ssize_t n = read(message_fd, bytes, sizeof bytes);
            if (n > 0) queue_messages(bytes, (size_t)n);
            else if (!n || (errno != EAGAIN && errno != EINTR)) {
                /* Such a descriptor stays ready for ever: stop polling it. */
                BROKER_LOG_ERROR("message input closed\n");
                close(message_fd); message_fd = -1;
            }
        }
        if (fds[POLL_PRIMARY_SOURCE].revents &&
            read_records(source, &input, &latest, delimiter, &data_ready, &eof))
            return EXIT_FAILURE;
        if (fds[POLL_WORKER_REPLY].revents) {
            if (read_records(STDIN_FILENO, &reply, &frame, SOURCE_DELIMITER_NUL,
                             &reply_ready, &reply_eof)) return EXIT_FAILURE;
            if (reply.discard) return EXIT_FAILURE;
            if (reply_eof) {
                if (worker_pid && !ending)
                    BROKER_LOG_ERROR("Bash worker output closed unexpectedly\n");
                break;
            }
        }
        /* Both worker events and FIFO frames may require several writes. The
         * saved cursors preserve framing under backpressure; EAGAIN/EINTR retry
         * on a later turn without blocking the other channels. */
        if (fds[POLL_WORKER_EVENT].revents) {
            ssize_t n = write(STDOUT_FILENO, event.data + sent, event.len - sent);
            if (n > 0) { sent += (size_t)n; if (sent == event.len) event.len = 0; }
            else if (n < 0 && errno != EAGAIN && errno != EINTR) return EXIT_FAILURE;
        }
        if (fds[POLL_OUTPUT].revents) {
            ssize_t n = write(out, active.data + written, active.len - written);
            if (n > 0) { written += (size_t)n; if (written == active.len) {
                set_record(&displayed, active.data, active.len); have_displayed = 1;
                active.len = 0; written = 0;
            } }
            else if (n < 0 && errno != EAGAIN && errno != EINTR) {
                perror("module-broker: write"); return EXIT_FAILURE;
            }
        }
        if (fds[POLL_COLLECTOR_CONTROL].revents) {
            char notice = (char)requested_source_control;
            ssize_t n = requested_source_control >= 0 ?
                write(wait_fd, &notice, SOURCE_CONTROL_VALUE_BYTES) :
                write(wait_fd, notices + notices_sent, notices_len - notices_sent);
            if (n > 0) {
                if (requested_source_control >= 0) {
                    requested_source_control = -1;
                    /* Queue the command before waking Bash: the byte survives
                     * even if the signal arrives just before its wait. */
                    if (source_pid) kill(source_pid, SIGUSR2);
                } else {
                    notices_sent += (size_t)n;
                    if (notices_sent == notices_len) notices_len = 0;
                }
            } else if (n < 0 && errno != EAGAIN && errno != EINTR) return EXIT_FAILURE;
        }
        for (int i = 0; i < aux_count; ++i) {
            struct auxiliary *a = &auxiliaries[i];
            int aux_slot = POLL_FIXED_SLOTS + i * POLL_AUXILIARY_SLOTS;
            if (fds[aux_slot].revents) {
                /* Reuse the parser while routing this source's wait request
                 * to its own deadline, preserving the primary source request. */
                int saved_source = controlled_source, saved_wait = requested_wait;
                controlled_source = a->source; requested_wait = -1;
                if (read_records(a->source, &a->input, &a->latest, SOURCE_DELIMITER_NUL,
                                 &a->ready, &a->eof)) return EXIT_FAILURE;
                if (requested_wait >= 0) a->deadline = milliseconds() + requested_wait;
                controlled_source = saved_source; requested_wait = saved_wait;
                if (a->eof) {
                    BROKER_LOG_ERROR("auxiliary collector ended; no restart\n");
                    return EXIT_FAILURE;
                }
            }
            if (fds[aux_slot + POLL_AUXILIARY_WAIT_OFFSET].revents) {
                /* One complete control record fits in PIPE_BUF: a nonblocking
                 * pipe write is atomic, so no partial-notification cursor is needed. */
                char complete_notice[CONTROL_RECORD_BYTES];
                snprintf(complete_notice, EVENT_HEADER_STRING_BYTES,
                         "%0*d", EVENT_LENGTH_DIGITS, EVENT_TYPE_BYTES);
                complete_notice[EVENT_LENGTH_DIGITS] = COLLECTOR_WAIT_COMPLETE;
                ssize_t n = write(a->wait, complete_notice, sizeof complete_notice);
                if (n == CONTROL_RECORD_BYTES) a->deadline = -1;
                else if (n < 0 && errno != EAGAIN && errno != EINTR) return EXIT_FAILURE;
            }
        }
    }
    if (out >= 0) close(out);
    return stopping ? SIGNAL_EXIT_STATUS_BASE + SIGTERM :
                      (worker_pid ? EXIT_FAILURE : EXIT_SUCCESS);
}
