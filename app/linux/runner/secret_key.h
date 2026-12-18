#ifndef RUNNER_SECRET_KEY_H_
#define RUNNER_SECRET_KEY_H_

#include <flutter_linux/flutter_linux.h>

// The key that seals kept VK sessions and the sync identity on Linux (plan 23
// B2), kept in the desktop's Secret Service (the login keyring on Ubuntu),
// one per data folder. Dart makes the key and does the sealing
// (lib/platform/secret_service_cipher.dart); this side only reads and stores.
//
// Channel "ownsemble/linux":
//   readKey {dataDir} - the kept key as text, or null when there is none.
//   storeKey {dataDir, key} - keeps the key; true when kept.
// Errors: "no_service" (the keyring could not be asked), "locked" (a key is
// kept but the keyring stayed locked), "bad_args".
struct SecretKeyChannel;

SecretKeyChannel* secret_key_channel_new(FlBinaryMessenger* messenger);
void secret_key_channel_free(SecretKeyChannel* channel);

#endif  // RUNNER_SECRET_KEY_H_
