"""危險物與速度契約回歸；產物只寫指定暫存目錄。"""
from pathlib import Path
import subprocess
import sys

root = Path(__file__).resolve().parents[1]
scratch = Path(sys.argv[1]).resolve()
scratch.mkdir(parents=True, exist_ok=True)
subprocess.run([
    '/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/swiftc',
    '-sdk', '/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk',
    '-module-cache-path', str(scratch / 'cache'),
    str(root / 'GravityRunforge/LevelDocument.swift'), str(root / 'GravityRunforge/RunSimulation.swift'),
    str(root / 'checks/RunRulesChecks.swift'), '-o', str(scratch / 'run-rules')
], check=True)
subprocess.run([str(scratch / 'run-rules')], check=True)
