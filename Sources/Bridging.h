#include <libusb-1.0/libusb.h>

// Darwin exposes its IOKit sessionID through libusb starting with 1.0.30.
static inline unsigned long tp85_session_id(libusb_device *device) {
#if LIBUSB_API_VERSION >= 0x0100010C
    return libusb_get_session_data(device);
#else
    (void)device;
    return 0;
#endif
}
