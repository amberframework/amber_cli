"""Compare identities and executable lines, including every uncovered line."""
from collections import Counter
from pathlib import Path
import sys
import xml.etree.ElementTree as ET


def read(folder):
    suite = ET.parse(folder / 'junit.xml').getroot()
    names = Counter((t.attrib['classname'], t.attrib['name']) for t in suite.iter('testcase'))
    if not names or sum(names.values()) != int(suite.attrib['tests']):
        raise ValueError('incomplete suite inventory')
    report = ET.parse(folder / 'cobertura.xml')
    measured, hit = set(), set()
    for node in report.iter('class'):
        path = node.attrib['filename']
        if '/src/' in path:
            path = 'src/' + path.split('/src/', 1)[1]
        for line in node.findall('./lines/line'):
            key = (path, int(line.attrib['number']))
            measured.add(key)
            if int(line.attrib['hits']) > 0:
                hit.add(key)
    if not measured or not hit:
        raise ValueError('missing coverage lines')
    print(folder, 'examples', sum(names.values()), 'measured', len(measured), 'hit', len(hit))
    return names, measured, hit


def compare(full, cli, lsp):
    split = (cli[0] + lsp[0], cli[1] | lsp[1], cli[2] | lsp[2])
    failures = []
    for label, before, after in zip(('examples', 'measured', 'hit'), full, split):
        if before != after:
            failures.append(label)
            print(label, 'missing', len(before - after), 'extra', len(after - before))
            print('first discrepancies', sorted(before - after)[:5], sorted(after - before)[:5])
    for is_lsp, floor in [(False, '.coverage-floor'), (True, '.coverage-floor-amber-lsp')]:
        threshold = float(Path(floor).read_text().strip())
        counts = []
        for _, measured, hit in [full, split]:
            scope = {k for k in measured if k[0].startswith('src/amber_lsp/') == is_lsp}
            if not scope:
                raise ValueError('empty scope ' + floor)
            counts.append((len(hit & scope), len(scope), 100 * len(hit & scope) >= threshold * len(scope)))
        print(floor, 'full and merged', counts)
        if counts[0] != counts[1] or not counts[0][-1]:
            failures.append(floor)
    return failures


if __name__ == '__main__':
    data = [read(Path('reports') / group) for group in ('full', 'cli', 'lsp')]
    differences = compare(*data)
    if differences:
        sys.exit('retain the complete run: ' + ', '.join(differences))
    print('identical inventories, lines and floor decisions')
