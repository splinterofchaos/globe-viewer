"""Fetches the endonyms of the states and provinces from Wikidata.

    python -I tools/fetch_region_endonyms.py <cache folder> [report.txt]

Writes data/wikidata/region_endonyms.tsv, which `zig build bake` joins to
Natural Earth's regions, and a report of what was found and what was not.

Regions follow the countries' rule (tools/endonyms.zig): Wikidata is the
authority, and a region's endonym is Wikidata's label for it, verbatim, in
the language its country's endonym is in. Nothing is matched by name:

1. Each region in data/ne/ne_10m_admin_1_states_provinces.geojson carries
   the identifier of its Wikidata item (`wikidataid`) and its country's
   code (`adm0_a3`); each country in ne_10m_admin_0_countries.geojson
   carries its own (`WIKIDATAID`, `ADM0_A3`).
2. The language of a country is the one its name on the map is in. That
   name is the entry of tools/endonyms.zig, or Natural Earth's English name
   (`NAME_EN`) where the table has none because the two are the same
   ("France"). The languages it is in are those of the country's native
   labels (P1705) equal to it, and the official languages (P37, as
   Wikimedia language codes, P424) whose label equals it: what
   tools/check_endonyms.py grades as "native" and "official". Of a
   property's statements only the best-ranked count.
3. Where the name is in several of them, `LANGUAGE` below says which it
   is, by the table's own rule: of several official languages, the one
   with the most speakers there. Where it is in none, the regions keep
   their English names, but for the countries `LANGUAGE` gives a language
   that Wikidata does not list as official.
4. The region's endonym is its item's label in that language. A language
   variant counts as its language (`zh-hans` as `zh`), as it does for the
   check of the countries: the label is taken under the first of the
   codes the country's own name was found under that the region has one
   under, so Taiwan's regions are written as "臺灣" is and China's as
   "中华人民共和国" is.

A region with no item in Natural Earth, an item that is gone, no label in
its country's language, or a country written in English, gets no row and
keeps its English name. A label equal to the English name gets a row all
the same; the baker leaves that endonym out, as the table leaves out
"France".

The file is tab-separated, one region to a line, in the order of the
items' numbers: the item, the code of the language the label is under,
the label. It is UTF-8 in logical order, normalised to NFC, with the
ZERO WIDTH JOINER and NON-JOINER that some scripts need kept (the items
are read with `wbgetentities`: the Wikidata Query Service drops both).

Every answer of Wikidata's is kept in the cache folder, which should be
outside the project, and is read from there the next time: delete the
folder to ask again. Needs Python 3 and curl (no packages). The queries go
through curl, not urllib: Python on Windows builds its trust store from
every certificate in the system store and fails the handshake when one of
them has expired.
"""

import collections
import hashlib
import json
import re
import subprocess
import sys
import time
import unicodedata
from pathlib import Path

PROJECT = Path(__file__).resolve().parent.parent
COUNTRIES = PROJECT / "data" / "ne" / "ne_10m_admin_0_countries.geojson"
REGIONS = PROJECT / "data" / "ne" / "ne_10m_admin_1_states_provinces.geojson"
TABLE = PROJECT / "tools" / "endonyms.zig"
OUTPUT = PROJECT / "data" / "wikidata" / "region_endonyms.tsv"
ENDPOINT = "https://www.wikidata.org/w/api.php"
# The most that `wbgetentities` gives a client that is not logged in.
ITEMS_PER_REQUEST = 50
SECONDS_BETWEEN_REQUESTS = 1.0
# Names the tool and nothing else. Wikimedia turns away a client that names
# only its HTTP library ("curl", "python-requests") after a few queries.
USER_AGENT = "region-endonym-fetch/1.0"

# The language of a country whose name on the map does not settle it (see
# the top of the file), as a Wikimedia language code. "en" is a country
# written in English: its regions keep their English names.
LANGUAGE = {
    # The name is in several official languages: the one of them with the
    # most speakers there.
    "AFG": "fa",  # Dari, before Pashto
    "BDI": "fr",  # before English
    "BIH": "bs",  # Bosnian, before Serbian and Croatian
    "BLR": "ru",  # Russian, before Belarusian
    "BRN": "ms",  # Malay, before English
    "CAN": "en",  # before French
    "ECU": "es",  # Spanish, before Kichwa
    "FJI": "en",  # before Fiji Hindi
    "KEN": "sw",  # Swahili, before English
    "LSO": "st",  # Sesotho, before English
    "MLT": "mt",  # Maltese, before English
    "RWA": "rw",  # Kinyarwanda, before English, French and Swahili
    "SYC": "en",  # before French
    "TLS": "tet",  # Tetum, before Portuguese
    "TON": "to",  # Tongan, before English
    "TZA": "sw",  # Swahili, before English
    "UGA": "en",  # before Swahili
    "VUT": "bi",  # Bislama, before English and French
    "ZWE": "sn",  # Shona, before English and the others
    # Wikidata lists no official language. The name is the label in the
    # language the country is governed in.
    "PSX": "ar",
    "URY": "es",
}


