// LD_PRELOAD shim for the stock USB gadget HAL.
//
// Hooks open()/write() so that every time the HAL binds the gadget (a write
// other than "none" to the UDC file), the extra functions configured by the
// user (HID keyboard, CDC-ACM, mass storage) are created and linked into
// configs/b.1 alongside whatever the HAL linked itself. This keeps Android's
// USB framework (tethering, adb, mtp...) working because the stock HAL
// stays in charge, while our extras ride along on each bind.
//
// Rules learned the hard way (see README):
//  - configfs links/attributes can only change while the UDC is unbound;
//  - never rmdir function dirs (kernel deadlock); only create & unlink;
//  - /dev/hidg0 must be mknod'ed manually; never create it as a plain file.

#define _GNU_SOURCE
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <fcntl.h>
#include <errno.h>
#include <dirent.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <sys/sysmacros.h>

#ifndef SYS_openat
#error "need SYS_openat"
#endif

#define GADGET   "/config/usb_gadget/g1"
#define FUNCS    GADGET "/functions"
#define CONFIGS  GADGET "/configs/b.1"
#define UDC_SUFFIX "/usb_gadget/g1/UDC"

#define MAXFD 4096
static volatile unsigned char fd_state[MAXFD]; // 0 unknown, 1 not-udc, 2 udc
static __thread int g_guard;

// Boot keyboard report descriptor (63 bytes), kept in sync with lib/hid-kbd.desc
static const unsigned char HID_DESC[63] = {
  0x05,0x01,0x09,0x06,0xa1,0x01,0x05,0x07,0x19,0xe0,0x29,0xe7,
  0x15,0x00,0x25,0x01,0x75,0x01,0x95,0x08,0x81,0x02,0x95,0x01,
  0x75,0x08,0x81,0x01,0x95,0x05,0x75,0x01,0x05,0x08,0x19,0x01,
  0x29,0x05,0x91,0x02,0x95,0x01,0x75,0x03,0x91,0x01,0x95,0x06,
  0x75,0x08,0x15,0x00,0x25,0x65,0x05,0x07,0x19,0x00,0x29,0x65,
  0x81,0x00,0xc0
};

static const char *state_dir(void) {
  const char *s = getenv("USB_GADGET_STATE");
  return (s && *s) ? s : "/data/adb/usb-gadget";
}

static void logmsg(const char *fmt, ...) {
  char line[512];
  int n = snprintf(line, sizeof line, "shim: ");
  va_list ap;
  va_start(ap, fmt);
  int m = vsnprintf(line + n, sizeof line - (size_t)n - 1, fmt, ap);
  va_end(ap);
  if (m < 0) return;
  size_t len = (size_t)n + (size_t)m;
  if (len > sizeof line - 2) len = sizeof line - 2;
  line[len++] = '\n';
  char path[300];
  snprintf(path, sizeof path, "%s/log", state_dir());
  int fd = (int)syscall(SYS_openat, AT_FDCWD, path, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0644);
  if (fd < 0) return;
  syscall(SYS_write, fd, line, len);
  syscall(SYS_close, fd);
}

// ---- raw file helpers (never call libc open/write from here) ----

static int raw_open(const char *p, int flags, mode_t mode) {
  return (int)syscall(SYS_openat, AT_FDCWD, p, flags | O_CLOEXEC, mode);
}

static int rfile(const char *p, char *buf, size_t sz) {
  int fd = raw_open(p, O_RDONLY, 0);
  if (fd < 0) return -1;
  long r = syscall(SYS_read, fd, buf, sz - 1);
  syscall(SYS_close, fd);
  if (r < 0) return -1;
  buf[r] = 0;
  return (int)r;
}

static int wfile(const char *p, const void *d, size_t n) {
  int fd = raw_open(p, O_WRONLY, 0);
  if (fd < 0) return -1;
  long r = syscall(SYS_write, fd, d, n);
  syscall(SYS_close, fd);
  return r == (long)n ? 0 : -1;
}

static int wstr(const char *p, const char *s) { return wfile(p, s, strlen(s)); }

static int exists(const char *p) {
  return syscall(SYS_faccessat, AT_FDCWD, p, F_OK, 0) == 0;
}

static int mkdir_p1(const char *p) {
  if (exists(p)) return 0;
  long r = syscall(SYS_mkdirat, AT_FDCWD, p, 0777);
  return (r == 0 || errno == EEXIST) ? 0 : -1;
}

static int is_udc_path(const char *p) {
  if (!p) return 0;
  size_t a = strlen(p), b = strlen(UDC_SUFFIX);
  return a >= b && strcmp(p + a - b, UDC_SUFFIX) == 0;
}

// ---- config ----

struct cfg {
  int hid, acm, storage, storage_ro;
  char image[256];
};

