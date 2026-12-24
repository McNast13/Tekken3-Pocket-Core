#!/usr/bin/env python3
"""Check a multi-output Pocket MRA against its instance JSON: for each <rom index=N>, make a temp MRA with that block as
index 0, build it with mra-tools-c, compare md5 with the block's md5 and with instance slot N's md5.

  check_mra.py MRA_TOOL MRA INSTANCE_JSON ZIP_DIR      (MRA_TOOL = a built sebdel/mra-tools-c "mra" binary)"""
import sys, json, subprocess, tempfile, hashlib, os, xml.etree.ElementTree as ET
mra_tool, mra, inst, zips = sys.argv[1:5]
slots = {s["id"]: s for s in json.load(open(inst))["instance"]["data_slots"]}
root = ET.parse(mra).getroot(); bad = 0; seen = set()
for rom in root.findall("rom"):
    idx = int(rom.get("index")); seen.add(idx)
    r2 = ET.Element("misterromdescription"); ET.SubElement(r2, "setname").text = "t"
    b = ET.fromstring(ET.tostring(rom)); b.set("index", "0"); r2.append(b)
    with tempfile.TemporaryDirectory() as d:
        p = os.path.join(d, "t.mra"); ET.ElementTree(r2).write(p)
        subprocess.run([mra_tool, "-z", zips, "-O", d, "-o", "x", p], capture_output=True)
        out = os.path.join(d, "x.rom"); got = hashlib.md5(open(out, "rb").read()).hexdigest() if os.path.exists(out) else "missing"
    s = slots.get(idx); ok = s and got == rom.get("md5") == s["md5"]; bad += not ok
    print(f"index {idx}: {s['filename'] if s else 'NO SLOT'} {got} {'OK' if ok else 'MISMATCH'}")
missing = set(slots) - seen
if missing: print("instance slots with no MRA block:", sorted(missing)); bad += 1
sys.exit(1 if bad else 0)
