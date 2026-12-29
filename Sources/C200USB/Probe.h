#pragma once

#include <IOKit/IOCFPlugIn.h>
#include <IOKit/IOKitLib.h>
#include <IOKit/usb/IOUSBLib.h>

// The firmware may send no usable frames when macOS goes straight to PROBE/COMMIT.
// Query VS_PROBE_CONTROL first. Never claim the interface, reset the camera,
// detach the system driver, or send vendor-specific settings.
static inline IOReturn C200QueryStream(io_service_t device) {
    IOCFPlugInInterface **plugin = NULL;
    SInt32 score = 0;
    IOReturn rc = IOCreatePlugInInterfaceForService(device, kIOUSBDeviceUserClientTypeID,
                                                   kIOCFPlugInInterfaceID, &plugin, &score);
    if (rc != kIOReturnSuccess) return rc;
    if (!plugin) return kIOReturnNoDevice;
    IOUSBDeviceInterface650 **usb = NULL;
    HRESULT result = (*plugin)->QueryInterface(plugin, CFUUIDGetUUIDBytes(kIOUSBDeviceInterfaceID650),
                                               (LPVOID *)&usb);
    (*plugin)->Release(plugin);
    if (result != S_OK || !usb) return kIOReturnUnsupported;

    // UVC 1.1, video streaming interface 1. The first two queries can time
    // out on a quick restart. Still ask for the remaining capabilities.
    const UInt8 requests[] = {0x85, 0x86, 0x87, 0x82, 0x83, 0x81}; // LEN, INFO, DEF, MIN, MAX, CUR
    UInt8 response[34];
    for (unsigned i = 0; i < sizeof(requests); ++i) {
        IOUSBDevRequestTO request = {
            .bmRequestType = 0xa1, .bRequest = requests[i], .wValue = 0x0100, .wIndex = 1,
            .wLength = i == 0 ? 2 : (i == 1 ? 1 : sizeof(response)), .pData = response,
            .noDataTimeout = 1200, .completionTimeout = 1200
        };
        rc = (*usb)->DeviceRequestTO(usb, &request);
        if (rc == kIOReturnSuccess && request.wLenDone != request.wLength) rc = kIOReturnUnderrun;
        if (rc == kIOReturnNoDevice || rc == kIOReturnNotAttached) break;
    }
    (*usb)->Release(usb);
    return rc;
}