def nfc(text):
    return unicodedata.normalize("NFC", text)


def base(language):
    return language.split("-")[0]


def read_table():
    """The table's entries as {ADM0_A3: endonym}, with Zig's \\u{...} escapes decoded."""
    entries = re.findall(r'\.country = "(\w{3})", \.name = "((?:[^"\\]|\\.)*)"', TABLE.read_text(encoding="utf8"))
    decode = lambda name: re.sub(r"\\u\{([0-9A-Fa-f]+)\}", lambda m: chr(int(m.group(1), 16)), name)
    return {country: nfc(decode(name)) for country, name in entries}


def read_countries():
    """Natural Earth's countries as {ADM0_A3: (Wikidata item, English name)}."""
    countries = {}
    for feature in json.loads(COUNTRIES.read_text(encoding="utf8"))["features"]:
        properties = feature["properties"]
        item = properties.get("WIKIDATAID") or ""
        if re.fullmatch(r"Q\d+", item):
            countries.setdefault(properties["ADM0_A3"], (item, nfc(properties.get("NAME_EN") or properties["NAME"])))
    return countries


def read_regions():
    """Natural Earth's regions as [(ADM0_A3, Wikidata item or "", English name)]."""
    regions = []
    for feature in json.loads(REGIONS.read_text(encoding="utf8"))["features"]:
        properties = feature["properties"]
        item = properties.get("wikidataid") or ""
        name = properties.get("name_en") or properties.get("name") or ""
        regions.append((properties.get("adm0_a3") or "", item if re.fullmatch(r"Q\d+", item) else "", nfc(name)))
    return regions


def ask(query):
    """Wikidata's answer to one query of its API, as the bytes of a JSON
    document with entities."""
    answer = subprocess.run(
        ["curl", "--silent", "--show-error", "--fail", "--max-time", "300", "--compressed"]
        # Wikidata answers 429 with Retry-After when asked too fast; curl waits that long.
        + ["--retry", "8", "--retry-max-time", "900"]
        + ["--user-agent", USER_AGENT, "--data", query, ENDPOINT],
        check=True,
        capture_output=True,
    ).stdout
    if "entities" not in json.loads(answer):
        raise SystemExit("Wikidata answered without entities: " + answer.decode("utf8", "replace")[:500])
    return answer


def entities(ids, properties, cache):
    """Yields (id asked for, entity) for the Wikidata entities `ids`, each
    with the parts named in `properties`. An item merged into another is
    given under the id it was asked for by; one that is gone has "missing"."""
    for start in range(0, len(ids), ITEMS_PER_REQUEST):
        batch = ids[start : start + ITEMS_PER_REQUEST]
        query = "action=wbgetentities&format=json&props=" + properties + "&ids=" + "%7C".join(batch)
        kept = cache / (hashlib.sha256(query.encode("ascii")).hexdigest()[:24] + ".json")
        if not kept.exists():
            kept.write_bytes(ask(query))
            time.sleep(SECONDS_BETWEEN_REQUESTS)
        found = json.loads(kept.read_bytes())["entities"]
        asked_as = {entity["redirects"]["from"]: entity for entity in found.values() if "redirects" in entity}
        for id in batch:
            yield id, asked_as.get(id) or found.get(id) or {"missing": ""}


def best_values(entity, property_id):
    """The values of the property's best-ranked statements: preferred ones, else normal ones."""
    statements = [s for s in entity.get("claims", {}).get(property_id, []) if "datavalue" in s["mainsnak"]]
    for rank in ("preferred", "normal"):
        values = [s["mainsnak"]["datavalue"]["value"] for s in statements if s["rank"] == rank]
        if values:
            return values
    return []


def labels_of(entity):
    """An entity's labels as {language code: label}."""
    return {code: nfc(label["value"]) for code, label in entity.get("labels", {}).items()}


def country_codes(name, entity, official):
    """The language codes a country's name on the map is found under: those
    of its labels in its official languages (`official`: their codes
    without variants), the language's own code before its variants; or,
    if there is none, those of its native labels."""
    labelled = [code for code, label in labels_of(entity).items() if label == name and base(code) in official]
    if labelled:
        return sorted(labelled, key=lambda code: (code != base(code), code))
    return list(dict.fromkeys(value["language"] for value in best_values(entity, "P1705") if nfc(value["text"]) == name))