static void load_cfg(struct cfg *c) {
  memset(c, 0, sizeof *c);
  c->storage_ro = 1;
  snprintf(c->image, sizeof c->image, "%s/storage.img", state_dir());
  char path[300], buf[2048];
  snprintf(path, sizeof path, "%s/config", state_dir());
  if (rfile(path, buf, sizeof buf) <= 0) return;
  char *save = NULL;
  for (char *ln = strtok_r(buf, "\n", &save); ln; ln = strtok_r(NULL, "\n", &save)) {
    while (*ln == ' ' || *ln == '\t') ln++;
    if (*ln == '#' || !*ln) continue;
    char *eq = strchr(ln, '=');
    if (!eq) continue;
    *eq = 0;
    char *k = ln, *v = eq + 1;
    size_t kl = strlen(k);
    while (kl > 0 && (k[kl - 1] == ' ' || k[kl - 1] == '\t')) k[--kl] = 0;
    while (*v == ' ' || *v == '\t') v++;
    size_t vl = strlen(v);
    while (vl > 0 && (v[vl - 1] == ' ' || v[vl - 1] == '\t' || v[vl - 1] == '\r')) v[--vl] = 0;
    if (strcmp(k, "hid") == 0) c->hid = atoi(v) ? 1 : 0;
    else if (strcmp(k, "acm") == 0) c->acm = atoi(v) ? 1 : 0;
    else if (strcmp(k, "storage") == 0) c->storage = atoi(v) ? 1 : 0;
    else if (strcmp(k, "storage_ro") == 0) c->storage_ro = atoi(v) ? 1 : 0;
    else if (strcmp(k, "storage_image") == 0 && *v) {
      strncpy(c->image, v, sizeof c->image - 1);
      c->image[sizeof c->image - 1] = 0;
    }
  }
}

// ---- configfs helpers ----

// Find slot number (N of configs/b.1/function<N>) linking functions/<fname>, or -1.
static int linked_slot(const char *fname) {
  int dfd = raw_open(CONFIGS, O_RDONLY | O_DIRECTORY, 0);
  if (dfd < 0) return -1;
  char dbuf[2048];
  int found = -1;
  for (;;) {
    long n = syscall(SYS_getdents64, dfd, dbuf, sizeof dbuf);
    if (n <= 0) break;
    for (long off = 0; off < n;) {
      struct dirent64 *d = (struct dirent64 *)(dbuf + off);
      off += d->d_reclen;
      if (strncmp(d->d_name, "function", 8) != 0) continue;
      char linkpath[300], target[512];
      snprintf(linkpath, sizeof linkpath, "%s/%s", CONFIGS, d->d_name);
      long r = syscall(SYS_readlinkat, AT_FDCWD, linkpath, target, sizeof target - 1);
      if (r <= 0) continue;
      target[r] = 0;
      const char *base = strrchr(target, '/');
      base = base ? base + 1 : target;
      if (strcmp(base, fname) == 0) {
        const char *num = d->d_name + 8;
        char *end = NULL;
        long slot = strtol(num, &end, 10);
        if (end != num && *end == 0 && slot >= 0) found = (int)slot;
      }
    }
  }
  syscall(SYS_close, dfd);
  return found;
}

static void unlink_slot(int slot) {
  char full[300];
  snprintf(full, sizeof full, "%s/function%d", CONFIGS, slot);
  syscall(SYS_unlinkat, AT_FDCWD, full, 0);
}

static int slot_used(int slot) {
  char full[300];
  snprintf(full, sizeof full, "%s/function%d", CONFIGS, slot);
  return exists(full);
}

// Allocate the highest free slot in 15..3. HAL links its own functions from
// 0 upward, so starting high avoids symlink EEXIST collisions.
static int alloc_slot(void) {
  for (int s = 15; s >= 3; s--)
    if (!slot_used(s)) return s;
  return -1;
}

static int link_func(const char *fname, int slot) {
  char full[300], target[300];
  snprintf(full, sizeof full, "%s/function%d", CONFIGS, slot);
  snprintf(target, sizeof target, "%s/%s", FUNCS, fname);
  long r = syscall(SYS_symlinkat, target, AT_FDCWD, full);
  if (r != 0) {
    logmsg("symlink %s -> %s failed: %s", fname, full, strerror(errno));
    return -1;
  }
  return 0;
}

// ---- per-function reconcile ----

