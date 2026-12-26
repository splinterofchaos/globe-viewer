"""Fetches the flag of every country on the map into assets/flags.

    python tools/fetch_flags.py [--refresh]

Wikidata says which flag is a country's, Wikimedia Commons has the file:

1. Each country in data/ne/ne_10m_admin_0_countries.geojson carries the
   identifier of its Wikidata item (`WIKIDATAID`) and Natural Earth's own
   code (`ADM0_A3`), which the baked map files keep.
2. The item's "flag image" statement (P41) names a file on Commons. Only
   the best-ranked statement counts, as with the `wdt:` prefix in SPARQL.
3. Commons renders that file, nearly always an SVG, as a PNG `WIDTH` pixels
   wide, and reports its author and licence.

Written to assets/flags:

    <ADM0_A3>.png   the rendering, as Commons made it
    CREDITS.md      file, author, licence and revision of every flag, which
                    the app shows in its "Sources and licences" dialogue

A flag already there is not downloaded again without --refresh; CREDITS.md
is rewritten every time, from what Commons says now. Countries with no
flag statement, or whose file is missing, are listed at the end and get no
flag: the app then keeps the system's cursor over them.

Needs Python 3 and curl (no packages). The queries go through curl, not
urllib: Python on Windows builds its trust store from every certificate in
the system store and fails the handshake when one of them has expired.
"""

import html
import json
import re
import subprocess
import sys
import urllib.parse
from pathlib import Path

PROJECT = Path(__file__).resolve().parent.parent
COUNTRIES = PROJECT / "data" / "ne" / "ne_10m_admin_0_countries.geojson"
FLAGS = PROJECT / "assets" / "flags"
WIKIDATA = "https://www.wikidata.org/w/api.php"
COMMONS = "https://commons.wikimedia.org/w/api.php"
# One of the widths Commons renders at. The app draws a flag some 40 pixels
# wide, more on a high-DPI display, and scales this down to that.
WIDTH = 250
ITEMS_PER_REQUEST = 25
USER_AGENT = "flag-fetch/1.0"


def download(address):
    """The bytes at an address. curl waits out a refusal (HTTP 429) itself."""
    command = ["curl", "--silent", "--show-error", "--fail", "--location",
               "--retry", "8", "--retry-max-time", "900", "--user-agent", USER_AGENT, address]
    return subprocess.run(command, check=True, capture_output=True).stdout


def api(endpoint, **parameters):
    """One query of a MediaWiki API. The parameters go in the body of a POST,
    percent-encoded here: file names are not all ASCII, and a command line
    on Windows does not carry every character."""
    body = urllib.parse.urlencode({"format": "json", "formatversion": "2", **parameters}).encode("ascii")
    command = ["curl", "--silent", "--show-error", "--fail", "--location", "--compressed",
               "--retry", "8", "--retry-max-time", "900", "--user-agent", USER_AGENT, "--data-binary", "@-", endpoint]
    return json.loads(subprocess.run(command, input=body, check=True, capture_output=True).stdout.decode("utf-8"))


def batches(items):
    for start in range(0, len(items), ITEMS_PER_REQUEST):
        yield items[start:start + ITEMS_PER_REQUEST]


def countries():
    """Every country of the map as {ADM0_A3: (English name, Wikidata item)}."""
    found = {}
    with open(COUNTRIES, encoding="utf-8") as file:
        for feature in json.load(file)["features"]:
            properties = feature["properties"]
            code = properties["ADM0_A3"]
            found[code] = (properties.get("NAME_EN") or properties["NAME"], properties.get("WIKIDATAID") or "")
    return found


def flag_files(items):
    """{item: Commons file name} from each item's best-ranked P41 statement."""
    files = {}
    for batch in batches(sorted(items)):
        entities = api(WIKIDATA, action="wbgetentities", ids="|".join(batch), props="claims")["entities"]
        for item, entity in entities.items():
            statements = [s for s in entity.get("claims", {}).get("P41", [])
                          if s["rank"] != "deprecated" and s["mainsnak"]["snaktype"] == "value"]
            preferred = [s for s in statements if s["rank"] == "preferred"]
            best = preferred or statements
            if best:
                files[item] = best[0]["mainsnak"]["datavalue"]["value"]
    return files


