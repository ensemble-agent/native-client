#ifndef RUNNER_DESKTOP_DEVICE_CHANNEL_H_
#define RUNNER_DESKTOP_DEVICE_CHANNEL_H_

#include <flutter/binary_messenger.h>
#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>

#include <memory>

// Creates and registers the `dev.ensemble.ensemble_client/desktop_device`
// method channel for screen capture and input injection on Windows.
std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
CreateDesktopDeviceChannel(flutter::BinaryMessenger* messenger);

#endif  // RUNNER_DESKTOP_DEVICE_CHANNEL_H_