static void do_hid(const struct cfg *c) {
  int slot = linked_slot("hid.usb0");
  if (!c->hid) {
    if (slot >= 0) { unlink_slot(slot); logmsg("hid unlinked"); }
    return;
  }
  if (slot >= 0) {
    char buf[4096];
    int n = rfile(FUNCS "/hid.usb0/report_desc", buf, sizeof buf);
    if (n >= 63 && memcmp(buf, HID_DESC, 63) == 0) return; // already good
    unlink_slot(slot);
    slot = -1;
  }
  if (mkdir_p1(FUNCS "/hid.usb0") != 0) {
    logmsg("mkdir hid.usb0 failed: %s", strerror(errno));
    return;
  }
  if (wfile(FUNCS "/hid.usb0/report_desc", HID_DESC, sizeof HID_DESC) != 0 ||
      wstr(FUNCS "/hid.usb0/protocol", "1\n") != 0 ||
      wstr(FUNCS "/hid.usb0/subclass", "1\n") != 0 ||
      wstr(FUNCS "/hid.usb0/report_length", "8\n") != 0) {
    logmsg("hid attrs failed: %s", strerror(errno));
    return;
  }
  slot = alloc_slot();
  if (slot < 0 || link_func("hid.usb0", slot) != 0) return;
  logmsg("hid linked at function%d", slot);
}

static void do_acm(const struct cfg *c) {
  int slot = linked_slot("acm.GS0");
  if (!c->acm) {
    if (slot >= 0) { unlink_slot(slot); logmsg("acm unlinked"); }
    return;
  }
  if (slot >= 0) return;
  if (mkdir_p1(FUNCS "/acm.GS0") != 0) {
    logmsg("mkdir acm.GS0 failed: %s", strerror(errno));
    return;
  }
  slot = alloc_slot();
  if (slot < 0 || link_func("acm.GS0", slot) != 0) return;
  logmsg("acm linked at function%d", slot);
}

static void do_storage(const struct cfg *c) {
  int slot = linked_slot("mass_storage.0");
  int have_img = exists(c->image);
  if (!c->storage || !have_img) {
    if (slot >= 0) { unlink_slot(slot); logmsg("storage unlinked"); }
    if (c->storage && !have_img) logmsg("storage image %s missing; skipped", c->image);
    return;
  }
  const char *ro = c->storage_ro ? "1\n" : "0\n";
  char filewant[300];
  snprintf(filewant, sizeof filewant, "%s\n", c->image);
  if (slot >= 0) {
    char b1[64], b2[300];
    int ok = rfile(FUNCS "/mass_storage.0/lun.0/ro", b1, sizeof b1) > 0 &&
             strcmp(b1, ro) == 0 &&
             rfile(FUNCS "/mass_storage.0/lun.0/file", b2, sizeof b2) > 0 &&
             strcmp(b2, filewant) == 0;
    if (ok) return;
    unlink_slot(slot);
    slot = -1;
  }
  if (mkdir_p1(FUNCS "/mass_storage.0") != 0 ||
      mkdir_p1(FUNCS "/mass_storage.0/lun.0") != 0) {
    logmsg("mkdir mass_storage failed: %s", strerror(errno));
    return;
  }
  wstr(FUNCS "/mass_storage.0/lun.0/file", "\n"); // ensure ejected before ro change
  wstr(FUNCS "/mass_storage.0/lun.0/ro", ro);
  wstr(FUNCS "/mass_storage.0/lun.0/removable", "1\n");
  if (wstr(FUNCS "/mass_storage.0/lun.0/file", filewant) != 0) {
    logmsg("storage file write failed: %s", strerror(errno));
    return;
  }
  slot = alloc_slot();
  if (slot < 0 || link_func("mass_storage.0", slot) != 0) return;
  logmsg("storage linked at function%d (%s, ro=%d)", slot, c->image, c->storage_ro);
}

static void reconcile(void) {
  struct cfg c;
  load_cfg(&c);
  do_hid(&c);
  do_acm(&c);
  do_storage(&c);
}

// ---- /dev nodes (HAL domain cannot create them; we run in ksu domain) ----

static void mknod_from_sysfs(const char *syspath, const char *devpath, mode_t mode) {
  if (exists(devpath)) return;
  char buf[64];
  if (rfile(syspath, buf, sizeof buf) <= 0) return;
  unsigned int maj = 0, min = 0;
  if (sscanf(buf, "%u:%u", &maj, &min) != 2) return;
  long r = syscall(SYS_mknodat, AT_FDCWD, devpath, S_IFCHR | mode, makedev(maj, min));
  if (r == 0) logmsg("mknod %s (%u:%u)", devpath, maj, min);
  else logmsg("mknod %s failed: %s", devpath, strerror(errno));
}

static void ensure_nodes(void) {
  mknod_from_sysfs("/sys/class/hidg/hidg0/dev", "/dev/hidg0", 0600);
  char pn[32];
  if (rfile(FUNCS "/acm.GS0/port_num", pn, sizeof pn) > 0) {
    int port = atoi(pn);
    if (port >= 0 && port < 16) {
      char sp[64], dp[64], statepath[300];
      snprintf(sp, sizeof sp, "/sys/class/tty/ttyGS%d/dev", port);
      snprintf(dp, sizeof dp, "/dev/ttyGS%d", port);
      mknod_from_sysfs(sp, dp, 0660);
      snprintf(statepath, sizeof statepath, "%s/acm_dev", state_dir());
      char line[80];
      snprintf(line, sizeof line, "%s\n", dp);
      wstr(statepath, line);
    }
  }
}

