#include "Bridge.h"
#include <unistd.h>
#include <stdlib.h>
#include <stdio.h>
#include <string.h>
int main(int argc, char **argv) {
    if (argc != 2)
        return 1;
    const char *path = getenv("XTP_PROMPT_PATH");
    const char *kind = getenv("SSH_ASKPASS_PROMPT");
    int fd = xt_connect(path);
    if (fd < 0)
        return 1;
    if (!kind)
        kind = "";
    if (xt_send(fd, kind, strlen(kind)) || xt_send(fd, argv[1], strlen(argv[1])))
        return 1;
    char line[8192];
    int n = xt_receive(fd, line, sizeof(line));
    close(fd);
    if (n < 0)
        return 1;
    if (n && fwrite(line, 1, n, stdout) != (size_t)n)
        return 1;
    fputc('\n', stdout);
    memset_s(line, sizeof(line), 0, sizeof(line));
    return 0;
}
