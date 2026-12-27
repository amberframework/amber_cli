"""Exercise the same evidence boundary as the hosted merger."""
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

import compare_coverage as coverage


class CoverageTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.cli = '<testcase classname="A" name="first" file="spec/a.cr" line="1"/>'
        self.lsp = '<testcase classname="B" name="second" file="spec/amber_lsp/b.cr" line="2"/>'
        for group, record in [('cli', self.cli), ('lsp', self.lsp)]:
            path = self.root / group
            path.mkdir()
            self.suite(path / 'list.xml', self.cli + self.lsp)
            self.suite(path / 'junit.xml', record)
            self.lines(path, int(group == 'cli'), int(group == 'lsp'))

    def suite(self, file, cases):
        file.write_text(f'<testsuite tests="{cases.count("<testcase")}">{cases}</testsuite>')

    def lines(self, path, a, b, number=2):
        (path / 'cobertura.xml').write_text(
            '<coverage><sources><source>/build/src/</source></sources>'
            f'<class filename="a.cr"><lines><line number="1" hits="{a}"/></lines></class>'
            f'<class filename="amber_lsp/b.cr"><lines><line number="{number}" hits="{b}"/></lines></class>'
            '</coverage>')

    def test_union(self):
        for a in (0, 1):
            for b in (0, 1):
                self.lines(self.root / 'cli', a, 1)
                self.lines(self.root / 'lsp', b, 1)
                rows = coverage.merge(self.root)['files']
                self.assertEqual([(r['file'], r['covered_lines'], r['total_lines']) for r in rows],
                                 [('src/a.cr', int(a or b), 1), ('src/amber_lsp/b.cr', 1, 1)])

    def test_names(self):
        for wrong in [self.lsp, self.cli + self.cli, self.cli.replace('first', 'third')]:
            self.suite(self.root / 'cli/junit.xml', wrong)
            with self.assertRaisesRegex(ValueError, '^incomplete cli inventory$'):
                coverage.merge(self.root)
        self.suite(self.root / 'cli/junit.xml', self.cli)
        self.suite(self.root / 'lsp/list.xml', self.lsp)
        with self.assertRaisesRegex(ValueError, '^different complete inventories$'):
            coverage.merge(self.root)

    def test_lines(self):
        for number, hits, error in [(3, 1, 'different executable lines'), (0, 1, 'invalid line'),
                                    (2, -1, 'invalid line')]:
            self.lines(self.root / 'lsp', hits, 1, number)
            with self.assertRaisesRegex(ValueError, '^' + error + '$'):
                coverage.merge(self.root)

    def test_selection(self):
        manifest = self.root / 'cli/list.xml'
        self.assertEqual(coverage.locations(manifest, 'cli'), [f'{Path.cwd()}/spec/a.cr:1'])
        self.assertEqual(coverage.locations(manifest, 'lsp'), [f'{Path.cwd()}/spec/amber_lsp/b.cr:2'])
        for name in ('', 'other'):
            with self.assertRaisesRegex(ValueError, '^unknown coverage group$'):
                coverage.locations(manifest, name)
        self.suite(manifest, self.cli)
        with self.assertRaisesRegex(ValueError, '^empty selection$'):
            coverage.locations(manifest, 'lsp')

    def test_inventory_boundaries(self):
        path = self.root / 'cli/junit.xml'
        zero = self.cli.replace('line="1"', 'line="0"')
        for record, error in [
                ('<testsuite tests="0"/>', 'incomplete suite inventory'),
                (f'<testsuite tests="2">{self.cli}</testsuite>', 'incomplete suite inventory'),
                (f'<testsuite tests="1">{zero}</testsuite>', 'invalid example line'),
                (f'<testsuite tests="1" failures="1">{self.cli}</testsuite>', 'failed suite'),
                (f'<testsuite tests="1" errors="1">{self.cli}</testsuite>', 'failed suite')]:
            path.write_text(record)
            with self.assertRaisesRegex(ValueError, '^' + error + '$'):
                coverage.inventory(path)

    def test_coverage_paths(self):
        path = self.root / 'cli/cobertura.xml'
        original = path.read_text()
        for replacement in ['', '<source>/tmp/lib</source>', '<source>/a/src</source><source>/b/src</source>']:
            path.write_text(original.replace('<source>/build/src/</source>', replacement))
            with self.assertRaisesRegex(ValueError, '^ambiguous coverage source$'):
                coverage.lines(path)
        for name in ('', '.', '../a.cr', 'folder/../a.cr'):
            path.write_text(original.replace('filename="a.cr"', f'filename="{name}"'))
            with self.assertRaisesRegex(ValueError, '^ambiguous coverage path$'):
                coverage.lines(path)
        path.write_text('<coverage><sources><source>/a/src</source></sources></coverage>')
        with self.assertRaisesRegex(ValueError, '^missing coverage lines$'):
            coverage.lines(path)

    def test_both_scopes_required(self):
        for old, new in [('amber_lsp/', 'else/'), ('filename="a.cr"', 'filename="amber_lsp/a.cr"')]:
            for group in ('cli', 'lsp'):
                self.lines(self.root / group, 1, 1)
                path = self.root / group / 'cobertura.xml'
                path.write_text(path.read_text().replace(old, new))
            with self.assertRaisesRegex(ValueError, '^missing coverage scope$'):
                coverage.merge(self.root)

    def test_argument_count(self):
        for args in ([], ['unknown'], ['locations'], ['locations', 'file'],
                     ['locations', 'file', 'cli', 'extra'], ['merge', 'extra']):
            process = subprocess.run([sys.executable, coverage.__file__, *args], capture_output=True, text=True)
            self.assertEqual(process.returncode, 1)
            self.assertEqual(process.stderr, 'expected locations FILE GROUP or merge\n')

    def test_missing(self):
        for file in self.root.glob('*/*.xml'):
            content = file.read_text()
            file.unlink()
            with self.assertRaises(FileNotFoundError) as error:
                coverage.merge(self.root)
            self.assertEqual(Path(error.exception.filename), file)
            file.write_text(content)


if __name__ == '__main__':
    unittest.main()
