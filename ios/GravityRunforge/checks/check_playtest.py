"""共用地圖、存檔與玩法回歸；產物只寫指定暫存目錄。"""
from pathlib import Path
import subprocess
import sys

root = Path(__file__).resolve().parents[1]
scratch = Path(sys.argv[1]).resolve()
scratch.mkdir(parents=True, exist_ok=True)
swift = Path('/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/swiftc')
subprocess.run([
    str(swift), '-sdk', '/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk',
    '-module-cache-path', str(scratch / 'cache'),
    *[str(root / 'GravityRunforge' / name) for name in ['LevelDocument.swift', 'LocalMapStore.swift', 'RunSimulation.swift']],
    str(root / 'checks/PlaytestChecks.swift'), '-o', str(scratch / 'playtest-checks')
], check=True)
subprocess.run([str(scratch / 'playtest-checks'), str(scratch / 'data'), str(root / 'GravityRunforge/SampleLevel.json'), *sys.argv[2:]], check=True)
