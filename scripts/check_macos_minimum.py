"""Check the arm64 macOS minimum on linked inputs or on programs inside a release tarball."""
from pathlib import Path
import re
import struct
import sys
import tarfile


# Apple SDK, mach/machine.h and mach-o/loader.h. Releases are thin arm64.
ARM64 = 0x0100000C
OBJECT, EXECUTABLE = 1, 2
BUILD_VERSION, VERSION_MIN_MACOSX = 0x32, 0x24
MACOS = 1
USAGE = "usage: check_macos_minimum.py LIMIT (object FILE | library FILE | archive FILE PROGRAM...)"


def require(ok, message):
    if not ok:
        raise ValueError(message)


def version(raw):
    match = re.fullmatch(r'([1-9][0-9]{0,4})\.(0|[1-9][0-9]{0,2})', raw)
    require(match, 'invalid macOS minimum')
    major, minor = map(int, match.groups())
    require(major <= 65535 and minor <= 255, 'invalid macOS minimum')
    return (major << 16) | (minor << 8)


def display(value):
    major, minor, patch = value >> 16, (value >> 8) & 255, value & 255
    return f'{major}.{minor}' + (f'.{patch}' if patch else '')


def minimum(data, kind):
    """Read the deployment version, independently of the SDK used to link."""
    require(len(data) >= 32, 'missing Mach-O header')
    magic, cpu, _, file_type, count, size = struct.unpack_from('<6I', data)
    require((magic, cpu, file_type) == (0xFEEDFACF, ARM64, kind), 'unexpected Mach-O architecture or kind')
    pos, end = 32, 32 + size
    require(end <= len(data), 'truncated load commands')
    found = []
    for _ in range(count):
        require(pos + 8 <= end, 'missing load command')
        command, length = struct.unpack_from('<2I', data, pos)
        require(length >= 8 and length % 8 == 0 and pos + length <= end, 'invalid load command size')
        if command == BUILD_VERSION:
            require(length >= 24, 'short build version')
            platform, release, _, tools = struct.unpack_from('<4I', data, pos + 8)
            require(platform == MACOS, 'unexpected platform')
            require(length == 24 + 8 * tools, 'invalid build tool list')
            found.append(release)
        elif command == VERSION_MIN_MACOSX:
            require(length == 16, 'invalid minimum version command')
            found.append(struct.unpack_from('<I', data, pos + 8)[0])
        elif command in (0x25, 0x2F, 0x30):
            raise ValueError('unexpected platform')
        pos += length
    require(pos == end, 'inconsistent load command count')
    require(len(found) == 1 and found[0] >= 0x10000, 'expected one macOS minimum')
    return found[0]


def check(data, name, kind, limit):
    try:
        actual = minimum(data, kind)
        require(actual <= limit, f'macOS {display(actual)} exceeds {display(limit)}')
    except ValueError as error:
        raise ValueError(f'{name}: {error}') from error
    print(f'{name}: macOS {display(actual)}')


def check_library(data, name, limit):
    """Inspect every BSD ar object, including extended member names."""
    require(data.startswith(b'!<arch>\n'), 'expected a static library')
    pos, objects = 8, 0
    while pos < len(data):
        header = data[pos:pos+60]
        require(header[58:] == b'\x60\n' and header[48:58].strip().isdigit(), 'invalid library header')
        size = int(header[48:58])
        pos += 60
        end = pos + size
        require(end + size % 2 <= len(data), 'truncated library member')
        member = header[:16].rstrip()
        if member.startswith(b'#1/'):
            require(member[3:].isdigit() and 0 < int(member[3:]) <= size, 'invalid library name')
            stop = pos + int(member[3:])
            member = data[pos:stop].rstrip(b'\0')
            pos = stop
        if member not in (b'__.SYMDEF SORTED', b'__.SYMDEF', b'/'):
            check(data[pos:end], f'{name}({member.decode()})', OBJECT, limit)
            objects += 1
        pos = end + size % 2
    require(objects > 0, 'empty static library')


def check_archive(path, names, limit):
    """Check the files as shipped, without unpacking paths into a workspace."""
    remaining = set(names)
    require(len(remaining) == len(names), 'duplicate program request')
    with tarfile.open(path, 'r:gz') as packed:
        for item in packed:
            name = item.name[2:] if item.name.startswith('./') else item.name
            if name in names:
                require(name in remaining and item.isfile() and item.mode & 0o111,
                        f'{name}: expected one executable file')
                check(packed.extractfile(item).read(), name, EXECUTABLE, limit)
                remaining.remove(name)
    require(not remaining, 'missing program: ' + ', '.join(sorted(remaining)))


def main(args):
    if len(args) < 3 or (args[1] == 'archive' and len(args) < 4) or (
            args[1] != 'archive' and (args[1] not in ('object', 'library') or len(args) != 3)):
        print(USAGE, file=sys.stderr)
        return 64
    try:
        limit, mode, path = version(args[0]), args[1], Path(args[2])
        require(path.is_file() and not path.is_symlink(), 'missing or linked input')
        if mode == 'archive':
            check_archive(path, args[3:], limit)
        elif mode == 'library':
            check_library(path.read_bytes(), path.name, limit)
        else:
            check(path.read_bytes(), path.name, OBJECT, limit)
        return 0
    except (ValueError, OSError, EOFError, tarfile.TarError) as error:
        print(f'{args[2]}: {error}', file=sys.stderr)
        return 1


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
