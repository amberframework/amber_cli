"""Select examples and merge the two verified line inventories."""
from collections import Counter
from pathlib import Path
import json
import sys
import xml.etree.ElementTree as ET

GROUPS = ('cli', 'lsp')


def inventory(path):
    suite = ET.parse(path).getroot()
    if any(int(suite.get(key, '0')) != 0 for key in ('failures', 'errors')):
        raise ValueError('failed suite')
    names = Counter()
    for case in suite.iter('testcase'):
        file = Path(case.attrib['file']).resolve().relative_to(Path.cwd() / 'spec')
        line = int(case.attrib['line'])
        if line < 1:
            raise ValueError('invalid example line')
        names[(file, line, case.attrib['classname'], case.attrib['name'])] += 1
    if not names or sum(names.values()) != int(suite.attrib['tests']):
        raise ValueError('incomplete suite inventory')
    return names


def select(names, group):
    if group not in GROUPS:
        raise ValueError('unknown coverage group')
    chosen = Counter({k: v for k, v in names.items() if (k[0].parts[0] == 'amber_lsp') == (group == 'lsp')})
    if not chosen:
        raise ValueError('empty selection')
    return chosen


def locations(path, group):
    chosen = select(inventory(path), group)
    return sorted({f'{Path.cwd() / "spec" / file}:{line}' for file, line, _, _ in chosen})


def lines(path):
    report = ET.parse(path)
    roots = [Path(item.text) for item in report.iter('source') if item.text]
    if len(roots) != 1 or roots[0].name != 'src':
        raise ValueError('ambiguous coverage source')
    measured, hit = set(), set()
    for node in report.iter('class'):
        file = (roots[0] / node.attrib['filename']).relative_to(roots[0])
        if not file.parts or '..' in file.parts:
            raise ValueError('ambiguous coverage path')
        for line in node.findall('./lines/line'):
            key = (str(Path('src') / file), int(line.attrib['number']))
            hits = int(line.attrib['hits'])
            if key[1] < 1 or hits < 0:
                raise ValueError('invalid line')
            measured.add(key)
            if hits > 0:
                hit.add(key)
    if not measured:
        raise ValueError('missing coverage lines')
    return measured, hit


def merge(root):
    first, second = [inventory(root / group / 'list.xml') for group in GROUPS]
    if first != second:
        raise ValueError('different complete inventories')
    for group in GROUPS:
        if inventory(root / group / 'junit.xml') != select(first, group):
            raise ValueError(f'incomplete {group} inventory')
    (measured, cli), (other, lsp) = [lines(root / group / 'cobertura.xml') for group in GROUPS]
    if measured != other:
        raise ValueError('different executable lines')
    totals = Counter(file for file, _ in measured)
    covered = Counter(file for file, _ in cli | lsp)
    if {file.startswith('src/amber_lsp/') for file in totals} != {True, False}:
        raise ValueError('missing coverage scope')
    return {'files': [{'file': file, 'total_lines': totals[file], 'covered_lines': covered[file]}
                      for file in sorted(totals)]}


if __name__ == '__main__':
    if len(sys.argv) == 4 and sys.argv[1] == 'locations':
        print(*locations(*sys.argv[2:]), sep='\n')
    elif sys.argv[1:] == ['merge']:
        print(json.dumps(merge(Path('reports'))))
    else:
        sys.exit('expected locations FILE GROUP or merge')
