// Exact Linux x86_64 user-instruction counter for tools/bench_njson.
// Adapted from the provided ptrace single-step helper: `step <program> [args]`
// prints "<instructions> <exit>". `--phases` uses Odin debug_trap (int3) markers
// between phases and prints "PHASE <index> <instructions>" and "EXIT <code>",
// running freely between markers and single-stepping only measured phases.
#ifndef __linux__
#error "step.c is Linux-only"
#endif
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/personality.h>
#include <sys/ptrace.h>
#include <sys/user.h>
#include <sys/wait.h>
#include <unistd.h>

static int spawn_traced(char **argv) {
	pid_t p = fork();
	if (p < 0) return -1;
	if (!p) {
		int d = open("/dev/null", O_WRONLY);
		dup2(d, 1);
		dup2(d, 2);
		int per = personality(0xffffffff);
		if (per != -1) personality(per | ADDR_NO_RANDOMIZE);
		ptrace(PTRACE_TRACEME, 0, 0, 0);
		execv(argv[0], argv);
		_exit(127);
	}
	return p;
}

// Odin debug_trap emits x86 int3 (0xcc). At a stop RIP points past int3, but
// before stepping RIP points at the next instruction, so skip at current RIP.
// Returns 1 when skipped, 0 when absent, -1 on error.
static int skip_marker(pid_t p) {
	struct user_regs_struct r;
	if (ptrace(PTRACE_GETREGS, p, 0, &r)) return -1;
	errno = 0;
	long w = ptrace(PTRACE_PEEKTEXT, p, (void *)r.rip, 0);
	if (errno) return -1;
	if ((w & 0xff) != 0xcc) return 0;
	r.rip += 1;
	if (ptrace(PTRACE_SETREGS, p, 0, &r)) return -1;
	return 1;
}

static int step_single(int argc, char **argv) {
	(void)argc;
	int p = spawn_traced(argv);
	if (p < 0) { perror("fork"); return 2; }
	int status;
	long long n = 0;
	if (waitpid(p, &status, 0) < 0) return 2;
	while (!WIFEXITED(status) && !WIFSIGNALED(status)) {
		int g = WIFSTOPPED(status) ? WSTOPSIG(status) : 0;
		if (g == 5) g = 0;
		if (ptrace(PTRACE_SINGLESTEP, p, 0, g)) break;
		n++;
		if (waitpid(p, &status, 0) < 0) break;
	}
	printf("%lld %d\n", n, WIFEXITED(status) ? WEXITSTATUS(status) : -1);
	return 0;
}

static int step_phases(int argc, char **argv) {
	(void)argc;
	int p = spawn_traced(argv);
	if (p < 0) { perror("fork"); return 2; }
	int status;
	if (waitpid(p, &status, 0) < 0) return 2;
	if (!WIFSTOPPED(status)) {
		fprintf(stderr, "step: child did not stop after exec\n");
		return 2;
	}
	if (ptrace(PTRACE_CONT, p, 0, 0)) { perror("ptrace cont"); return 2; }
	long long count = 0;
	long long phase = 0;
	int stepping = 0;
	for (;;) {
		if (waitpid(p, &status, 0) < 0) { perror("waitpid"); return 2; }
		if (WIFEXITED(status)) {
			printf("EXIT %d\n", WEXITSTATUS(status));
			fflush(stdout);
			return WEXITSTATUS(status) == 0 ? 0 : 1;
		}
		if (WIFSIGNALED(status)) {
			printf("EXIT %d\n", -WTERMSIG(status));
			fflush(stdout);
			return 1;
		}
		if (!WIFSTOPPED(status)) continue;
		int sig = WSTOPSIG(status);
		if (!stepping) {
			if (sig == SIGTRAP) {
				stepping = 1;
				count = 0;
				int m = skip_marker(p);
				if (m < 0) return 2;
				if (m == 1) {
					printf("PHASE %lld 0\n", phase++);
					fflush(stdout);
					stepping = 0;
					if (ptrace(PTRACE_CONT, p, 0, 0)) return 2;
				} else if (ptrace(PTRACE_SINGLESTEP, p, 0, 0)) {
					perror("ptrace singlestep");
					return 2;
				}
			} else {
				int forward = sig == SIGILL ? 0 : sig;
				if (ptrace(PTRACE_CONT, p, 0, forward)) return 2;
			}
		} else {
			if (sig != SIGTRAP) {
				fprintf(stderr, "step: expected singlestep SIGTRAP, got %d\n", sig);
				return 2;
			}
			count++;
			int m = skip_marker(p);
			if (m < 0) return 2;
			if (m == 1) {
				printf("PHASE %lld %lld\n", phase++, count);
				fflush(stdout);
				stepping = 0;
				count = 0;
				if (ptrace(PTRACE_CONT, p, 0, 0)) return 2;
			} else if (ptrace(PTRACE_SINGLESTEP, p, 0, 0)) {
				perror("ptrace singlestep");
				return 2;
			}
		}
	}
}

int main(int argc, char **argv) {
	if (argc < 2) {
		fprintf(stderr, "usage: step [--phases] <program> [args...]\n");
		return 2;
	}
	if (!strcmp(argv[1], "--phases")) {
		if (argc < 3) {
			fprintf(stderr, "usage: step --phases <program> [args...]\n");
			return 2;
		}
		return step_phases(argc - 2, argv + 2);
	}
	return step_single(argc - 1, argv + 1);
}
