"""Fetches the flag of every country on the map, and of every state and
province that has one, into assets/flags.

    python tools/fetch_flags.py [--refresh]

Wikidata says which flag is a country's, Wikimedia Commons has the file:

1. Each country in static_assets/ne/ne_10m_admin_0_countries.geojson carries the
   identifier of its Wikidata item (`WIKIDATAID`) and Natural Earth's own
   code (`ADM0_A3`), which the baked map files keep.
2. The item's "flag image" statement (P41) names a file on Commons. Only
   the best-ranked statement counts, as with the `wdt:` prefix in SPARQL.
3. Commons renders that file, nearly always an SVG, as a PNG `WIDTH` pixels
   wide, and reports its author and licence.

States and provinces (static_assets/ne/ne_10m_admin_1_states_provinces.geojson,
`wikidataid`) go the same way, by rules that need no judgement:

- Of a region's flag statements the one used is the best-ranked; among
  those, one with no end time (P582) before one with; then the one with the
  latest start time (P580); then the one with the lowest statement id.
- A region whose flag is the file of its country's flag has no flag of its
  own, and neither has one whose Wikidata item is another region's too
  (the item is then the wrong one for at least one of them).
- A file with no licence stated, or under the GFDL alone, is not used.

One flag is not found through Wikidata but named here (`CHOSEN`): Earth's,
the International Flag of Planet Earth, which the boat flies when the
user's home is Earth. It is no country's, so no item names it.

Written to assets/flags:

    <ADM0_A3>.png           a country's flag, as Commons rendered it
    EARTH.png               Earth's
    regions/<item>.png      a region's, by its Wikidata item (Q...)
    CREDITS.md              file, author, licence and revision of every
                            flag, which the app shows in its "Sources and
                            licences" dialogue

A flag already there is not downloaded again without --refresh; CREDITS.md
is rewritten every time, from what Commons says now. Countries with no
flag statement, or whose file is missing, are listed at the end and get no
flag: the app then keeps the system's cursor over them.

Needs Python 3 and curl (no packages; see download.py).
"""

import html
import json
import re
import sys
import urllib.parse
from pathlib import Path

from download import fetch
from progress import Count, say

PROJECT = Path(__file__).resolve().parent.parent
COUNTRIES = PROJECT / "static_assets" / "ne" / "ne_10m_admin_0_countries.geojson"
REGIONS = PROJECT / "static_assets" / "ne" / "ne_10m_admin_1_states_provinces.geojson"
FLAGS = PROJECT / "assets" / "flags"
WIKIDATA = "https://www.wikidata.org/w/api.php"
COMMONS = "https://commons.wikimedia.org/w/api.php"
# One of the widths Commons renders at. The app draws a flag some 40 pixels
# wide, more on a high-DPI display, and scales this down to that.
WIDTH = 250
# The most that either API gives a client that is not logged in.
ITEMS_PER_REQUEST = 50
# Flags named here and not by Wikidata: {file's name in assets/flags:
# (what it is the flag of, its file on Commons)}.
CHOSEN = {"EARTH": ("Earth", "International Flag of Planet Earth.svg")}


def download(address):
    """The bytes at an address."""
    return fetch(address)


def api(endpoint, **parameters):
    """One query of a MediaWiki API. The parameters go in the body of a POST,
    percent-encoded here: file names are not all ASCII, and a command line
    on Windows does not carry every character."""
    body = urllib.parse.urlencode({"format": "json", "formatversion": "2", **parameters}).encode("ascii")
    return json.loads(fetch(endpoint, ["--data-binary", "@-"], body=body).decode("utf-8"))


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
    count = Count("requests", len(list(batches(sorted(items)))))
    for batch in batches(sorted(items)):
        entities = api(WIKIDATA, action="wbgetentities", ids="|".join(batch), props="claims")["entities"]
        count.one()
        for item, entity in entities.items():
            statements = [s for s in entity.get("claims", {}).get("P41", [])
                          if s["rank"] != "deprecated" and s["mainsnak"]["snaktype"] == "value"]
            preferred = [s for s in statements if s["rank"] == "preferred"]
            best = preferred or statements
            if best:
                files[item] = best[0]["mainsnak"]["datavalue"]["value"]
    return files


