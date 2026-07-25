#include <errno.h>
#include <linux/reboot.h>
#include <stdio.h>
#include <string.h>
#include <sys/mount.h>
#include <sys/reboot.h>
#include <unistd.h>

int main(int argc, char **argv) {
    if (argc == 3 && strcmp(argv[1], "--umount") == 0) {
        if (umount2(argv[2], 0) != 0) {
            const int error = errno;
            perror("umount before power off");
            return error == 0 ? 1 : error;
        }
        sleep(2);
    } else if (argc > 1 && !(argc == 2 && strcmp(argv[1], "-f") == 0)) {
        fprintf(stderr, "usage: %s [-f | --umount PATH]\n", argv[0]);
        return 64;
    }
    sync();
    if (reboot(LINUX_REBOOT_CMD_POWER_OFF) != 0) {
        const int error = errno;
        perror("reboot power off");
        return error == 0 ? 1 : error;
    }
    return 0;
}
