#!/usr/bin/env python3
import json
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
PBX = ROOT / "PlumeFrancaise.xcodeproj" / "project.pbxproj"

data = json.loads(
    subprocess.check_output(["plutil", "-convert", "json", "-o", "-", str(PBX)], text=True)
)
objects = data["objects"]

target_id = next(
    oid for oid, obj in objects.items()
    if obj.get("isa") == "PBXNativeTarget" and obj.get("name") == "PlumeFrancaise"
)
target = objects[target_id]

phase_files = {}
for phase_id in target["buildPhases"]:
    phase = objects[phase_id]
    isa = phase.get("isa")
    if isa in ("PBXSourcesBuildPhase", "PBXFrameworksBuildPhase"):
        refs = []
        for bf_id in phase.get("files", []):
            bf = objects[bf_id]
            fr = objects[bf["fileRef"]]
            refs.append(fr.get("path") or fr.get("name"))
        phase_files[isa] = set(refs)

sources = phase_files["PBXSourcesBuildPhase"]
frameworks = phase_files["PBXFrameworksBuildPhase"]

src_impls = {
    f"src/{p.name}"
    for p in (ROOT / "src").iterdir()
    if p.is_file() and p.suffix in {".m", ".mm", ".c", ".cpp"}
}
missing_sources = sorted(src_impls - sources)
assert not missing_sources, f"Sources missing from PlumeFrancaise Xcode target: {missing_sources}"

uses_ca = any(
    "kCACornerCurveContinuous" in p.read_text(encoding="utf-8", errors="ignore")
    for p in (ROOT / "src").iterdir()
    if p.is_file() and p.suffix in {".m", ".mm", ".h"}
)
if uses_ca:
    assert any("QuartzCore.framework" in f for f in frameworks), (
        "QuartzCore.framework is not linked in PlumeFrancaise Xcode target"
    )

print(f"OK: {len(src_impls)} src files verified in PlumeFrancaise target; QuartzCore linked={uses_ca}")
