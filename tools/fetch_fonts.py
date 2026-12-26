"""The fonts the app ships with: where each came from, and a check that the
files here are those files.

    python tools/fetch_fonts.py

downloads any font in the list below that is missing from assets/fonts,
checks every one against its SHA-256, and writes assets/fonts/PROVENANCE.md
from what the font files say about themselves (name, version, copyright,
licence) and the list below (source, what it is for).

Each source is a file in a public GitHub repository at one fixed commit, so
the address always gives the same bytes. To add or update a font: add or
change its entry with `sha256` left empty and run this. It prints the hash
of what it downloaded and saves nothing; put the hash in the entry and run
it again.

Needs only Python 3 (no packages).
"""

import hashlib
import struct
import sys
import urllib.request
from dataclasses import dataclass
from pathlib import Path

FONTS_FOLDER = Path(__file__).resolve().parent.parent / "assets" / "fonts"

# The Noto project publishes its built fonts in one repository; the fonts
# for Chinese, Japanese and Korean are Adobe's and Google's and have their own.
NOTO = "https://raw.githubusercontent.com/notofonts/notofonts.github.io/fd17544827d0f0b9bb0c4c062f157bc2b324eea2/fonts/"
NOTO_CJK = "https://raw.githubusercontent.com/notofonts/noto-cjk/523d033d6cb47f4a80c58a35753646f5c3608a78/"  # the tag Sans2.004


@dataclass
class Source:
    # Where the file goes, inside assets/fonts.
    file: str
    url: str
    sha256: str
    retrieved: str
    # The project that makes the font, where its history and issues are.
    project: str
    # What the app uses it for.
    used_for: str


def noto(family, used_for, sha256, folder="scripts/", retrieved="2026-12-26"):
    """A font of the Noto project, in its Medium weight to match the app's Noto Sans."""
    file = f"{family}-Medium.ttf"
    project = {
        "NotoSans": "latin-greek-cyrillic",
        "NotoSerifTibetan": "tibetan",
    }.get(family, family.removeprefix("NotoSans").lower())
    return Source(folder + file, f"{NOTO}{family}/hinted/ttf/{file}", sha256, retrieved, f"https://github.com/notofonts/{project}", used_for)


def noto_cjk(region, used_for, sha256, retrieved="2026-12-26"):
    file = f"NotoSans{region}-Medium.otf"
    return Source("scripts/" + file, f"{NOTO_CJK}Sans/SubsetOTF/{region}/{file}", sha256, retrieved, "https://github.com/notofonts/noto-cjk", used_for)


