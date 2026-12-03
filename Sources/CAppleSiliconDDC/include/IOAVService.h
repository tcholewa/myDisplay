#ifndef IOAVSERVICE_H
#define IOAVSERVICE_H

#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>

typedef CFTypeRef IOAVServiceRef;

extern IOAVServiceRef _Nullable CF_RETURNS_RETAINED IOAVServiceCreateWithService(
    CFAllocatorRef _Nullable allocator,
    io_service_t service
);

extern IOReturn IOAVServiceReadI2C(
    IOAVServiceRef _Nonnull service,
    uint32_t chipAddress,
    uint32_t offset,
    void * _Nonnull outputBuffer,
    uint32_t outputBufferSize
);

extern IOReturn IOAVServiceWriteI2C(
    IOAVServiceRef _Nonnull service,
    uint32_t chipAddress,
    uint32_t offset,
    void * _Nonnull inputBuffer,
    uint32_t inputBufferSize
);

extern IOReturn IOAVServiceCopyEDID(
    IOAVServiceRef _Nonnull service,
    CFDataRef _Nullable * _Nonnull edidData
);

#endif
