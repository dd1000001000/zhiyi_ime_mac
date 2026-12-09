/* Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
 *
 * Test probe for check_scripts.sh: it plays the input method that has a dictionary mapped.
 *
 *   mapped_probe FILE READY GO [TERM_DELAY_MS]
 *
 * Maps FILE read only (MAP_SHARED, like platform/macos/file.cc), reads all of it, creates READY,
 * waits until GO exists (at most 30 s), reads all of it again and compares. Exit 0: the mapping
 * still gave the same bytes; 3: the bytes changed; 4: setup failed or timeout; 43: a read of the
 * mapping got SIGBUS. If the file's inode was shortened meanwhile, the second read gets SIGBUS,
 * which is what the check wants to show for a copy over the file and not for a replacement by a new
 * inode. The real input method would die there. The probe catches the signal and exits 43 instead:
 * a death by SIGBUS makes macOS write a crash report and show a "quit unexpectedly" dialog, and the
 * checks provoke it several times on purpose. (SIGSEGV is caught the same way: 44, which no check
 * expects.)
 *
 * SIGTERM ends it with status 42, as the real input method ends on SIGTERM (it flushes and exits):
 * a probe that got the signal before the file was touched cannot get a SIGBUS any more. Without
 * TERM_DELAY_MS the end is at once. With it the probe plays an input method that needs that long
 * to flush: it goes on running after the signal, and when the time is up it reads its whole mapping
 * one more time (the flush touches the dictionary) and only then exits 42. If the installer
 * shortened the file in that time, the flush gets SIGBUS (43); that is what a preinstall that does
 * not wait for the process to be gone leads to.
 * Not part of any product build. */
#include <fcntl.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

static volatile sig_atomic_t g_term = 0;
static long g_term_delay_ms = 0;

static unsigned long sum(const volatile unsigned char *p, off_t n) {
    unsigned long s = 0;
    for (off_t i = 0; i < n; i++) s = s * 31 + p[i];
    return s;
}

static void on_fault(int signal_number) {
    _exit(signal_number == SIGBUS ? 43 : 44);
}

static void on_term(int signal_number) {
    (void)signal_number;
    if (g_term_delay_ms <= 0) _exit(42);
    g_term = 1;
}

int main(int argc, char **argv) {
    if (argc != 4 && argc != 5) return 4;
    if (argc == 5) g_term_delay_ms = atol(argv[4]);
    signal(SIGTERM, on_term);
    signal(SIGBUS, on_fault);
    signal(SIGSEGV, on_fault);
    int fd = open(argv[1], O_RDONLY);
    struct stat st;
    if (fd < 0 || fstat(fd, &st) != 0 || st.st_size <= 0) return 4;
    void *m = mmap(NULL, (size_t)st.st_size, PROT_READ, MAP_SHARED, fd, 0);
    close(fd); /* the mapping keeps the inode, as in the engine */
    if (m == MAP_FAILED) return 4;
    unsigned long before = sum(m, st.st_size);
    int ready = open(argv[2], O_WRONLY | O_CREAT | O_TRUNC, 0600);
    if (ready < 0) return 4;
    close(ready);
    for (int i = 0; i < 300 && !g_term && access(argv[3], F_OK) != 0; i++) usleep(100000);
    if (g_term) {
        /* a slow flush: the signal is not obeyed at once; then the mapping is read once more */
        struct timespec pause = {g_term_delay_ms / 1000, (g_term_delay_ms % 1000) * 1000000L};
        nanosleep(&pause, NULL);
        (void)sum(m, st.st_size);
        _exit(42);
    }
    if (access(argv[3], F_OK) != 0) return 4;
    unsigned long after = sum(m, st.st_size);
    printf("%s\n", before == after ? "same bytes" : "bytes changed");
    return before == after ? 0 : 3;
}
