"""Checks tools/endonyms.zig against Wikidata.

    python tools/check_endonyms.py [report.txt]

Each country is identified by the `WIKIDATAID` Natural Earth gives it
(joined on `ADM0_A3`). From that item come: native label (P1705), official
languages (P37, as Wikimedia language codes, P424), short name (P1813),
official name (P1448), and every label and alias. Of a property's
statements only the best-ranked count, as with the `wdt:` prefix in SPARQL.
An endonym is then graded, best first:

    native     equals a native label
    official   equals the label in an official language
    alias      equals an alias, short name or official name in an official
               language
    other      equals a label or alias only in languages Wikidata does not
               list as official there
    none       equals nothing on the item

A language variant counts as its language (`zh-hans` as `zh`, `sr-ec` as
`sr`). Comparison is exact after NFC normalisation. An official language
with no Wikimedia language code cannot be matched to a label; the report
names it beside the country.

The items are read with `wbgetentities`, not from the Wikidata Query
Service: the query service returns strings without U+200C and U+200D, so
a Sinhala conjunct or a Persian ZWNJ never compares equal.

The second part of the report lists countries with no entry in the table
whose English name (`NAME_EN`) is neither a native label nor a label in an
official language: candidates for a missing entry.

Reads data/ne/ne_10m_admin_0_countries.geojson and tools/endonyms.zig; run
it from the project's folder. Writes the report as UTF-8 to the given file,
or to standard output.

The queries go through curl, not urllib: Python on Windows builds its trust
store from every certificate in the system store and fails the handshake
when one of them has expired.
"""

import collections
import json
import re
import subprocess
import sys
import unicodedata

ENDPOINT = "https://www.wikidata.org/w/api.php"
COUNTRIES = "data/ne/ne_10m_admin_0_countries.geojson"
TABLE = "tools/endonyms.zig"
ITEMS_PER_REQUEST = 25


def nfc(text):
    return unicodedata.normalize("NFC", text)


def read_table():
    """The table's entries as {ADM0_A3: endonym}, with Zig's \\u{...} escapes decoded."""
    source = open(TABLE, encoding="utf8").read()
    entries = re.findall(r'\.country = "(\w{3})", \.name = "((?:[^"\\]|\\.)*)"', source)
    decode = lambda name: re.sub(r"\\u\{([0-9A-Fa-f]+)\}", lambda m: chr(int(m.group(1), 16)), name)
    return {country: nfc(decode(name)) for country, name in entries}


def read_countries():
    """Natural Earth's countries as {ADM0_A3: (Wikidata id, English name)}."""
    countries = {}
    for feature in json.load(open(COUNTRIES, encoding="utf8"))["features"]:
        properties = feature["properties"]
        wikidata_id = properties.get("WIKIDATAID") or ""
        if re.fullmatch(r"Q\d+", wikidata_id):
            countries.setdefault(properties["ADM0_A3"], (wikidata_id, properties.get("NAME_EN") or properties["NAME"]))
    return countries


def entities(ids, properties):
    """Yields the Wikidata entities `ids`, each with the parts named in `properties`."""
    for start in range(0, len(ids), ITEMS_PER_REQUEST):
        answer = subprocess.run(
            ["curl", "--silent", "--show-error", "--fail", "--max-time", "300", "--compressed", "--get"]
            # Wikidata answers 429 with Retry-After when asked too fast; curl waits that long.
            + ["--retry", "8", "--retry-max-time", "900"]
            + ["--user-agent", "endonym-check/1.0", "--data", "action=wbgetentities&format=json&props=" + properties]
            + ["--data-urlencode", "ids=" + "|".join(ids[start : start + ITEMS_PER_REQUEST]), ENDPOINT],
            check=True,
            capture_output=True,
        )
        yield from json.loads(answer.stdout)["entities"].values()


def best_values(entity, property_id):
    """The values of the property's best-ranked statements: preferred ones, else normal ones."""
    statements = [s for s in entity.get("claims", {}).get(property_id, []) if "datavalue" in s["mainsnak"]]
    for rank in ("preferred", "normal"):
        values = [s["mainsnak"]["datavalue"]["value"] for s in statements if s["rank"] == rank]
        if values:
            return values
    return []