def main(cache, out):
    table = read_table()
    countries = read_countries()
    regions = read_regions()
    cache.mkdir(parents=True, exist_ok=True)

    # The countries, and the language codes of their official languages.
    country_entity = dict(entities(sorted({item for item, _ in countries.values()}), "labels%7Cclaims", cache))
    languages_of = {item: [value["id"] for value in best_values(entity, "P37")] for item, entity in country_entity.items()}
    language_items = sorted({id for ids in languages_of.values() for id in ids})
    code_of = {id: best_values(entity, "P424") for id, entity in entities(language_items, "claims", cache)}

    per_country = collections.Counter(country for country, _, _ in regions)

    # Each country's language, and the codes its regions' labels are taken under.
    codes = {}
    nameless = {}
    unsettled = []
    for country, (item, english) in sorted(countries.items()):
        name = table.get(country, english)
        official = {base(code) for id in languages_of[item] for code in code_of[id]}
        found = country_codes(name, country_entity[item], official)
        languages = list(dict.fromkeys(base(code) for code in found))
        if country in LANGUAGE:
            found = [code for code in found if base(code) == LANGUAGE[country]] or [LANGUAGE[country]]
        elif len(languages) == 0:
            nameless[country] = f"\"{name}\" is the label in none of its official languages ({', '.join(sorted(official)) or 'none listed'})"
            continue
        elif len(languages) > 1:
            if per_country[country] >= 2:  # the baker leaves out a country that is all one region
                unsettled.append(f"{country} {english}: \"{name}\" is in {', '.join(languages)}")
            continue
        codes[country] = found

    # The regions' labels.
    region_entity = dict(entities(sorted({item for _, item, _ in regions if item}, key=lambda item: int(item[1:])), "labels", cache))
    rows = {}
    causes = collections.defaultdict(list)
    for country, item, english in regions:
        described = f"{country} {item or '-'} {english}"
        if not item:
            causes["no Wikidata item in Natural Earth"].append(described)
        elif country in nameless:
            causes["its country's name is in none of the country's official languages"].append(f"{described}: {nameless[country]}")
        elif country not in codes:
            causes["its country has no Wikidata item or an unsettled language"].append(described)
        elif base(codes[country][0]) == "en":
            causes["its country is written in English"].append(described)
        elif "missing" in region_entity[item]:
            causes["its Wikidata item is gone"].append(described)
        else:
            labels = labels_of(region_entity[item])
            code = next((code for code in codes[country] if code in labels), None)
            if code is None:
                causes["no label in its country's language"].append(f"{described} [{codes[country][0]}]")
            else:
                rows[item] = (code, labels[code])
                causes["label equal to the English name" if labels[code] == english else "endonym"].append(f"{described}: {labels[code]} [{code}]")

    OUTPUT.parent.mkdir(parents=True, exist_ok=True)
    with open(OUTPUT, "w", encoding="utf8", newline="\n") as file:
        for item in sorted(rows, key=lambda item: int(item[1:])):
            if re.search(r"[\t\n\r]", rows[item][1]):
                raise SystemExit(f"{item} has a label with a tab or a line break")
            file.write(f"{item}\t{rows[item][0]}\t{rows[item][1]}\n")

    print(f"{len(regions)} regions, {len(rows)} rows written to {OUTPUT.relative_to(PROJECT).as_posix()}", file=out)
    for cause, entries in sorted(causes.items(), key=lambda entry: -len(entry[1])):
        print(f"  {len(entries):5} {cause}", file=out)
    if unsettled:
        print("\n== countries whose name is in several official languages: add them to LANGUAGE", file=out)
        for line in unsettled:
            print(line, file=out)
    print("\n== the language of each country, and the codes its regions' labels are taken under", file=out)
    for country, found in sorted(codes.items()):
        if per_country[country] >= 2:
            print(f"{country} {countries[country][1]}: {' '.join(found)}" + ("  (LANGUAGE)" if country in LANGUAGE else ""), file=out)
    for cause, entries in sorted(causes.items(), key=lambda entry: -len(entry[1])):
        print(f"\n== {cause} ({len(entries)})", file=out)
        for entry in entries:
            print(entry, file=out)


if __name__ == "__main__":
    if len(sys.argv) < 2:
        raise SystemExit(__doc__)
    if len(sys.argv) > 2:
        with open(sys.argv[2], "w", encoding="utf8") as report:
            main(Path(sys.argv[1]), report)
    else:
        sys.stdout.reconfigure(encoding="utf8")
        main(Path(sys.argv[1]), sys.stdout)
