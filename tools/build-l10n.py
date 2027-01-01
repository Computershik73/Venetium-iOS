#!/usr/bin/env python3
# Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
"""Venetium's translations (vi_strings.h).

The interface's strings are English in the code: L(@"...") in Objective-C,
T("...") and Phrase("...") in the error pages' C++. Their translations are
app/l10n/<language>.strings, Apple's .strings text in UTF-8, keyed by the
English.

    build-l10n.py extract            the code's strings into app/l10n/en.strings
    build-l10n.py check              every language's missing and stray strings
    build-l10n.py sync               every language's file in en.strings' order,
                                     the strings the code dropped dropped too
    build-l10n.py compile DIR APP    DIR's .strings into APP/<language>.lproj
                                     (binary plists, as Xcode makes them; what
                                     iOS 5 reads for sure)
"""

import glob
import os
import plistlib
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SOURCES = os.path.join(ROOT, "engine", "venetium_ios", "shell")
# (The extensions' engine, whose words are in Localized("...") and, a table of
# them, in Words("...").)
EXTENSIONS = os.path.join(ROOT, "engine", "venetium_ios", "extensions")
L10N = os.path.join(ROOT, "app", "l10n")

# A string literal (C's or Objective-C's), and the calls that mark one.
LITERAL = r'@?"(?:[^"\\\n]|\\.)*"'
MARKED = re.compile(r'\b(?:L|T|Phrase|Localized|Words)\(\s*(' + LITERAL + r'(?:\s*' + LITERAL +
                    r')*)')
PLACEHOLDER = re.compile(r'%(?:\d+\$)?(?:@|l?[du]|%)')

HEADER = """\
/* Venetium for iOS: the interface's strings (tools/build-l10n.py extract).

   Translations: app/l10n/<language>.strings, these keys (the English) with
   the language's words. Keep every placeholder (%@, %d, %lu, %%) as it is;
   keep the names Venetium, Chromium, Chrome, EasyList, EasyPrivacy, 4pda,
   Telegram, GitHub, iOS, Windows 10 Mobile, Surface RT and Blinker Fluid as
   they are; write the language's own quotation marks. A string with no
   translation stays English. */
"""


def unescape_c(body):
    """A C or Objective-C literal's text."""
    out = []
    i = 0
    while i < len(body):
        c = body[i]
        if c != "\\":
            out.append(c)
            i += 1
            continue
        n = body[i + 1]
        if n in "uU":
            digits = 4 if n == "u" else 8
            out.append(chr(int(body[i + 2:i + 2 + digits], 16)))
            i += 2 + digits
            continue
        out.append({"n": "\n", "t": "\t", "r": "\r", '"': '"', "\\": "\\",
                    "'": "'"}.get(n, n))
        i += 2
    return "".join(out)


def literal_text(literals):
    return "".join(unescape_c(m.group(1))
                   for m in re.finditer(r'@?"((?:[^"\\\n]|\\.)*)"', literals))


def extract():
    found = {}  # text: [files]
    for path in (sorted(glob.glob(os.path.join(SOURCES, "*.mm"))) +
                 sorted(glob.glob(os.path.join(EXTENSIONS, "*.cc")))):
        name = os.path.basename(path)
        for match in MARKED.finditer(open(path, encoding="utf-8").read()):
            text = literal_text(match.group(1))
            files = found.setdefault(text, [])
            if name not in files:
                files.append(name)
    return found


def escape_strings(text):
    return (text.replace("\\", "\\\\").replace('"', '\\"')
            .replace("\n", "\\n").replace("\t", "\\t"))


def parse_strings(path):
    """Apple's .strings text: {key: value}."""
    text = open(path, encoding="utf-8-sig").read()
    entries = {}
    i = 0

    def skip():
        nonlocal i
        while i < len(text):
            if text[i].isspace():
                i += 1
            elif text.startswith("/*", i):
                i = text.index("*/", i) + 2
            elif text.startswith("//", i):
                i = text.find("\n", i)
                i = len(text) if i < 0 else i
            else:
                return

    def string():
        nonlocal i
        if text[i] != '"':
            raise ValueError("%s: a string expected at %d: %r" %
                             (path, i, text[i:i + 40]))
        i += 1
        out = []
        while text[i] != '"':
            c = text[i]
            if c == "\\":
                n = text[i + 1]
                if n in "uU":
                    out.append(chr(int(text[i + 2:i + 6], 16)))
                    i += 6
                    continue
                out.append({"n": "\n", "t": "\t", "r": "\r"}.get(n, n))
                i += 2
                continue
            out.append(c)
            i += 1
        i += 1
        return "".join(out)

    while True:
        skip()
        if i >= len(text):
            return entries
        key = string()
        skip()
        if text[i] != "=":
            raise ValueError("%s: '=' expected after %r" % (path, key))
        i += 1
        skip()
        value = string()
        skip()
        if text[i] != ";":
            raise ValueError("%s: ';' expected after %r" % (path, key))
        i += 1
        if key in entries:
            raise ValueError("%s: %r twice" % (path, key))
        entries[key] = value


