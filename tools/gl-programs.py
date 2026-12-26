#!/usr/bin/env python3
# Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
"""The GL programs that pages are drawn with (engine/venetium_ios/shell/
vi_programs_ahead.mm keeps them in "GL Programs" among the app's caches).

    gl-programs.py show FILE         what is in such a file
    gl-programs.py app OUT FILE...   the list that comes with the app
                                     (app/Resources/programs-NNN.bin, NNN: 535
                                     for A4, 543 for the rest), of the files of
                                     one or more devices with that chip

The programs' texts are Skia's and ANGLE's own, of what this build draws with:
after a change to either, or to Chromium's version, the lists are made anew. (A
list of others does no harm: the app notices that pages use none of it.)

To make one: install the build, delete "GL Programs", visit a dozen sites of
different kinds, scroll, leave the app, fetch the file:
/var/mobile/Library/Caches/ru.computershik.venetium/GL Programs
"""
import struct
import sys

FORMAT = 0x56495031  # kFileFormat


def name_of(program):
    """NameOf(): FNV-1a of the texts and the attributes' names."""
    name = 0xCBF29CE484222325
    for text in [program['vertex'], program['fragment'], *program['attributes']]:
        for byte in text:
            name = (name ^ byte) * 0x100000001B3 & 0xFFFFFFFFFFFFFFFF
        name = (name ^ 0xFF) * 0x100000001B3 & 0xFFFFFFFFFFFFFFFF
    return name


def read(path):
    """A base::Pickle: its size, then values aligned to four bytes."""
    data = open(path, 'rb').read()
    at = 4

    def value(kind):
        nonlocal at
        result = struct.unpack_from('<' + kind, data, at)[0]
        at += struct.calcsize(kind)
        return result

    def text():
        nonlocal at
        size = value('I')
        result = data[at:at + size]
        at += (size + 3) & ~3
        return result

    if len(data) < 16 or value('I') != FORMAT:
        sys.exit(path + ': not such a file')
    run = value('I')
    programs = []
    for _ in range(value('I')):
        program = {'vertex': text(), 'fragment': text()}
        program['attributes'] = [text() for _ in range(value('I'))]
        program['ways'] = [(value('I'), value('q')) for _ in range(value('I'))]
        program['runs'] = value('I')
        program['last'] = value('I')
        programs.append(program)
    return run, programs


def write(path, run, programs):
    data = bytearray()

    def value(kind, what):
        data.extend(struct.pack('<' + kind, what))

    def text(what):
        value('I', len(what))
        data.extend(what + bytes(-len(what) % 4))

    value('I', FORMAT)
    value('I', run)
    value('I', len(programs))
    for program in programs:
        text(program['vertex'])
        text(program['fragment'])
        value('I', len(program['attributes']))
        for attribute in program['attributes']:
            text(attribute)
        value('I', len(program['ways']))
        for way, boot in program['ways']:
            value('I', way)
            value('q', boot)
        value('I', program['runs'])
        value('I', program['last'])
    with open(path, 'wb') as file:
        file.write(struct.pack('<I', len(data)) + data)


def show(path):
    run, programs = read(path)
    texts = sum(len(p['vertex']) + len(p['fragment']) for p in programs)
    print('run %d, %d programs, %d bytes of text' % (run, len(programs), texts))
    for p in sorted(programs, key=lambda p: (-p['runs'], -p['last'])):
        print('%016x in %d runs, last in %d, ways %s | %d+%d bytes, %s' %
              (name_of(p), p['runs'], p['last'],
               ' '.join('%x' % way for way, _ in p['ways']), len(p['vertex']),
               len(p['fragment']), ' '.join(a.decode() for a in p['attributes'])))


def make(out, paths):
    of_all = {}
    for path in paths:
        for program in read(path)[1]:
            known = of_all.setdefault(name_of(program),
                                      dict(program, ways=[], runs=0, last=0))
            known['runs'] += program['runs']
            for way, _ in program['ways']:
                if (way, 0) not in known['ways']:
                    known['ways'].append((way, 0))
    programs = sorted(of_all.values(), key=lambda p: -p['runs'])
    write(out, 0, programs)
    print('%s: %d programs' % (out, len(programs)))


if __name__ == '__main__':
    if len(sys.argv) == 3 and sys.argv[1] == 'show':
        show(sys.argv[2])
    elif len(sys.argv) > 3 and sys.argv[1] == 'app':
        make(sys.argv[2], sys.argv[3:])
    else:
        sys.exit(__doc__)