SOURCES = [
    noto("NotoSans", "The menu, and the names on the map: Latin, Greek and Cyrillic. It was in the app from the start (25 December 2026) and is the same file, byte for byte, as this one.", "635d93d1131d791f2576de90b3bb0f7cdf61929906e8420a61b5f7f8e76420bb", folder=""),
    Source("OFL.txt", "https://raw.githubusercontent.com/notofonts/latin-greek-cyrillic/2c06cdbe75ce8e1666e67d4cde87fc84c8b22ff3/OFL.txt", "cee9892f9f0cc8fe882c9e9537ee6a89621d86ee7ceaf70b02e2b2b1c25c061a", "2026-12-26", "https://github.com/notofonts/latin-greek-cyrillic", "The SIL Open Font License 1.1, as it comes with Noto Sans. Every font here is under this licence; the others differ only in the copyright line at the top, which is given for each font below."),

    # Scripts whose glyphs neither join nor stack.
    noto("NotoSansArmenian", "Armenia.", "d028c91f4ebce32ec708dc9b1697eb7f96ea2c1bb8fe47ff1ffcfde9477fcdea"),
    noto("NotoSansGeorgian", "Georgia.", "92f16c581a8b3315b55275687506a015caee6adc5fe6945168556f68ce163523"),
    noto("NotoSansHebrew", "Israel.", "ae3d724f56101a961f6824c030ff827e3fcad4ec9eb5a902047506f00bf9516b"),
    noto("NotoSansEthiopic", "Ethiopia and Eritrea.", "d5c09c921049aa49066524e68cca4d7a5f5d07c30a0f1f436902910bbb8dd60d"),
    noto("NotoSansThai", "Thailand.", "11bc8f6cf3523241995f07225fcc7d8e25eb55064fbfa39281a5e44dcd59f5f5"),
    noto("NotoSansLao", "Laos.", "0f2d921e4b7e3f0c3751c98d25e846feea5d2a4660c27b17aefb09663f08b6cd"),
    noto_cjk("TC", "Chinese in traditional characters, in Taiwan's forms: Taiwan, Hong Kong and Macau.", "bf206dca0975779bac71cb49a037a364156ca98a0c431b1b7d6b29fb8952ac7e"),
    noto_cjk("SC", "Chinese as written in China (simplified characters).", "7633f5a016d4dd95e685a69633d818aabc4644c4b08e26bd35b1b30c45ed5dda"),
    noto_cjk("KR", "South Korea and North Korea.", "b46988ef13e8bac08f3933af686eaf770972994f9b6d335be0184d60169b5431"),
    Source("scripts/LICENSE-NotoSansCJK.txt", NOTO_CJK + "LICENSE", "6a73f9541c2de74158c0e7cf6b0a58ef774f5a780bf191f2d7ec9cc53efe2bf2", "2026-12-26", "https://github.com/notofonts/noto-cjk", "The licence file that comes with the three fonts above."),

    # Scripts whose glyphs join or stack (see the note on shaping).
    noto("NotoSansArabic", "Arabic script: Algeria, Bahrain, Egypt, Iraq, Jordan, Kuwait, Lebanon, Libya, Mauritania, Morocco, Oman, Palestine, Qatar, Saudi Arabia, Sudan, Syria, Tunisia, the United Arab Emirates, Western Sahara and Yemen; Iran and Afghanistan (Persian, Pashto); Pakistan (Urdu).", "5aaa32f0fe7fdd828342aea06a3c645edb51bcea2620af68b4c385a3b9fb0c42"),
    noto("NotoSansDevanagari", "India (Hindi) and Nepal.", "9e5a7818700cac18ae596543362c59c36dbcd28f0c1efc40dd0690ec638ffb35"),
    noto("NotoSansBengali", "Bangladesh.", "1359cbbe4866a90e19041e8ae2e53051e5b8d66cb76652826637f487e89302e3"),
    noto("NotoSansSinhala", "Sri Lanka.", "b17502c04bdd7c530672ce084d68e4b5eebdde60e52b239806c4cd62667a48e5"),
    noto("NotoSansThaana", "The Maldives.", "2d3978b17041ec2f131a541186c3b7fb6e887f7acf43723d1ccbd07328d9c68b"),
    noto("NotoSerifTibetan", "Bhutan (Dzongkha is written in Tibetan script). Noto has no sans-serif Tibetan.", "e144a22ce21c839820ce359a14d71997014bc1494a4ff388a728d8f053309324"),
    noto("NotoSansKhmer", "Cambodia.", "8546350046c0391088f3d9c94a688befc14e27c1500b1d96fbe55d3e665affbe"),
    noto("NotoSansMyanmar", "Myanmar.", "7d6828dcd79091e31abc4e10750db707f1a19562b57b5f1188163a9872225b68"),

    # Here but not in use: the app cannot yet choose a font by country.
    noto_cjk("JP", "Japan. Not in use yet; see the note on Chinese characters.", "f396a3b57256e4515be9cb41f7aac54766d654890082a9f1b5c2451b5c093d8a"),
]

NOTES = """\
## Notes

- **Nothing here is altered.** Every file is the upstream file, byte for
  byte; the SHA-256 is of the file as downloaded. Run
  `python tools/fetch_fonts.py` to check them again, or to fetch them anew.
- **Licence.** All of these are under the SIL Open Font License 1.1, which
  allows using, bundling and redistributing them with the app, provided the
  copyright notice and the licence travel with them. Each font file carries
  both inside it; this folder also has the licence text (`OFL.txt`,
  `scripts/LICENSE-NotoSansCJK.txt`) and this record. Keep the whole folder
  together when copying the app.
- **Why the Medium weight, "hinted" builds.** To match the Noto Sans the app
  already had, which is the hinted Medium. (Hinting is extra data for small
  sizes on screen; the app does not use it, and the outlines are the same.)
- **Eight fonts need text shaping.** Arabic glyphs join and change shape
  with their neighbours and run right to left; the scripts of India, Sri
  Lanka, the Maldives, Bhutan, Cambodia and Myanmar stack and reorder the
  parts of a syllable. The fonts hold the rules for it, and the app follows
  them with HarfBuzz, the standard text shaper (`src/shaping.zig`; its
  source and where it came from are in `third_party/harfbuzz`).
- **Chinese characters, and why Noto Sans JP waits.** China, Taiwan,
  Hong Kong and Japan draw some of the same characters a little
  differently, and each has its font. The app takes each code point from the
  first font that has it, whatever the country, so every Chinese character
  comes from Noto Sans TC, or from Noto Sans SC where TC lacks it. For
  臺灣 and 中华人民共和国 that gives the right forms (all seven characters
  of the latter have the same outlines in both fonts). Of 日本, the 日 is the same in every one of these fonts and the 本
  is not: Japan's has slightly different strokes, and the map shows
  Taiwan's. (Checked by comparing the outlines in the font files.) 香港 and
  澳門 are in Taiwan's forms as well; Hong Kong has a standard of its own
  and a font for it (Noto Sans HK, in the same repository), which was not
  fetched or compared. Using a font for one country alone needs the app to
  choose fonts by country.
- **Not chosen.** Noto Sans Thai and Noto Sans Lao are the modern "loopless"
  styles; there are also Noto Sans Thai Looped and Noto Sans Lao Looped, in
  the traditional style. Urdu is traditionally set in the sloping Nastaliq
  style (Noto Nastaliq Urdu); Noto Sans Arabic writes it in the plainer
  Naskh style used for Arabic. Sri Lanka's second language, Tamil, would
  need Noto Sans Tamil.
"""


