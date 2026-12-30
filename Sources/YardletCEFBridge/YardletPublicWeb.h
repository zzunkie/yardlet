#ifndef YARDLET_PUBLIC_WEB_H
#define YARDLET_PUBLIC_WEB_H

#include <arpa/inet.h>
#include <ctype.h>
#include <stddef.h>
#include <string.h>

static int ipv4_is_public(const unsigned char *b) {
    if (b[0] == 0 || b[0] == 10 || b[0] == 127 || b[0] >= 224) return 0;
    if (b[0] == 100 && (b[1] & 0xC0) == 64) return 0;
    if (b[0] == 169 && b[1] == 254) return 0;
    if (b[0] == 172 && (b[1] & 0xF0) == 16) return 0;
    if (b[0] == 192 && (b[1] == 168 || (b[1] == 0 && (b[2] == 0 || b[2] == 2)))) return 0;
    if (b[0] == 198 && ((b[1] & 0xFE) == 18 || (b[1] == 51 && b[2] == 100))) return 0;
    if (b[0] == 203 && b[1] == 0 && b[2] == 113) return 0;
    return 1;
}

static int ipv6_is_public(const unsigned char *b) {
    static const unsigned char mapped[12] = {0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xFF, 0xFF};
    static const unsigned char nat64[12] = {0, 0x64, 0xFF, 0x9B, 0, 0, 0, 0, 0, 0, 0, 0};
    static const unsigned char zero[12] = {0};
    if (memcmp(b, mapped, 12) == 0 || memcmp(b, nat64, 12) == 0) return ipv4_is_public(b + 12);
    if (memcmp(b, zero, 12) == 0) return 0;
    if (b[0] == 0xFF || (b[0] & 0xFE) == 0xFC) return 0;
    if (b[0] == 0xFE && ((b[1] & 0xC0) == 0x80 || (b[1] & 0xC0) == 0xC0)) return 0;
    if (b[0] == 0x20 && b[1] == 0x01 && ((b[2] == 0x0D && b[3] == 0xB8) || (b[2] == 0 && b[3] == 0))) return 0;
    if (b[0] == 0x20 && b[1] == 0x02) return ipv4_is_public(b + 2);
    return 1;
}

static int label_is_numeric(const char *label, size_t length) {
    if (length == 0) return 0;
    size_t start = length > 1 && label[0] == '0' && (label[1] == 'x' || label[1] == 'X') ? 2 : 0;
    for (size_t index = start; index < length; index++) {
        if (start == 0 ? !isdigit((unsigned char)label[index]) : !isxdigit((unsigned char)label[index])) return 0;
    }
    return 1;
}

static int name_is_public(char *host) {
    static const char *const local[] = {".localhost", ".local", ".localdomain", ".internal", ".lan", ".home",
                                        ".home.arpa", ".intranet", ".corp", ".private", ".ts.net"};
    size_t length = strlen(host);
    while (length > 0 && host[length - 1] == '.') host[--length] = '\0';
    if (length == 0 || strchr(host, '.') == NULL || strstr(host, "..") != NULL || host[0] == '.') return 0;
    for (size_t index = 0; index < length; index++) host[index] = (char)tolower((unsigned char)host[index]);
    for (size_t index = 0; index < sizeof(local) / sizeof(local[0]); index++) {
        size_t suffix = strlen(local[index]);
        if (length + 1 >= suffix && (length + 1 == suffix ? strcmp(host, local[index] + 1) == 0
                                                         : strcmp(host + length - suffix, local[index]) == 0)) return 0;
    }
    const char *last = strrchr(host, '.') + 1;
    if (!label_is_numeric(last, strlen(last))) return 1;
    int labels = 0;
    for (const char *label = host; label != NULL; label = strchr(label, '.') ? strchr(label, '.') + 1 : NULL) {
        size_t size = strcspn(label, ".");
        if (size == 0 || size > 3 || (size > 1 && label[0] == '0')) return 0;
        for (size_t index = 0; index < size; index++) if (!isdigit((unsigned char)label[index])) return 0;
        labels++;
    }
    unsigned char bytes[4];
    return labels == 4 && inet_pton(AF_INET, host, bytes) == 1 && ipv4_is_public(bytes);
}

static int address_is_public_web(const char *url) {
    size_t colon = strcspn(url, ":");
    if (url[colon] != ':' || colon == 0 || colon > 12) return 0;
    char scheme[16];
    for (size_t index = 0; index < colon; index++) scheme[index] = (char)tolower((unsigned char)url[index]);
    scheme[colon] = '\0';
    if (strcmp(scheme, "about") == 0 || strcmp(scheme, "data") == 0 || strcmp(scheme, "chrome-error") == 0) return 1;
    if (strcmp(scheme, "blob") == 0) return address_is_public_web(url + colon + 1);
    if (strcmp(scheme, "http") != 0 && strcmp(scheme, "https") != 0 && strcmp(scheme, "ws") != 0
        && strcmp(scheme, "wss") != 0) return 0;
    const char *rest = url + colon + 1;
    if (strncmp(rest, "//", 2) != 0) return 0;
    rest += 2;
    size_t authority = strcspn(rest, "/?#\\");
    const char *start = rest;
    for (size_t index = 0; index < authority; index++) if (rest[index] == '@') start = rest + index + 1;
    size_t length = (size_t)(rest + authority - start);
    char host[256];
    if (length == 0 || length >= sizeof(host)) return 0;
    if (start[0] == '[') {
        const char *close = memchr(start, ']', length);
        if (close == NULL) return 0;
        size_t size = (size_t)(close - start - 1);
        memcpy(host, start + 1, size);
        host[size] = '\0';
        unsigned char bytes[16];
        return inet_pton(AF_INET6, host, bytes) == 1 && ipv6_is_public(bytes);
    }
    size_t size = strcspn(start, ":");
    if (size > length) size = length;
    memcpy(host, start, size);
    host[size] = '\0';
    return name_is_public(host);
}

#endif
