"""What the tools that read Wikidata share: the table of the countries'
endonyms, Natural Earth's countries with their Wikidata items, and the
reading of an item's statements.

A tool brings it in from its own folder, which Python run with -I does not
search by itself:

    sys.path.insert(0, str(Path(__file__).resolve().parent))
    from wikidata_items import ...
"""

import json
import re
import unicodedata
from pathlib import Path

PROJECT = Path(__file__).resolve().parent.parent
COUNTRIES = PROJECT / "static_assets" / "ne" / "ne_10m_admin_0_countries.geojson"
TABLE = PROJECT / "tools" / "endonyms.zig"


def nfc(text):
    return unicodedata.normalize("NFC", text)


def base(language):
    """A language variant's language: `zh` of `zh-hans`."""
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


def best_values(entity, property_id):
    """The values of the property's best-ranked statements: preferred ones, else normal ones."""
    statements = [s for s in entity.get("claims", {}).get(property_id, []) if "datavalue" in s["mainsnak"]]
    for rank in ("preferred", "normal"):
        values = [s["mainsnak"]["datavalue"]["value"] for s in statements if s["rank"] == rank]
        if values:
            return values
    return []
