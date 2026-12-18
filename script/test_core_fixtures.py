#!/usr/bin/env python3
"""Execute the existing XCTest methods when this Mac's XCTest Swift overlay is missing."""
import os
import re
import subprocess
import tempfile
from pathlib import Path

root = Path(__file__).resolve().parents[1]
sources = []
cases = []
for test in sorted((root / 'Tests/TranscriptCoreTests').glob('*.swift')):
    source = test.read_text().replace('import XCTest', 'import Foundation').replace('@testable import TranscriptCore', '')
    case = re.search(r'class (\w+): XCTestCase', source).group(1)
    sources.append(source.replace(': XCTestCase', ''))
    cases.append((case, re.findall(r'func (test\w+)\(\)( async)?( throws)?', source)))
source = '\n'.join(sources)
assertions = '''
func XCTAssertTrue(_ value: @autoclosure () -> Bool, file: StaticString = #file, line: UInt = #line) {
    if !value() { fatalError("Expected true", file: file, line: line) }
}
func XCTAssertNil<T>(_ value: @autoclosure () -> T?, file: StaticString = #file, line: UInt = #line) {
    if value() != nil { fatalError("Expected nil", file: file, line: line) }
}
func XCTAssertNotNil<T>(_ value: @autoclosure () -> T?, file: StaticString = #file, line: UInt = #line) {
    if value() == nil { fatalError("Expected non-nil value", file: file, line: line) }
}
func XCTAssertFalse(_ value: @autoclosure () -> Bool, file: StaticString = #file, line: UInt = #line) {
    if value() { fatalError("Expected false", file: file, line: line) }
}
func XCTAssertEqual<T: Equatable>(_ actual: @autoclosure () throws -> T, _ expected: @autoclosure () throws -> T,
                                  file: StaticString = #file, line: UInt = #line) {
    do {
        let a = try actual(), e = try expected()
        if a != e { fatalError("Expected \\(e), got \\(a)", file: file, line: line) }
    } catch { fatalError("Unexpected error: \\(error)", file: file, line: line) }
}
func XCTAssertThrowsError<T>(_ value: @autoclosure () throws -> T, file: StaticString = #file, line: UInt = #line) {
    do { _ = try value() } catch { return }
    fatalError("Expected error", file: file, line: line)
}
func XCTUnwrap<T>(_ value: @autoclosure () throws -> T?, file: StaticString = #file, line: UInt = #line) throws -> T {
    guard let result = try value() else { fatalError("Expected value", file: file, line: line) }
    return result
}
'''
runner = '\n@main struct CoreFixtures { static func main() async throws {\n'
count = 0
for index, (case, methods) in enumerate(cases):
    runner += f' let tests{index} = {case}()\n'
    for name, asynchronous, throws in methods:
        count += 1
        runner += f' {"try " if throws else ""}{"await " if asynchronous else ""}tests{index}.{name}(); print("PASS {name}")\n'
runner += f' print("{count} Swift core fixture tests passed")\n}}}}\n'
with tempfile.TemporaryDirectory(prefix='live-transcript-tests-') as directory:
    folder = Path(directory)
    combined = folder / 'CoreFixtures.swift'
    combined.write_text(assertions + source + runner)
    argv = ['swiftc', '-parse-as-library']
    if os.environ.get('SDKROOT'):
        argv += ['-sdk', os.environ['SDKROOT']]
    argv += [str(path) for path in sorted((root / 'Sources/TranscriptCore').glob('*.swift'))]
    argv += [str(combined), '-o', str(folder / 'fixtures')]
    subprocess.run(argv, check=True)
    subprocess.run([str(folder / 'fixtures')], check=True)