def placeholders(text):
    return sorted(PLACEHOLDER.findall(text))


def write_english(found):
    os.makedirs(L10N, exist_ok=True)
    with open(os.path.join(L10N, "en.strings"), "w", encoding="utf-8",
              newline="\n") as out:
        out.write(HEADER)
        for text in sorted(found, key=str.lower):
            out.write('\n/* %s */\n"%s" = "%s";\n' % (
                ", ".join(found[text]), escape_strings(text),
                escape_strings(text)))
    print("app/l10n/en.strings: %d strings" % len(found))


def check(directory=L10N):
    english = parse_strings(os.path.join(directory, "en.strings"))
    problems = 0
    for path in sorted(glob.glob(os.path.join(directory, "*.strings"))):
        code = os.path.basename(path)[:-len(".strings")]
        if code == "en":
            continue
        entries = parse_strings(path)
        missing = [k for k in english if k not in entries]
        stray = [k for k in entries if k not in english]
        wrong = [k for k in entries
                 if k in english and placeholders(k) != placeholders(entries[k])]
        if missing or stray or wrong:
            problems += 1
        print("%-8s %3d strings, %d missing, %d stray, %d placeholders wrong" %
              (code, len(entries), len(missing), len(stray), len(wrong)))
        for key in wrong:
            print("    placeholders: %r -> %r" % (key, entries[key]))
    return problems


def sync(directory=L10N):
    """Each language's file in en.strings' order, with en.strings' comments,
    its strings the code no longer has dropped (its first comment kept)."""
    english_text = open(os.path.join(directory, "en.strings"),
                        encoding="utf-8").read()
    comments = dict((unescape_strings(m.group(2)), m.group(1)) for m in
                    re.finditer(r'(/\*[^*]*\*/)\n"((?:[^"\\]|\\.)*)" = ',
                                english_text))
    english = parse_strings(os.path.join(directory, "en.strings"))
    for path in sorted(glob.glob(os.path.join(directory, "*.strings"))):
        if os.path.basename(path) == "en.strings":
            continue
        text = open(path, encoding="utf-8-sig").read()
        header = re.match(r"\s*(/\*.*?\*/)", text, re.S)
        entries = parse_strings(path)
        out = [header.group(1) + "\n" if header else ""]
        for key in english:
            if key in entries:
                out.append('\n%s\n"%s" = "%s";\n' % (
                    comments.get(key, "/* */"), escape_strings(key),
                    escape_strings(entries[key])))
        with open(path, "w", encoding="utf-8", newline="\n") as f:
            f.write("".join(out))
    check(directory)


def unescape_strings(text):
    return text.replace('\\"', '"').replace("\\n", "\n").replace(
        "\\t", "\t").replace("\\\\", "\\")


def compile_into(directory, app):
    english = parse_strings(os.path.join(directory, "en.strings"))
    for path in sorted(glob.glob(os.path.join(directory, "*.strings"))):
        code = os.path.basename(path)[:-len(".strings")]
        entries = parse_strings(path)
        # (Only what the code asks for, and with its placeholders: a broken
        # translation stays English.)
        entries = {k: v for k, v in entries.items()
                   if k in english and placeholders(k) == placeholders(v)}
        lproj = os.path.join(app, code + ".lproj")
        os.makedirs(lproj, exist_ok=True)
        with open(os.path.join(lproj, "Localizable.strings"), "wb") as out:
            plistlib.dump(entries, out, fmt=plistlib.FMT_BINARY)
    print("translations: %d languages" %
          len(glob.glob(os.path.join(directory, "*.strings"))))


def main():
    command = sys.argv[1] if len(sys.argv) > 1 else ""
    if command == "extract":
        write_english(extract())
    elif command == "check":
        sys.exit(1 if check() else 0)
    elif command == "sync":
        sync()
    elif command == "compile" and len(sys.argv) == 4:
        compile_into(sys.argv[2], sys.argv[3])
    else:
        sys.exit(__doc__)


if __name__ == "__main__":
    main()
