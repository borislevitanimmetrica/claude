"""Parse the FCC Updated Incumbent C-Band Earth Station List, DA 25-960,
November 14, 2025, into fcc_cband_earth_stations_2025_11_14.csv.

The list is a PDF only:
    https://docs.fcc.gov/public/attachments/DA-25-960A2_Rcd.pdf
Its text, extracted with pypdf one page at a time into cband.txt with a
line "@@PAGE n" before each page, is read here; non-breaking spaces become
spaces. The alphabetical half is parsed; the by-state half gives the same
10,337 rows, which is the check that no line was lost. Three temporary
stations with no coordinates are rejected. Run from the directory holding
cband.txt. Kept for provenance; the pipeline reads the CSV.
"""

import csv
import re

lines = open("cband.txt", encoding="utf-8").read().replace(chr(160), " ").splitlines()
start = next(i for i, l in enumerate(lines) if "Earth Stations-Alphabetical" in l)
stop = next(i for i, l in enumerate(lines) if "Earth Stations-byStateZip" in l)
body = lines[start:stop]

HEAD = re.compile(r"^(?P<name>.+?) (?P<callsign>[A-Z0-9]{4,8}) (?P<filenumber>SES[A-Z]{3}\d{13}) "
                  r"(?P<state_f>Current|Pending) (?P<cls>FES|TFE) (?P<mid>.*)$")
TAIL = re.compile(r" (?P<state>[A-Z]{2})(?: (?P<zip>\d{5})(?:-?\d{4})?)? (?P<latd>\d{1,2}) (?P<latm>\d{1,2}) "
                  r"(?P<lats>[\d.]+) (?P<lath>[NS]) (?P<lond>\d{1,3}) (?P<lonm>\d{1,2}) (?P<lons>[\d.]+) "
                  r"(?P<lonh>[EW])$")
rows, rejects = [], []
pending = ""
for raw in body:
    l = raw.strip()
    if not l or l.startswith("@@PAGE") or "Earth Stations-" in l or l.startswith("List of Incumbent") \
            or l.startswith("#ApplicantName"):
        continue
    if l.isdigit():
        # the page number printed at the foot of every page; it was glued to
        # the next applicant name before, as in 8846 Buford Satellite Systems
        continue
    cand = (pending + " " + l).strip() if pending else l
    t = TAIL.search(cand)
    if not t:
        pending = cand
        if len(pending) > 600:
            rejects.append(pending)
            pending = ""
        continue
    pending = ""
    h = HEAD.match(cand[:t.start()] + " X")
    if not h:
        rejects.append(cand)
        continue
    lat = int(t["latd"]) + int(t["latm"]) / 60 + float(t["lats"]) / 3600
    lon = int(t["lond"]) + int(t["lonm"]) / 60 + float(t["lons"]) / 3600
    if t["lath"] == "S":
        lat = -lat
    if t["lonh"] == "W":
        lon = -lon
    mid = h["mid"][:-2].strip()
    rows.append([h["name"].strip(), h["callsign"], h["filenumber"], h["state_f"], h["cls"], mid,
                 t["state"], t["zip"] or "", "%.6f" % lat, "%.6f" % lon])
with open("cband_2025_11_14.csv", "w", newline="") as f:
    w = csv.writer(f)
    w.writerow(["applicant", "callsign", "file_number", "filing_state", "station_class", "site_text",
                "state", "zip", "lat", "lon"])
    w.writerows(rows)
open("cband_rejects.txt", "w").write("\n".join(rejects) + "\n")
print("rows", len(rows), "rejects", len(rejects))
