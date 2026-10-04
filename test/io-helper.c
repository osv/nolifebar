/* Test-only process/channel supervisor. Requests are ASCII headers followed by
 * length-counted bytes; replies are OK <length>\n<bytes>\0 or ERR <message>\n\0.
 * Only explicit reads consume FIFO output, so backpressure tests stay real. */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/prctl.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#define LIMIT (8 * 1024 * 1024)
#define SLOTS 128
struct channel { char name[64]; int fd; } channels[SLOTS];
struct process { char name[64]; pid_t pid; int done, status; } processes[SLOTS];
static int nc, np;
static char error[256];
static long long now(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return t.tv_sec * 1000LL + t.tv_nsec / 1000000;
}
static int failure(const char *s) {
    snprintf(error, sizeof error, "%s: %s", s, strerror(errno));
    return -1;
}
static int ready(int fd, short events, long long deadline) {
    for (;;) {
        int ms = (int)(deadline - now());
        if (ms <= 0) { errno = ETIMEDOUT; return failure("channel deadline"); }
        struct pollfd p = {fd, events, 0};
        int r = poll(&p, 1, ms);
        if (r > 0) return 0;
        if (r < 0 && errno == EINTR) continue;
        if (!r) errno = ETIMEDOUT;
        return failure("poll");
    }
}
static int transfer(int fd, char *data, size_t n, int writing, long long deadline) {
    while (n) {
        if (ready(fd, writing ? POLLOUT : POLLIN, deadline)) return -1;
        ssize_t k = writing ? write(fd, data, n) : read(fd, data, n);
        if (k < 0 && (errno == EINTR || errno == EAGAIN)) continue;
        if (k <= 0) { if (!k) errno = EPIPE; return failure(writing ? "write" : "read/EOF"); }
        data += k; n -= (size_t)k;
    }
    return 0;
}
static int add_channel(const char *name, int fd) {
    for (int i = 0; i < nc; i++) if (!strcmp(channels[i].name, name)) {
        if (channels[i].fd >= 0) close(channels[i].fd);
        channels[i].fd = fd; return fd;
    }
    if (nc == SLOTS) { errno = ENOSPC; return failure("channel slots"); }
    snprintf(channels[nc].name, sizeof channels[nc].name, "%s", name);
    channels[nc++].fd = fd;
    return fd;
}
static int channel(const char *name) {
    for (int i = 0; i < nc; i++) if (!strcmp(channels[i].name, name) && channels[i].fd >= 0) return channels[i].fd;
    errno = EBADF; return failure(name);
}
static struct process *process(const char *name) {
    for (int i = 0; i < np; i++) if (!strcmp(processes[i].name, name)) return &processes[i];
    errno = ESRCH; failure(name); return NULL;
}
static int update(struct process *p) {
    if (!p->done) {
        int status;
        pid_t r = waitpid(p->pid, &status, WNOHANG);
        if (r == p->pid) {
            p->done = 1;
            p->status = WIFEXITED(status) ? WEXITSTATUS(status) : 128 + WTERMSIG(status);
        }
    }
    return p->done;
}
static void cleanup(void) {
    for (int i = 0; i < np; i++) kill(-processes[i].pid, SIGTERM);
    long long end = now() + 200;
    while (now() < end) { while (waitpid(-1, NULL, WNOHANG) > 0) {} usleep(5000); }
    for (int i = 0; i < np; i++) kill(-processes[i].pid, SIGKILL);
    for (int i = 0; i < nc; i++) if (channels[i].fd >= 0) close(channels[i].fd);
    /* setsid descendants can escape the original group. The subreaper owns
     * them after their parents exit; kill and reap these children with a bound. */
    end = now() + 2000;
    while (now() < end) {
        char path[128];
        snprintf(path, sizeof path, "/proc/%d/task/%d/children", getpid(), getpid());
        FILE *children = fopen(path, "r");
        if (children) {
            int child;
            while (fscanf(children, "%d", &child) == 1) kill(child, SIGKILL);
            fclose(children);
        }
        pid_t r;
        do { r = waitpid(-1, NULL, WNOHANG); } while (r > 0);
        if (r < 0 && errno == ECHILD) break;
        usleep(5000);
    }
}
static int spawn(const char *name, const char *path, int source, const char *envfile, char *out) {
    int in[2], stdout_pipe[2], err[2], src[2];
    if (np == SLOTS) { errno = ENOSPC; return failure("process slots"); }
    if (pipe2(in, O_CLOEXEC) || pipe2(stdout_pipe, O_CLOEXEC) || pipe2(err, O_CLOEXEC) || pipe2(src, O_CLOEXEC)) return failure("pipe");
    pid_t pid = fork();
    if (pid < 0) return failure("fork");
    if (!pid) {
        setpgid(0, 0);
        signal(SIGPIPE, SIG_DFL);
        dup2(in[0], 0); dup2(stdout_pipe[1], 1); dup2(err[1], 2);
        if (source) dup2(src[0], 3);
        /* CLOEXEC also applies to fixture channels opened after startup. */
        const char *bash = getenv("TEST_BASH");
        execl(bash, bash, "-c", "source \"$1\"; exec \"$TEST_BASH\" \"$2\"", "fixture", envfile, path, (char *)NULL);
        _exit(127);
    }
    setpgid(pid, pid);
    close(in[0]); close(stdout_pipe[1]); close(err[1]); close(src[0]);
    char key[64];
    const char *suffix[] = {"in", "out", "err", "source"};
    int fds[] = {in[1], stdout_pipe[0], err[0], src[1]};
    for (int i = 0; i < 4; i++) {
        snprintf(key, sizeof key, "%s.%s", name, suffix[i]);
        fcntl(fds[i], F_SETFL, O_NONBLOCK);
        add_channel(key, fds[i]);
    }
    snprintf(processes[np].name, sizeof processes[np].name, "%s", name);
    processes[np++].pid = pid;
    return sprintf(out, "%d", pid);
}
int main(void) {
    signal(SIGPIPE, SIG_IGN);
    prctl(PR_SET_CHILD_SUBREAPER, 1);
    atexit(cleanup);
    char *header = NULL, *data = malloc(LIMIT + 1), *out = malloc(LIMIT + 1);
    size_t cap = 0;
    if (!data || !out) return 1;
    setvbuf(stdin, NULL, _IONBF, 0);
    while (getline(&header, &cap, stdin) > 0) {
        char cmd[32] = "", name[64] = "", arg[4096] = "", extra[4096] = "";
        long number = 0, timeout = 3000;
        int result = 0;
        error[0] = 0;
        sscanf(header, "%31s %63s %4095s %4095s", cmd, name, arg, extra);
        if (!strcmp(cmd, "spawn")) {
            char envfile[4096]; int source;
            if (sscanf(header, "%*s %63s %4095s %d %4095s", name, arg, &source, envfile) != 4) { errno=EINVAL; result=failure("spawn header"); }
            else result = spawn(name, arg, source, envfile, out);
        } else if (!strcmp(cmd, "open")) {
            int fd = open(arg, O_RDWR | O_NONBLOCK | O_CLOEXEC);
            if (fd < 0) result = failure("open");
            else if (add_channel(name, fd) < 0) result = -1;
        } else if (!strcmp(cmd, "close")) {
            int fd = channel(name);
            if (fd < 0) result = -1;
            else { close(fd); for (int i=0;i<nc;i++) if (!strcmp(channels[i].name,name)) channels[i].fd=-1; }
        } else if (!strcmp(cmd, "size")) {
            int fd = channel(name);
            if (fd < 0 || fcntl(fd, F_SETPIPE_SZ, atoi(arg)) < 0) result=failure("pipe size");
        } else if (!strcmp(cmd, "send")) {
            number = strtol(arg, NULL, 10);
            if (number < 0 || number > LIMIT) { errno=EINVAL; result=failure("payload size"); }
            else if (fread(data, 1, (size_t)number, stdin) != (size_t)number) break;
            else { int fd = channel(name); result = fd < 0 ? -1 : transfer(fd, data, (size_t)number, 1, now()+3000); }
        } else if (!strcmp(cmd, "line") || !strcmp(cmd, "event")) {
            int fd = channel(name); timeout = *arg ? atol(arg) : 3000;
            long long deadline = now() + timeout;
            if (fd < 0) result = -1;
            else if (!strcmp(cmd,"event")) {
                char length[9] = {0};
                if (transfer(fd, length, 8, 0, deadline)) result=-1;
                else {
                    char *end; long n=strtol(length, &end, 10);
                    if (*end || n < 0 || n > LIMIT) { errno=EINVAL; result=failure("event length"); }
                    else if (transfer(fd,out,(size_t)n,0,deadline)) result=-1;
                    else result=(int)n;
                }
            } else {
                while (result < LIMIT) {
                    if (transfer(fd, out+result, 1, 0, deadline)) { result=-1; break; }
                    if (out[result++] == '\n') break;
                }
                if (result == LIMIT && out[result-1] != '\n') { errno=EOVERFLOW; result=failure("line too large"); }
            }
        } else if (!strcmp(cmd,"quiet")) {
            int fd=channel(name); timeout=*arg?atol(arg):80;
            if (fd<0) result=-1;
            else { struct pollfd p={fd,POLLIN,0}; int r; do { r=poll(&p,1,(int)timeout); } while(r<0 && errno==EINTR);
                if (r) { errno=r<0?errno:EEXIST; result=failure("unexpected channel activity"); } }
        } else if (!strcmp(cmd,"drain")) {
            int fd=channel(name);
            if(fd<0) result=-1;
            else while(result<LIMIT) {
                ssize_t n=read(fd,out+result,(size_t)(LIMIT-result));
                if(n>0) result+=(int)n;
                else if(n<0 && errno==EINTR) continue;
                else if(n==0 || errno==EAGAIN) break;
                else { result=failure("drain"); break; }
            }
        } else if (!strcmp(cmd,"signal")) {
            if(kill((pid_t)atol(name),atoi(arg))) result=failure("kill");
        } else if (!strcmp(cmd,"wait") || !strcmp(cmd,"alive")) {
            struct process *p=process(name);
            if(!p) result=-1;
            else if(!strcmp(cmd,"alive")) {
                if(update(p)) { errno=ESRCH; result=failure("process exited"); }
            } else {
                long long deadline=now()+(*arg?atol(arg):3000);
                while(!update(p) && now()<deadline) usleep(1000);
                if(!p->done) { errno=ETIMEDOUT; result=failure("process exit"); }
                else result=sprintf(out,"%d",p->status);
            }
        } else if (!strcmp(cmd,"clock")) result=sprintf(out,"%lld",now());
        else if (!strcmp(cmd,"clock-us")) {
            struct timespec t;
            clock_gettime(CLOCK_MONOTONIC, &t);
            result=sprintf(out,"%lld",t.tv_sec * 1000000LL + t.tv_nsec / 1000);
        }
        else if (!strcmp(cmd,"sleep")) { number=atol(name); if(number<0 || number>60000) { errno=EINVAL; result=failure("sleep duration"); } else usleep((useconds_t)number*1000); }
        else { errno=EINVAL; result=failure("unknown command"); }
        if(result<0) printf("ERR %s\n",error);
        else { printf("OK %d\n",result); fwrite(out,1,(size_t)result,stdout); }
        putchar(0); fflush(stdout);
    }
    free(header); free(data); free(out);
    return 0;
}
