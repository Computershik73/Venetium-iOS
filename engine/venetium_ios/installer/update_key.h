// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).

#ifndef VENETIUM_IOS_INSTALLER_UPDATE_KEY_H_
#define VENETIUM_IOS_INSTALLER_UPDATE_KEY_H_

// The public half of the key that updates are signed with (Ed25519). Its other
// half is not in the repository (tools/sign-update.py). Whoever builds a Venetium
// of their own, with updates of their own, puts theirs here.
static const unsigned char kVIUpdateKey[32] = {
    0x20, 0xa9, 0x24, 0xcd, 0x4a, 0xdc, 0x2e, 0xf7, 0xdc, 0xe4, 0x13,
    0xc1, 0xaa, 0x40, 0x43, 0xc6, 0xac, 0x14, 0xe4, 0xf2, 0x87, 0xa7,
    0xc1, 0xec, 0xca, 0x17, 0xaf, 0x34, 0x2b, 0xec, 0x9f, 0x51,
};

#endif  // VENETIUM_IOS_INSTALLER_UPDATE_KEY_H_