def regions():
    """Every state and province of the map with a Wikidata item of its own,
    as {item: (English name, ADM0_A3 of its country)}."""
    names = {}
    with open(REGIONS, encoding="utf-8") as file:
        features = json.load(file)["features"]
    for feature in features:
        properties = feature["properties"]
        item = properties.get("wikidataid") or ""
        if re.fullmatch(r"Q[0-9]+", item):
            names.setdefault(item, set()).add(properties.get("name") or "")
    found = {}
    for feature in features:
        properties = feature["properties"]
        item = properties.get("wikidataid") or ""
        if len(names.get(item, ())) == 1:
            found[item] = (properties.get("name_en") or properties.get("name") or item, properties["adm0_a3"])
    return found


def time_of(statement, qualifier):
    """A statement's time qualifier, as text that sorts by time; "" for none."""
    for snak in statement.get("qualifiers", {}).get(qualifier, []):
        if snak["snaktype"] == "value":
            sign, rest = snak["datavalue"]["value"]["time"][0], snak["datavalue"]["value"]["time"][1:]
            # Years are padded to a fixed width; none here is before the era.
            return ("0" if sign == "-" else "1") + rest.rjust(40, "0")
    return ""


def regional_flag_files(items):
    """{item: Commons file name}, by the rules at the top of this file."""
    files = {}
    count = Count("requests", len(list(batches(sorted(items)))))
    for batch in batches(sorted(items)):
        entities = api(WIKIDATA, action="wbgetentities", ids="|".join(batch), props="claims")["entities"]
        count.one()
        for item, entity in entities.items():
            statements = [s for s in entity.get("claims", {}).get("P41", [])
                          if s["rank"] != "deprecated" and s["mainsnak"]["snaktype"] == "value"]
            preferred = [s for s in statements if s["rank"] == "preferred"]
            best = preferred or statements
            if not best:
                continue
            current = [s for s in best if "P582" not in s.get("qualifiers", {})] or best
            latest = max(time_of(s, "P580") for s in current)
            chosen = min((s for s in current if time_of(s, "P580") == latest), key=lambda s: s["id"])
            files[item] = chosen["mainsnak"]["datavalue"]["value"]
    return files


def usable(record):
    """Whether a file's licence lets the app carry it: one is stated, and it
    is not the GFDL alone."""
    licence = record["licence"]
    return bool(licence) and not re.fullmatch(r"GFDL( [0-9.]+)?", licence, flags=re.IGNORECASE)


def plain(markup):
    """Commons gives authors as HTML; this is the text of it on one line."""
    text = re.sub(r"<(style|script)\b.*?</\1>", "", markup, flags=re.DOTALL)
    text = html.unescape(re.sub(r"<[^>]+>", " ", text))
    return re.sub(r"\s+", " ", text).strip()


def commons_records(names):
    """{file name: what Commons says of it}: the address of its rendering,
    its page, author, licence and the time of the revision rendered."""
    records = {}
    count = Count("requests", len(list(batches(sorted(names)))))
    for batch in batches(sorted(names)):
        count.one()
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


def credits(rows, regional_rows):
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
    lines += credit_lines(rows)
    lines += [
        "",
        "## Regional flag credits",
        "",
        "The flags of states and provinces are found and rendered the same way, each through "
        "the Wikidata item that Natural Earth records for the region. Below: the region, "
        "its Wikidata item, and the same particulars.",
        "",
    ]
    lines += credit_lines(regional_rows)
    return "\n".join(lines) + "\n"


def credit_lines(rows):
    lines = []
    for code, name, file, record in rows:
        author = record["author"].rstrip(". ") or "author not stated"
        # Characters that would read as markup in the app's Markdown subset.
        author = re.sub(r"[*`<>\[\]|\\]", "", author)
        if len(author) > 160:
            author = author[:157].rstrip() + "..."
        lines.append(f"- **{name}** (`{code}`): `{file}`, {author}. {record['licence'] or 'Licence not stated'}. "
                     f"Revision of {record['revision'][:10]}. <{record['page']}>")
    return lines


