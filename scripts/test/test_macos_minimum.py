"""Exercise Mach-O inputs and packed programs on every host, including Linux."""
import contextlib
import io
from pathlib import Path
import struct
import sys
import tarfile
import tempfile
import unittest

SCRIPTS = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(SCRIPTS))
import check_macos_minimum as mac

LIMIT = (SCRIPTS/'macos_minimum').read_text().strip()
FLOOR = mac.version(LIMIT)


def build_command(target=FLOOR, platform=1):
    return struct.pack('<6I', 0x32, 24, platform, target, 0x1A0500, 0)


def binary(target=FLOOR, kind=2, commands=None):
    if commands is None:
        commands = [build_command(target)]
    body = b''.join(commands)
    return struct.pack('<8I', 0xFEEDFACF, 0x0100000C, 0, kind, len(commands), len(body), 0, 0) + body


def pack(path, names):
    with tarfile.open(path, 'w:gz') as bundle:
        for name, payload in names:
            entry = tarfile.TarInfo(name)
            entry.size = len(payload)
            entry.mode = 0o755
            bundle.addfile(entry, io.BytesIO(payload))


def member(name, payload):
    body = name + payload
    header = ('#1/%d' % len(name)).ljust(16) + ' '*32 + str(len(body)).ljust(10) + '\x60\n'
    return header.encode() + body + b'\n'*(len(body) % 2)


class MinimumTest(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.input = Path(folder.name)/'release'

    def run_check(self, mode, names, status, message):
        out = io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(out):
            result = mac.main([LIMIT, mode, str(self.input), *names])
        self.assertEqual(status, result)
        self.assertEqual(message + '\n', out.getvalue())

    def test_both_sides_of_the_supported_floor_and_known_bad_rehearsal(self):
        for value in [0x010000, 0x0E0000, FLOOR]:
            pack(self.input, [('minecart',binary(value))])
            self.run_check('archive', ['minecart'], 0, 'minecart: macOS ' + mac.display(value))
        for target in [FLOOR + 1, 0x1A0700]:
            pack(self.input, [('minecart',binary(target))])
            self.run_check('archive', ['minecart'], 1,
                           f'{self.input}: minecart: macOS {mac.display(target)} exceeds {LIMIT}')

    def test_every_shipped_program_is_required(self):
        pack(self.input, [('first',binary())])
        self.run_check('archive', ['second'], 1, f'{self.input}: missing program: second')
        self.run_check('archive', ['first','first'], 1, f'{self.input}: duplicate program request')
        pack(self.input, [('first',binary()), ('first',binary())])
        self.run_check('archive', ['first'], 1,
                       f'first: macOS {LIMIT}\n{self.input}: first: expected one executable file')
        pack(self.input, [('first',binary()), ('second',binary(FLOOR+1))])
        self.run_check('archive', ['first','second'], 1,
                       f'first: macOS {LIMIT}\n{self.input}: second: macOS {LIMIT}.1 exceeds {LIMIT}')
        pack(self.input, [('./first',binary()), ('./second',binary())])
        self.run_check('archive', ['first','second'], 0, f'first: macOS {LIMIT}\nsecond: macOS {LIMIT}')
        with tarfile.open(self.input, 'w:gz') as packed:
            entry = tarfile.TarInfo('first')
            entry.mode = 0o644
            packed.addfile(entry)
        self.run_check('archive', ['first'], 1, f'{self.input}: first: expected one executable file')

    def test_collector_inspects_the_last_object_and_declines_an_empty_library(self):
        prefix = b'!<arch>\n' + member(b'__.SYMDEF SORTED\0', b'index')
        self.input.write_bytes(prefix)
        self.run_check('library', [], 1, f'{self.input}: empty static library')
        first = prefix + member(b'first.o\0',binary(kind=1))
        self.input.write_bytes(first)
        self.run_check('library', [], 0, f'release(first.o): macOS {LIMIT}')
        self.input.write_bytes(first + member(b'next.o\0',binary(0x1A0700,1)))
        self.run_check('library', [], 1,
                       f'release(first.o): macOS {LIMIT}\n{self.input}: release(next.o): macOS 26.7 exceeds {LIMIT}')
        for raw, reason in [(b'x', 'expected a static library'), (prefix+b'!', 'invalid library header'),
                            (first[:-1], 'truncated library member'),
                            (member(b'x',b'').replace(b'#1/1', b'#1/2'), 'invalid library name')]:
            self.input.write_bytes(prefix+raw if reason == 'invalid library name' else raw)
            self.run_check('library', [], 1, f'{self.input}: {reason}')

    def test_missing_wrong_and_ambiguous_load_commands(self):
        self.input.write_bytes(binary(kind=1))
        self.run_check('object', [], 0, f'release: macOS {LIMIT}')
        legacy = struct.pack('<4I', 0x24, 16, FLOOR, 0)
        self.assertEqual(FLOOR, mac.minimum(binary(commands=[legacy]), 2))
        for commands, message in [
                ([], 'expected one macOS minimum'),
                ([build_command(0)], 'expected one macOS minimum'),
                ([legacy, build_command()], 'expected one macOS minimum'),
                ([build_command(platform=2)], 'unexpected platform'),
                ([struct.pack('<2I', 0x25, 8)], 'unexpected platform'),
                ([struct.pack('<2I', 0x24, 8)], 'invalid minimum version command'),
                ([struct.pack('<2I', 0x32, 8)], 'short build version'),
                ([struct.pack('<2I', 0x32, 0)], 'invalid load command size'),
                ([build_command()[:-4]+struct.pack('<I',1)], 'invalid build tool list')]:
            self.input.write_bytes(binary(kind=1, commands=commands))
            self.run_check('object', [], 1, f'{self.input}: release: {message}')
        valid = binary(kind=1)
        for raw, reason in [(b'', 'missing Mach-O header'), (binary(), 'unexpected Mach-O architecture or kind'),
                            (valid[:4]+bytes(4)+valid[8:], 'unexpected Mach-O architecture or kind'),
                            (valid[:16]+bytes(4)+valid[20:], 'inconsistent load command count'),
                            (valid[:16]+struct.pack('<I',2)+valid[20:], 'missing load command'),
                            (binary(kind=1)[:-1], 'truncated load commands')]:
            self.input.write_bytes(raw)
            self.run_check('object', [], 1, f'{self.input}: release: {reason}')

    def test_inputs_and_numeric_limits(self):
        for args in [[], [LIMIT,'archive',str(self.input)], [LIMIT,'object','x','y'], [LIMIT,'bad','x']]:
            errors = io.StringIO()
            with contextlib.redirect_stderr(errors):
                self.assertEqual(64, mac.main(args))
            self.assertEqual(mac.USAGE+'\n',errors.getvalue())
        self.run_check('object', [], 1, f'{self.input}: missing or linked input')
        self.input.symlink_to(Path(__file__))
        self.run_check('object', [], 1, f'{self.input}: missing or linked input')
        self.assertEqual(0xffff_ff00, mac.version('65535.255'))
        for raw in ['', '0.0', '1', '1.00', '65536.0', '15.256', '-1.0', '15.0.0']:
            with self.assertRaisesRegex(ValueError, '^invalid macOS minimum$'):
                mac.version(raw)


if __name__ == '__main__':
    if sys.argv[1:] == ['object']:
        Path('bin/minecart.o').write_bytes(binary(kind=1))
    elif len(sys.argv) == 4 and sys.argv[1] == 'fixture':
        pack(Path(sys.argv[2]), [('minecart',binary(mac.version(sys.argv[3])))])
    else:
        unittest.main()
