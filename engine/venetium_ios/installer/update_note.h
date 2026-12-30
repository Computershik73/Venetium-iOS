// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
//
// The note that goes with an update's package (NAME.deb.sig, written by
// tools/sign-update.py), in five lines:
//
//     venetium-update 1
//     version 150.7871.222.23
//     size 54755018
//     sha256 (64 hexadecimal digits)
//     signature (128 of them)
//
// The signature is of the four lines before its own, each with its line end. In C:
// the browser reads the notes too, but what counts is the installer's word, which
// runs as root and takes nothing from the browser on trust.

#ifndef VENETIUM_IOS_INSTALLER_UPDATE_NOTE_H_
#define VENETIUM_IOS_INSTALLER_UPDATE_NOTE_H_

#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

struct VIUpdateNote {
  char version[64];  // figures and dots
  unsigned long long size;
  unsigned char sha256[32];
};

// 1 if |text| is such a note, to the letter, signed with |key| (Ed25519's 32
// bytes), and then what it says in |note|; else 0.
int VIReadUpdateNote(const char* text,
                     size_t length,
                     const unsigned char key[32],
                     struct VIUpdateNote* note);

// Below 0, 0 or above it, as |a| is an older version than |b|, the same or a
// newer one. (Numbers with dots between them; one that is missing counts as 0.)
int VICompareVersions(const char* a, const char* b);

#ifdef __cplusplus
}
#endif

#endif  // VENETIUM_IOS_INSTALLER_UPDATE_NOTE_H_
