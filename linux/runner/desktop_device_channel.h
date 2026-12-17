#ifndef RUNNER_DESKTOP_DEVICE_CHANNEL_H_
#define RUNNER_DESKTOP_DEVICE_CHANNEL_H_

#include <flutter_linux/flutter_linux.h>

// Registers the `dev.ensemble.ensemble_client/desktop_device` method channel
// on the given Flutter binary messenger.
FlMethodChannel* desktop_device_channel_new(FlBinaryMessenger* messenger);

#endif  // RUNNER_DESKTOP_DEVICE_CHANNEL_H_