# ---------------------------------------------------------------------------
# Reading what a font file says about itself


def font_tables(data):
    """The tables of an OpenType font: tag -> (offset, length)."""
    count = struct.unpack_from(">H", data, 4)[0]
    tables = {}
    for i in range(count):
        tag, _, start, length = struct.unpack_from(">4sIII", data, 12 + 16 * i)
        tables[tag.decode("latin-1")] = (start, length)
    return tables


def font_names(data):
    """The font's "name" table: id -> text, in English."""
    start, _ = font_tables(data)["name"]
    _, count, strings = struct.unpack_from(">HHH", data, start)
    names = {}
    for i in range(count):
        platform, _, language, name_id, length, offset = struct.unpack_from(">6H", data, start + 6 + 12 * i)
        raw = data[start + strings + offset : start + strings + offset + length]
        # Platform 3 is Windows (UTF-16), language 0x409 is American English.
        if platform == 3 and language == 0x409:
            names[name_id] = raw.decode("utf-16-be")
    return names


COPYRIGHT, FAMILY, STYLE, VERSION, LICENCE, LICENCE_URL, TYPOGRAPHIC_FAMILY, TYPOGRAPHIC_STYLE = 0, 1, 2, 5, 13, 14, 16, 17


# ---------------------------------------------------------------------------


def fetch(source):
    """Returns the file's bytes, from disk if it is here and otherwise from its source."""
    path = FONTS_FOLDER / source.file
    if path.exists():
        return path.read_bytes(), "here"
    request = urllib.request.Request(source.url, headers={"User-Agent": "fetch_fonts.py"})
    with urllib.request.urlopen(request) as response:
        return response.read(), "downloaded"


def describe(source, data):
    lines = [f"### `{source.file}`", ""]
    if source.file.endswith((".ttf", ".otf")):
        names = font_names(data)
        family = names.get(TYPOGRAPHIC_FAMILY) or names[FAMILY]
        style = names.get(TYPOGRAPHIC_STYLE) or names[STYLE]
        licence = names[LICENCE].split(". ")[0].removeprefix("This Font Software is licensed under the ")
        lines += [
            f"- Font: {family} {style}, {names[VERSION]}",
            f"- Used for: {source.used_for}",
            f"- Copyright: {names[COPYRIGHT]}",
            f"- Licence: {licence} ({names[LICENCE_URL]})",
        ]
    else:
        lines += [f"- {source.used_for}"]
    lines += [
        f"- Source: <{source.url}>",
        f"- Project: <{source.project}>",
        f"- Retrieved: {source.retrieved}",
        f"- Size: {len(data):,} bytes",
        f"- SHA-256: `{hashlib.sha256(data).hexdigest()}`",
        "",
    ]
    return lines


def main():
    record = [
        "# Where the fonts came from",
        "",
        "This file is written by `tools/fetch_fonts.py`, which holds the list of",
        "sources and checks every file against its SHA-256. The font name,",
        "version, copyright and licence below are read from each font file itself.",
        "",
        "The fonts in `scripts` are not offered in the menu. They lend their",
        "glyphs to names that the chosen font cannot write (`src/fonts.zig`).",
        "",
        NOTES,
        "## The files",
        "",
    ]
    all_good = True
    for source in SOURCES:
        data, where = fetch(source)
        sha256 = hashlib.sha256(data).hexdigest()
        if sha256 != source.sha256:
            all_good = False
            print(f"WRONG  {source.file}: its SHA-256 is {sha256}, not the one listed ({where})")
            continue
        if where == "downloaded":
            path = FONTS_FOLDER / source.file
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(data)
        print(f"ok     {source.file} ({where})")
        record += describe(source, data)

    if not all_good:
        sys.exit("Some files are not the listed ones; PROVENANCE.md was left as it was.")
    (FONTS_FOLDER / "PROVENANCE.md").write_text("\n".join(record), encoding="utf-8", newline="\n")
    print(f"wrote  {FONTS_FOLDER / 'PROVENANCE.md'}")


if __name__ == "__main__":
    main()