// ---- interposed libc entry points ----

static int do_openat(int dirfd, const char *path, int flags, mode_t mode) {
  int fd = (int)syscall(SYS_openat, dirfd, path, flags, mode);
  if (fd >= 0 && fd < MAXFD) {
    int udc = is_udc_path(path);
    __atomic_store_n(&fd_state[fd], (unsigned char)(udc ? 2 : 1), __ATOMIC_RELAXED);
    if (udc) logmsg("tracking UDC fd=%d", fd);
  }
  return fd;
}

int open(const char *path, int flags, ...) {
  mode_t mode = 0;
  if (flags & (O_CREAT | O_TMPFILE)) {
    va_list ap;
    va_start(ap, flags);
    mode = (mode_t)va_arg(ap, int);
    va_end(ap);
  }
  return do_openat(AT_FDCWD, path, flags, mode);
}

int open64(const char *path, int flags, ...) {
  mode_t mode = 0;
  if (flags & (O_CREAT | O_TMPFILE)) {
    va_list ap;
    va_start(ap, flags);
    mode = (mode_t)va_arg(ap, int);
    va_end(ap);
  }
  return do_openat(AT_FDCWD, path, flags, mode);
}

int openat(int dirfd, const char *path, int flags, ...) {
  mode_t mode = 0;
  if (flags & (O_CREAT | O_TMPFILE)) {
    va_list ap;
    va_start(ap, flags);
    mode = (mode_t)va_arg(ap, int);
    va_end(ap);
  }
  return do_openat(dirfd, path, flags, mode);
}

int openat64(int dirfd, const char *path, int flags, ...) {
  mode_t mode = 0;
  if (flags & (O_CREAT | O_TMPFILE)) {
    va_list ap;
    va_start(ap, flags);
    mode = (mode_t)va_arg(ap, int);
    va_end(ap);
  }
  return do_openat(dirfd, path, flags, mode);
}

int __open_2(const char *path, int flags) { return do_openat(AT_FDCWD, path, flags, 0); }

int __openat_2(int dirfd, const char *path, int flags) { return do_openat(dirfd, path, flags, 0); }

static unsigned char probe_fd(int fd) {
  char link[64], target[512];
  snprintf(link, sizeof link, "/proc/self/fd/%d", fd);
  long r = syscall(SYS_readlinkat, AT_FDCWD, link, target, sizeof target - 1);
  unsigned char st = 1;
  if (r > 0) {
    target[r] = 0;
    if (is_udc_path(target)) st = 2;
  }
  if (fd >= 0 && fd < MAXFD) __atomic_store_n(&fd_state[fd], st, __ATOMIC_RELAXED);
  return st;
}

ssize_t write(int fd, const void *buf, size_t count) {
  if (fd >= 0 && fd < MAXFD && count > 0) {
    unsigned char st = __atomic_load_n(&fd_state[fd], __ATOMIC_RELAXED);
    if (st == 0) st = probe_fd(fd);
    if (st == 2 && count < 512) {
      char tmp[64];
      size_t n = count < sizeof tmp - 1 ? count : sizeof tmp - 1;
      memcpy(tmp, buf, n);
      tmp[n] = 0;
      char *s = tmp;
      while (*s == ' ' || *s == '\t' || *s == '\n' || *s == '\r') s++;
      size_t l = strlen(s);
      while (l > 0 && (s[l - 1] == '\n' || s[l - 1] == '\r' || s[l - 1] == ' ')) s[--l] = 0;
      if (l > 0 && strcmp(s, "none") != 0 && !g_guard) {
        logmsg("UDC bind '%s': reconciling", s);
        g_guard = 1;
        reconcile();
        g_guard = 0;
        ssize_t r = syscall(SYS_write, fd, buf, count);
        if (r > 0) {
          g_guard = 1;
          ensure_nodes();
          g_guard = 0;
        }
        return r;
      }
    }
  }
  return syscall(SYS_write, fd, buf, count);
}

// Fortified write in case the HAL was built with _FORTIFY_SOURCE.
ssize_t __write_chk(int fd, const void *buf, size_t count, size_t bos);

ssize_t __write_chk(int fd, const void *buf, size_t count, size_t bos) {
  (void)bos;
  return write(fd, buf, count);
}

int close(int fd) {
  if (fd >= 0 && fd < MAXFD) __atomic_store_n(&fd_state[fd], 0, __ATOMIC_RELAXED);
  return (int)syscall(SYS_close, fd);
}

__attribute__((constructor)) static void shim_init(void) {
  logmsg("loaded (pid=%d)", (int)getpid());
}
