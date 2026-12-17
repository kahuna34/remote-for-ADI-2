#!/usr/bin/env python3
"""Exercise production macOS/Windows capture selection without attached hardware.

The Swift selector is extracted from AnalyzerCapture.swift so this small harness
needs Foundation only, rather than a running Flutter application.
"""
import argparse
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]

CPP = r'''
#include "analyzer_device_match.h"
#include <cassert>
using adi_capture::Device;
using adi_capture::Select;
int main() {
  const std::vector<Device> devices = {
    {"ADI-2 Pro", "99000001", ""},
    {"ADI-2 DAC", "99000002", ""},
    {"ADI-2/4 Pro EX", "99000003", ""},
    {"ADI-2 Pro", "99000004", ""}
  };
  for (size_t i = 0; i < devices.size(); ++i) {
    assert(Select(devices, devices[i].name + " (" + devices[i].serial + ")") == std::vector<size_t>{i});
  }
  assert(Select(devices, "ADI-2 Pro").size() == 2);
  assert(Select(devices, "ADI-2/4 Pro EX") == std::vector<size_t>{2});
  assert(Select(devices, "ADI-2 Pro (99000009)").empty());
  assert(Select(devices, "").size() == 4);
  const Device anonymous{"ADI-2 Pro", "", ""};
  assert(Select({anonymous}, "ADI-2 Pro").size() == 1);
  assert(Select({anonymous, anonymous}, "ADI-2 Pro").size() == 2);
  assert(Select({anonymous, devices[0]}, "ADI-2 Pro (99000001)") == std::vector<size_t>{1});
  assert(Select({devices[0], devices[0]}, "ADI-2 Pro (99000001)").size() == 2);
  const Device id{"ADI-2 Pro", "", "USB:RME:99000004:input"};
  assert(Select({devices[0], id}, "ADI-2 Pro (99000004)") == std::vector<size_t>{1});
  const Device named{"ADI-2 Pro (99000004)", "", ""};
  assert(Select({devices[0], named}, "ADI-2 Pro (99000004)") == std::vector<size_t>{1});
  assert(!adi_capture::HasSerialToken("USB:1990000040", "99000004"));
  return 0;
}
'''

SWIFT = r'''
let devices = [
  AdiCaptureTarget.Descriptor(name: "ADI-2 Pro", serial: "99000001", identifiers: []),
  AdiCaptureTarget.Descriptor(name: "ADI-2 DAC", serial: "99000002", identifiers: []),
  AdiCaptureTarget.Descriptor(name: "ADI-2/4 Pro EX", serial: "99000003", identifiers: []),
  AdiCaptureTarget.Descriptor(name: "ADI-2 Pro", serial: "99000004", identifiers: [])
]
func select(_ list: [AdiCaptureTarget.Descriptor], _ target: String?) -> [Int] {
  AdiCaptureTarget.select(Array(list.indices), target: target) { list[$0] }
}
for i in devices.indices {
  assert(select(devices, devices[i].name + " (" + devices[i].serial! + ")") == [i])
  let reversed = Array(devices.reversed())
  assert(select(reversed, devices[i].name + " (" + devices[i].serial! + ")") == [3 - i])
}
assert(select(devices, "ADI-2 Pro").count == 2)
assert(select(devices, "ADI-2/4 Pro EX") == [2])
assert(select(devices, "ADI-2 Pro (99000009)").isEmpty)
assert(select(devices, nil).count == 4)
let anonymous = AdiCaptureTarget.Descriptor(name: "ADI-2 Pro", serial: nil, identifiers: [])
assert(select([anonymous], "ADI-2 Pro") == [0])
assert(select([anonymous, anonymous], "ADI-2 Pro").count == 2)
assert(select([anonymous, devices[0]], "ADI-2 Pro (99000001)") == [1])
assert(select([devices[0], devices[0]], "ADI-2 Pro (99000001)").count == 2)
for identifiers in [["AppleUSBAudioEngine:RME:ADI-2 Pro:99000004:1"], ["", "RME:99000004"]] {
  let uid = AdiCaptureTarget.Descriptor(name: "ADI-2 Pro", serial: nil, identifiers: identifiers)
  assert(select([devices[0], uid], "ADI-2 Pro (99000004)") == [1])
}
let named = AdiCaptureTarget.Descriptor(name: "ADI-2 Pro (99000004)", serial: nil, identifiers: [])
assert(select([devices[0], named], "ADI-2 Pro (99000004)") == [1])
let substring = AdiCaptureTarget.Descriptor(name: "ADI-2 Pro", serial: nil, identifiers: ["USB:1990000010"])
assert(AdiCaptureTarget.score(substring, target: "ADI-2 Pro (99000001)") == 0)
// CoreAudio's explicit name must not be hidden by another registry serial.
let conflicting = AdiCaptureTarget.Descriptor(name: "ADI-2 Pro (99000004)", serial: "0", identifiers: [])
assert(select([devices[0], conflicting], "ADI-2 Pro (99000004)") == [1])
let padded = AdiCaptureTarget.Descriptor(name: "ADI-2 Pro", serial: " 99000004 ", identifiers: [])
assert(select([devices[0], padded], "ADI-2 Pro (99000004)") == [1])
assert(select([anonymous], "ADI-2 Pro (99000009)").isEmpty)
for shortened in ["ADI-2 Pro …04", "ADI-2 Pro ...04", "ADI-2/4 Pro EX …03"] {
  assert(select(devices, shortened).isEmpty)
}
// The two units described in Round 62, including absent serial properties.
let mixed = [
  AdiCaptureTarget.Descriptor(name: "ADI-2 Pro (99000001)", serial: nil, identifiers: []),
  AdiCaptureTarget.Descriptor(name: "ADI-2/4 Pro EX (99000003)", serial: "0", identifiers: [])
]
assert(select(mixed, mixed[0].name) == [0])
assert(select(mixed, mixed[1].name) == [1])
for device in mixed {
  let log = AdiCaptureTarget.logLabel(device)
  assert(!log.contains(AdiCaptureTarget.serialInName(device.name)!))
  assert(log.hasSuffix(device.name.contains("/4") ? "...03" : "...01"))
}
'''


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--cpp-only', action='store_true')
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix='adi2_round56_') as directory:
        temp = Path(directory)
        compiler = shutil.which('clang++') or shutil.which('g++')
        if not compiler:
            raise RuntimeError('A C++ compiler is required')
        source = temp / 'selection.cpp'
        source.write_text(CPP)
        binary = temp / 'selection_cpp'
        subprocess.run([compiler, '-std=c++17', '-Wall', '-Wextra', '-Werror',
                        '-I', str(ROOT / 'host/windows/runner'), str(source), '-o', str(binary)], check=True)
        subprocess.run([str(binary)], check=True)
        print('OK: Windows selector (mixed units, equal models, serial/ID, ambiguity).')
        if sys.platform == 'darwin' and not args.cpp_only:
            production = (ROOT / 'host/macos/Runner/AnalyzerCapture.swift').read_text()
            selector = 'enum AdiCaptureTarget {' + production.split('enum AdiCaptureTarget {', 1)[1]
            source = temp / 'selection.swift'
            source.write_text('import Foundation\n' + selector + '\n' + SWIFT)
            binary = temp / 'selection_swift'
            subprocess.run(['swiftc', '-module-cache-path', str(temp / 'cache'), str(source),
                            '-o', str(binary)], check=True)
            subprocess.run([str(binary)], check=True)
            print('OK: macOS selector (mixed units, equal models, UID/ModelUID, ambiguity).')


if __name__ == '__main__':
    main()
