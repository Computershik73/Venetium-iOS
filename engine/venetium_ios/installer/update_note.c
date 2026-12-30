// Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).

#include "venetium_ios/installer/update_note.h"

#include <string.h>

#include "openssl/curve25519.h"

// The text that is still to be read.
struct Rest {
  const char* at;
  const char* end;
};

static int Take(struct Rest* rest, const char* words) {
  const size_t length = strlen(words);
  if ((size_t)(rest->end - rest->at) < length ||
      memcmp(rest->at, words, length) != 0) {
    return 0;
  }
  rest->at += length;
  return 1;
}

static int HexDigit(char c) {
  if (c >= '0' && c <= '9') {
    return c - '0';
  }
  if (c >= 'a' && c <= 'f') {
    return c - 'a' + 10;
  }
  return -1;
}

static int TakeHex(struct Rest* rest, unsigned char* bytes, size_t count) {
  if ((size_t)(rest->end - rest->at) < count * 2) {
    return 0;
  }
  for (size_t i = 0; i < count; ++i) {
    const int high = HexDigit(rest->at[i * 2]);
    const int low = HexDigit(rest->at[i * 2 + 1]);
    if (high < 0 || low < 0) {
      return 0;
    }
    bytes[i] = (unsigned char)(high << 4 | low);
  }
  rest->at += count * 2;
  return 1;
}

static int TakeVersion(struct Rest* rest, char version[64]) {
  size_t length = 0;
  while (rest->at < rest->end && length < 63 &&
         ((*rest->at >= '0' && *rest->at <= '9') || *rest->at == '.')) {
    version[length++] = *rest->at++;
  }
  version[length] = '\0';
  return length > 0;
}

static int TakeNumber(struct Rest* rest, unsigned long long* number) {
  const char* begin = rest->at;
  *number = 0;
  while (rest->at < rest->end && rest->at - begin < 12 && *rest->at >= '0' &&
         *rest->at <= '9') {
    *number = *number * 10 + (unsigned long long)(*rest->at++ - '0');
  }
  return rest->at > begin;
}

int VIReadUpdateNote(const char* text,
                     size_t length,
                     const unsigned char key[32],
                     struct VIUpdateNote* note) {
  struct Rest rest = {text, text + length};
  memset(note, 0, sizeof(*note));
  if (!Take(&rest, "venetium-update 1\nversion ") ||
      !TakeVersion(&rest, note->version) || !Take(&rest, "\nsize ") ||
      !TakeNumber(&rest, &note->size) || !Take(&rest, "\nsha256 ") ||
      !TakeHex(&rest, note->sha256, sizeof(note->sha256)) ||
      !Take(&rest, "\n")) {
    return 0;
  }
  const size_t is_signed = (size_t)(rest.at - text);
  unsigned char signature[64];
  if (!Take(&rest, "signature ") ||
      !TakeHex(&rest, signature, sizeof(signature)) || !Take(&rest, "\n") ||
      rest.at != rest.end) {
    return 0;
  }
  return ED25519_verify((const unsigned char*)text, is_signed, signature, key) ==
         1;
}

int VICompareVersions(const char* a, const char* b) {
  while (*a || *b) {
    unsigned long long left = 0;
    unsigned long long right = 0;
    for (; *a >= '0' && *a <= '9'; ++a) {
      left = left * 10 + (unsigned long long)(*a - '0');
    }
    for (; *b >= '0' && *b <= '9'; ++b) {
      right = right * 10 + (unsigned long long)(*b - '0');
    }
    if (left != right) {
      return left < right ? -1 : 1;
    }
    // (Past the dot; anything else ends it.)
    if (*a && *a != '.') {
      a = "";
    }
    if (*b && *b != '.') {
      b = "";
    }
    a += *a == '.';
    b += *b == '.';
  }
  return 0;
}
