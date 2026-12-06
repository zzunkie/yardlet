#ifndef YARDLET_SURFACE_PORT_H
#define YARDLET_SURFACE_PORT_H

#if defined(__APPLE__)

#include <IOSurface/IOSurfaceRef.h>
#include <mach/mach.h>
#include <stdint.h>
#include <sys/types.h>

#ifdef __cplusplus
extern "C" {
#endif

#pragma clang assume_nonnull begin

enum { YardletSurfaceTokenLength = 32 };

kern_return_t yardlet_surface_port_check_in(const char *name, mach_port_t *receivePort);

kern_return_t yardlet_surface_port_look_up(const char *name, mach_port_t *sendPort);

kern_return_t yardlet_surface_port_send(mach_port_t remotePort, IOSurfaceRef surface,
                                        const uint8_t *token);

IOSurfaceRef _Nullable yardlet_surface_port_receive(mach_port_t receivePort,
                                                    uint32_t timeoutMilliseconds,
                                                    pid_t expectedSender,
                                                    const uint8_t *token,
                                                    uint32_t *surfaceID,
                                                    uint32_t *rejected);

void yardlet_surface_port_destroy(mach_port_t receivePort);

#pragma clang assume_nonnull end

#ifdef __cplusplus
}
#endif

#endif
#endif
