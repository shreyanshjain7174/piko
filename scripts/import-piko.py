"""Puts the pictures from render-piko.py into PikoUI's asset catalog.

  python3 scripts/import-piko.py FULL_DIR HEAD_DIR
"""
import json
import pathlib
import subprocess
import sys

full, head = map(pathlib.Path, sys.argv[1:3])
catalog = pathlib.Path(__file__).parent.parent / "Sources/PikoUI/Resources/PikoColors.xcassets/Piko"
info = {"author": "xcode", "version": 1}
catalog.mkdir(exist_ok=True)
(catalog / "Contents.json").write_text(json.dumps({"info": info}, indent=2) + "\n")
for framing, folder, pixels in (("full", full, 640), ("head", head, 180), ("tiny", head, 96)):
    for picture in sorted(folder.glob("*.png")):
        name = f"piko-{framing}-{picture.stem}"
        asset = catalog / f"{name}.imageset"
        asset.mkdir(exist_ok=True)
        subprocess.run(["sips", "-z", str(pixels), str(pixels), str(picture), "--out", str(asset / f"{name}.png")],
                       check=True, capture_output=True)
        contents = {"images": [{"filename": f"{name}.png", "idiom": "universal", "scale": "3x"}], "info": info,
                    "properties": {"compression-type": "lossy"}}
        (asset / "Contents.json").write_text(json.dumps(contents, indent=2) + "\n")
