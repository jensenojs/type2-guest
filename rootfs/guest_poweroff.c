#include <errno.h>
#include <linux/reboot.h>
#include <stdio.h>
#include <sys/reboot.h>
#include <unistd.h>

int main(void) {
    sync();
    if (reboot(LINUX_REBOOT_CMD_POWER_OFF) != 0) {
        const int error = errno;
        perror("reboot power off");
        return error == 0 ? 1 : error;
    }
    return 0;
}