def fetch(items):
    """Everything asked of Wikidata, as {property: {item id: [(value, language)]}}.

    `official_language` holds (language code, English name of the language);
    the code is empty when the language's item has none.
    """
    found = {key: collections.defaultdict(list) for key in ("label", "alias", "native", "short", "official_name", "official_language")}
    monolingual = {"native": "P1705", "short": "P1813", "official_name": "P1448"}
    languages_of = {}
    for entity in entities(items, "labels%7Caliases%7Cclaims"):
        item = entity["id"]
        found["label"][item] = [(nfc(label["value"]), code) for code, label in entity.get("labels", {}).items()]
        found["alias"][item] = [(nfc(alias["value"]), code) for code, aliases in entity.get("aliases", {}).items() for alias in aliases]
        for key, property_id in monolingual.items():
            found[key][item] = [(nfc(value["text"]), value["language"]) for value in best_values(entity, property_id)]
        languages_of[item] = [value["id"] for value in best_values(entity, "P37")]

    language = {}
    for entity in entities(sorted({id for ids in languages_of.values() for id in ids}), "labels%7Cclaims&languages=en"):
        english = entity.get("labels", {}).get("en", {}).get("value", entity["id"])
        language[entity["id"]] = ([code for code in best_values(entity, "P424")] or [""], english)
    for item, ids in languages_of.items():
        found["official_language"][item] = [(code, language[id][1]) for id in ids for code in language[id][0]]
    return found


def base(language):
    return language.split("-")[0]


def official_codes(item, data):
    return {base(code) for code, _ in data["official_language"][item] if code}


def grade(name, item, data):
    """The grade of `name` for `item`, and the languages it was found in."""
    official = official_codes(item, data)
    in_official = lambda language: base(language) in official

    native = [language for value, language in data["native"][item] if value == name]
    if native:
        return "native", native
    labels = [language for value, language in data["label"][item] if value == name]
    if any(map(in_official, labels)):
        return "official", sorted(filter(in_official, labels))
    others = [language for key in ("alias", "short", "official_name") for value, language in data[key][item] if value == name]
    if any(map(in_official, others)):
        return "alias", sorted(set(filter(in_official, others)))
    if labels or others:
        return "other", sorted(set(labels + others))
    return "none", []


def candidates(item, data):
    """What Wikidata offers as the name: native labels, then labels in official languages."""
    official = official_codes(item, data)
    offered = [f"{value} [{language}, native]" for value, language in data["native"][item]]
    offered += [f"{value} [{language}]" for value, language in data["label"][item] if language in official]
    uncoded = sorted({name for code, name in data["official_language"][item] if not code})
    if uncoded:
        offered.append("official, but with no language code: " + ", ".join(uncoded))
    return offered


def main(out):
    table = read_table()
    countries = read_countries()
    data = fetch(sorted({wikidata_id for wikidata_id, _ in countries.values()}))

    graded = collections.defaultdict(list)
    for country, name in table.items():
        if country not in countries:
            graded["no Wikidata id in Natural Earth"].append((country, name, [], []))
            continue
        item = countries[country][0]
        result, languages = grade(name, item, data)
        graded[result].append((country, name, languages, candidates(item, data)))

    print(f"{len(table)} endonyms:", ", ".join(f"{len(entries)} {result}" for result, entries in graded.items()), file=out)
    for result in ("none", "other", "alias", "no Wikidata id in Natural Earth", "official", "native"):
        if not graded[result]:
            continue
        print(f"\n== {result} ({len(graded[result])})", file=out)
        for country, name, languages, offered in graded[result]:
            line = f"{country} {name}  ({' '.join(languages)})"
            if result in ("none", "other", "alias"):
                line += "\n      Wikidata: " + ("; ".join(offered) or "no native label, no official language")
            print(line, file=out)

    print("\n== no entry, and the English name is not a native or official-language label", file=out)
    for country, (item, english) in sorted(countries.items()):
        if country in table:
            continue
        official = official_codes(item, data)
        own = [value for value, _ in data["native"][item]] + [value for value, language in data["label"][item] if language in official]
        if own and nfc(english) not in own:
            print(f"{country} {english}\n      Wikidata: {'; '.join(candidates(item, data))}", file=out)


if __name__ == "__main__":
    if len(sys.argv) > 1:
        with open(sys.argv[1], "w", encoding="utf8") as report:
            main(report)
    else:
        sys.stdout.reconfigure(encoding="utf8")
        main(sys.stdout)