def plain(markup):
    """Commons gives authors as HTML; this is the text of it on one line."""
    text = re.sub(r"<(style|script)\b.*?</\1>", "", markup, flags=re.DOTALL)
    text = html.unescape(re.sub(r"<[^>]+>", " ", text))
    return re.sub(r"\s+", " ", text).strip()


def commons_records(names):
    """{file name: what Commons says of it}: the address of its rendering,
    its page, author, licence and the time of the revision rendered."""
    records = {}
    for batch in batches(sorted(names)):
        answer = api(COMMONS, action="query", titles="|".join("File:" + name for name in batch),
                     prop="imageinfo", iiprop="url|timestamp|sha1|extmetadata", iiurlwidth=WIDTH,
                     iiextmetadatafilter="LicenseShortName|LicenseUrl|Artist|AttributionRequired")["query"]
        # The answer names each file as Commons spells it, which may not be
        # how Wikidata does (underscores for spaces, say).
        spelled = {entry["to"]: entry["from"] for entry in answer.get("normalized", [])}
        for page in answer["pages"]:
            asked = spelled.get(page["title"], page["title"]).removeprefix("File:")
            if "imageinfo" not in page:
                continue
            info = page["imageinfo"][0]
            about = {key: value["value"] for key, value in info.get("extmetadata", {}).items()}
            records[asked] = {
                "rendering": info["thumburl"].split("?")[0],
                "page": info["descriptionurl"],
                "revision": info["timestamp"],
                "sha1": info["sha1"],
                "author": plain(about.get("Artist", "")),
                "licence": plain(about.get("LicenseShortName", "")),
                "licence_url": about.get("LicenseUrl", ""),
                "attribution_required": about.get("AttributionRequired", "") == "true",
            }
    return records


def credits(rows):
    """CREDITS.md, in the Markdown subset the app's dialogue reads."""
    lines = [
        "## Flag credits",
        "",
        "Each country's flag is the file that its Wikidata item names as its flag "
        "image (property P41), rendered by Wikimedia Commons as a PNG "
        f"{WIDTH} pixels wide and not altered since. Below: the country, the file on Commons, "
        "its author as Commons gives it, its licence, and the revision rendered.",
        "",
    ]
    for code, name, file, record in rows:
        author = record["author"].rstrip(". ") or "author not stated"
        # Characters that would read as markup in the app's Markdown subset.
        author = re.sub(r"[*`<>\[\]|\\]", "", author)
        if len(author) > 160:
            author = author[:157].rstrip() + "..."
        lines.append(f"- **{name}** (`{code}`): `{file}`, {author}. {record['licence'] or 'Licence not stated'}. "
                     f"Revision of {record['revision'][:10]}. <{record['page']}>")
    return "\n".join(lines) + "\n"


def main():
    refresh = "--refresh" in sys.argv[1:]
    FLAGS.mkdir(parents=True, exist_ok=True)

    wanted = countries()
    files = flag_files({item for _, item in wanted.values() if item})
    records = commons_records(set(files.values()))

    rows, without = [], []
    for code, (name, item) in sorted(wanted.items()):
        file = files.get(item)
        record = records.get(file) if file else None
        if record is None:
            without.append(f"{code} {name}: " + ("no Wikidata item" if not item else "no flag statement" if not file else f"{file} is not on Commons"))
            continue
        target = FLAGS / f"{code}.png"
        if refresh or not target.exists():
            target.write_bytes(download(record["rendering"]))
        rows.append((code, name, file, record))

    (FLAGS / "CREDITS.md").write_text(credits(rows), encoding="utf-8", newline="\n")

    licences = {}
    for _, _, _, record in rows:
        licences[record["licence"]] = licences.get(record["licence"], 0) + 1
    report = [f"{len(rows)} flags in {FLAGS}"]
    report += [f"  {count:4d}  {licence or '(not stated)'}" for licence, count in sorted(licences.items(), key=lambda entry: -entry[1])]
    report += ["attribution required: " + ", ".join(code for code, _, _, record in rows if record["attribution_required"])]
    report += [f"{len(without)} without a flag:"] + ["  " + line for line in without]
    sys.stdout.buffer.write(("\n".join(report) + "\n").encode("utf-8"))


if __name__ == "__main__":
    main()