def main():
    refresh = "--refresh" in sys.argv[1:]
    FLAGS.mkdir(parents=True, exist_ok=True)

    wanted = countries()
    say(f"asking Wikidata which file is the flag of each of {len(wanted)} countries")
    files = flag_files({item for _, item in wanted.values() if item})
    for code, (name, file) in CHOSEN.items():
        wanted[code] = (name, "chosen " + code)
        files["chosen " + code] = file
    say(f"asking Wikimedia Commons for the address, author and licence of {len(set(files.values()))} files")
    records = commons_records(set(files.values()))

    say(f"downloading the countries' flags into {FLAGS} (those already there are kept)")
    count = Count("countries", len(wanted))
    rows, without = [], []
    for code, (name, item) in sorted(wanted.items()):
        file = files.get(item)
        record = records.get(file) if file else None
        if record is None:
            without.append(f"{code} {name}: " + ("no Wikidata item" if not item else "no flag statement" if not file else f"{file} is not on Commons"))
            count.one()
            continue
        target = FLAGS / f"{code}.png"
        if refresh or not target.exists():
            target.write_bytes(download(record["rendering"]))
        rows.append((code, name, file, record))
        count.one()

    # The states and provinces.
    (FLAGS / "regions").mkdir(exist_ok=True)
    wanted_regions = regions()
    say(f"asking Wikidata which file is the flag of each of {len(wanted_regions)} states and provinces")
    regional_files = regional_flag_files(set(wanted_regions))
    say(f"asking Wikimedia Commons for the address, author and licence of {len(set(regional_files.values()))} files")
    regional_records = commons_records(set(regional_files.values()))
    say(f"downloading the regions' flags into {FLAGS / 'regions'} (those already there are kept)")
    count = Count("regions", len(wanted_regions))
    country_file = {code: files.get(item) for code, (_, item) in wanted.items()}
    regional_rows, dropped = [], {}
    kept = set()
    for item, (name, country) in sorted(wanted_regions.items(), key=lambda entry: (entry[1][1], entry[1][0], entry[0])):
        file = regional_files.get(item)
        record = regional_records.get(file) if file else None
        reason = ("no flag statement" if not file else "file is not on Commons" if record is None
                  else "its country's flag" if file == country_file.get(country)
                  else "no licence stated, or the GFDL alone" if not usable(record) else None)
        count.one()
        if reason:
            dropped[reason] = dropped.get(reason, 0) + 1
            continue
        target = FLAGS / "regions" / f"{item}.png"
        if refresh or not target.exists():
            target.write_bytes(download(record["rendering"]))
        kept.add(target.name)
        regional_rows.append((item, f"{name}, {wanted[country][0] if country in wanted else country}", file, record))
    # A region that no longer has a flag loses its file.
    for stale in (FLAGS / "regions").glob("*.png"):
        if stale.name not in kept:
            stale.unlink()

    (FLAGS / "CREDITS.md").write_text(credits(rows, regional_rows), encoding="utf-8", newline="\n")

    licences = {}
    for _, _, _, record in rows:
        licences[record["licence"]] = licences.get(record["licence"], 0) + 1
    report = [f"{len(rows)} flags in {FLAGS}"]
    report += [f"  {count:4d}  {licence or '(not stated)'}" for licence, count in sorted(licences.items(), key=lambda entry: -entry[1])]
    report += ["attribution required: " + ", ".join(code for code, _, _, record in rows if record["attribution_required"])]
    report += [f"{len(without)} without a flag:"] + ["  " + line for line in without]
    report += [f"{len(regional_rows)} regional flags of {len(wanted_regions)} regions with an item of their own"]
    report += [f"  {count:4d} without: {reason}" for reason, count in sorted(dropped.items())]
    sys.stdout.buffer.write(("\n".join(report) + "\n").encode("utf-8"))


if __name__ == "__main__":
    main()
