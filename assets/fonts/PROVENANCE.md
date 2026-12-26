# Where the fonts came from

This file is written by `tools/fetch_fonts.py`, which holds the list of
sources and checks every file against its SHA-256. The font name,
version, copyright and licence below are read from each font file itself.

The fonts in `scripts` are not offered in the menu. They lend their
glyphs to names that the chosen font cannot write (`src/fonts.zig`).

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

## The files

### `NotoSans-Medium.ttf`

- Font: Noto Sans Medium, Version 2.015; ttfautohint (v1.8.4.7-5d5b)
- Used for: The menu, and the names on the map: Latin, Greek and Cyrillic. It was in the app from the start (25 December 2026) and is the same file, byte for byte, as this one.
- Copyright: Copyright 2022 The Noto Project Authors (https://github.com/notofonts/latin-greek-cyrillic)
- Licence: SIL Open Font License, Version 1.1 (https://scripts.sil.org/OFL)
- Source: <https://raw.githubusercontent.com/notofonts/notofonts.github.io/fd17544827d0f0b9bb0c4c062f157bc2b324eea2/fonts/NotoSans/hinted/ttf/NotoSans-Medium.ttf>
- Project: <https://github.com/notofonts/latin-greek-cyrillic>
- Retrieved: 2026-12-26
- Size: 619,976 bytes
- SHA-256: `635d93d1131d791f2576de90b3bb0f7cdf61929906e8420a61b5f7f8e76420bb`

### `OFL.txt`

- The SIL Open Font License 1.1, as it comes with Noto Sans. Every font here is under this licence; the others differ only in the copyright line at the top, which is given for each font below.
- Source: <https://raw.githubusercontent.com/notofonts/latin-greek-cyrillic/2c06cdbe75ce8e1666e67d4cde87fc84c8b22ff3/OFL.txt>
- Project: <https://github.com/notofonts/latin-greek-cyrillic>
- Retrieved: 2026-12-26
- Size: 4,396 bytes
- SHA-256: `cee9892f9f0cc8fe882c9e9537ee6a89621d86ee7ceaf70b02e2b2b1c25c061a`

### `scripts/NotoSansArmenian-Medium.ttf`

- Font: Noto Sans Armenian Medium, Version 2.008; ttfautohint (v1.8.4.7-5d5b)
- Used for: Armenia.
- Copyright: Copyright 2022 The Noto Project Authors (https://github.com/notofonts/armenian)
- Licence: SIL Open Font License, Version 1.1 (https://scripts.sil.org/OFL)
- Source: <https://raw.githubusercontent.com/notofonts/notofonts.github.io/fd17544827d0f0b9bb0c4c062f157bc2b324eea2/fonts/NotoSansArmenian/hinted/ttf/NotoSansArmenian-Medium.ttf>
- Project: <https://github.com/notofonts/armenian>
- Retrieved: 2026-12-26
- Size: 30,700 bytes
- SHA-256: `d028c91f4ebce32ec708dc9b1697eb7f96ea2c1bb8fe47ff1ffcfde9477fcdea`

### `scripts/NotoSansGeorgian-Medium.ttf`

- Font: Noto Sans Georgian Medium, Version 2.005; ttfautohint (v1.8.4.7-5d5b)
- Used for: Georgia.
- Copyright: Copyright 2022 The Noto Project Authors (https://github.com/notofonts/georgian)
- Licence: SIL Open Font License, Version 1.1 (https://scripts.sil.org/OFL)
- Source: <https://raw.githubusercontent.com/notofonts/notofonts.github.io/fd17544827d0f0b9bb0c4c062f157bc2b324eea2/fonts/NotoSansGeorgian/hinted/ttf/NotoSansGeorgian-Medium.ttf>
- Project: <https://github.com/notofonts/georgian>
- Retrieved: 2026-12-26
- Size: 53,640 bytes
- SHA-256: `92f16c581a8b3315b55275687506a015caee6adc5fe6945168556f68ce163523`

### `scripts/NotoSansHebrew-Medium.ttf`

- Font: Noto Sans Hebrew Medium, Version 3.001; ttfautohint (v1.8.4.7-5d5b)
- Used for: Israel.
- Copyright: Copyright 2024 The Noto Project Authors (https://github.com/notofonts/hebrew)
- Licence: SIL Open Font License, Version 1.1 (http://scripts.sil.org/OFL)
- Source: <https://raw.githubusercontent.com/notofonts/notofonts.github.io/fd17544827d0f0b9bb0c4c062f157bc2b324eea2/fonts/NotoSansHebrew/hinted/ttf/NotoSansHebrew-Medium.ttf>
- Project: <https://github.com/notofonts/hebrew>
- Retrieved: 2026-12-26
- Size: 26,920 bytes
- SHA-256: `ae3d724f56101a961f6824c030ff827e3fcad4ec9eb5a902047506f00bf9516b`

### `scripts/NotoSansEthiopic-Medium.ttf`

- Font: Noto Sans Ethiopic Medium, Version 2.102; ttfautohint (v1.8.4.7-5d5b)
- Used for: Ethiopia and Eritrea.
- Copyright: Copyright 2022 The Noto Project Authors (https://github.com/notofonts/ethiopic)
- Licence: SIL Open Font License, Version 1.1 (https://scripts.sil.org/OFL)
- Source: <https://raw.githubusercontent.com/notofonts/notofonts.github.io/fd17544827d0f0b9bb0c4c062f157bc2b324eea2/fonts/NotoSansEthiopic/hinted/ttf/NotoSansEthiopic-Medium.ttf>
- Project: <https://github.com/notofonts/ethiopic>
- Retrieved: 2026-12-26
- Size: 379,976 bytes
- SHA-256: `d5c09c921049aa49066524e68cca4d7a5f5d07c30a0f1f436902910bbb8dd60d`

### `scripts/NotoSansThai-Medium.ttf`

- Font: Noto Sans Thai Medium, Version 2.002; ttfautohint (v1.8.4.7-5d5b)
- Used for: Thailand.
- Copyright: Copyright 2022 The Noto Project Authors (https://github.com/notofonts/thai)
- Licence: SIL Open Font License, Version 1.1 (https://scripts.sil.org/OFL)
- Source: <https://raw.githubusercontent.com/notofonts/notofonts.github.io/fd17544827d0f0b9bb0c4c062f157bc2b324eea2/fonts/NotoSansThai/hinted/ttf/NotoSansThai-Medium.ttf>
- Project: <https://github.com/notofonts/thai>
- Retrieved: 2026-12-26
- Size: 38,296 bytes
- SHA-256: `11bc8f6cf3523241995f07225fcc7d8e25eb55064fbfa39281a5e44dcd59f5f5`

### `scripts/NotoSansLao-Medium.ttf`

- Font: Noto Sans Lao Medium, Version 2.003; ttfautohint (v1.8.4.7-5d5b)
- Used for: Laos.
- Copyright: Copyright 2022 The Noto Project Authors (https://github.com/notofonts/lao)
- Licence: SIL Open Font License, Version 1.1 (https://scripts.sil.org/OFL)
- Source: <https://raw.githubusercontent.com/notofonts/notofonts.github.io/fd17544827d0f0b9bb0c4c062f157bc2b324eea2/fonts/NotoSansLao/hinted/ttf/NotoSansLao-Medium.ttf>
- Project: <https://github.com/notofonts/lao>
- Retrieved: 2026-12-26
- Size: 36,116 bytes
- SHA-256: `0f2d921e4b7e3f0c3751c98d25e846feea5d2a4660c27b17aefb09663f08b6cd`

### `scripts/NotoSansTC-Medium.otf`

- Font: Noto Sans TC Medium, Version 2.004;hotconv 1.0.118;makeotfexe 2.5.65603
- Used for: Chinese in traditional characters, in Taiwan's forms: Taiwan, Hong Kong and Macau.
- Copyright: © 2014-2021 Adobe (http://www.adobe.com/).
- Licence: SIL Open Font License, Version 1.1 (http://scripts.sil.org/OFL)
- Source: <https://raw.githubusercontent.com/notofonts/noto-cjk/523d033d6cb47f4a80c58a35753646f5c3608a78/Sans/SubsetOTF/TC/NotoSansTC-Medium.otf>
- Project: <https://github.com/notofonts/noto-cjk>
- Retrieved: 2026-12-26
- Size: 5,695,744 bytes
- SHA-256: `bf206dca0975779bac71cb49a037a364156ca98a0c431b1b7d6b29fb8952ac7e`

### `scripts/NotoSansSC-Medium.otf`

- Font: Noto Sans SC Medium, Version 2.004;hotconv 1.0.118;makeotfexe 2.5.65603
- Used for: Chinese as written in China (simplified characters).
- Copyright: © 2014-2021 Adobe (http://www.adobe.com/).
- Licence: SIL Open Font License, Version 1.1 (http://scripts.sil.org/OFL)
- Source: <https://raw.githubusercontent.com/notofonts/noto-cjk/523d033d6cb47f4a80c58a35753646f5c3608a78/Sans/SubsetOTF/SC/NotoSansSC-Medium.otf>
- Project: <https://github.com/notofonts/noto-cjk>
- Retrieved: 2026-12-26
- Size: 8,345,436 bytes
- SHA-256: `7633f5a016d4dd95e685a69633d818aabc4644c4b08e26bd35b1b30c45ed5dda`

### `scripts/NotoSansKR-Medium.otf`

- Font: Noto Sans KR Medium, Version 2.004;hotconv 1.0.118;makeotfexe 2.5.65603
- Used for: South Korea and North Korea.
- Copyright: © 2014-2021 Adobe (http://www.adobe.com/).
- Licence: SIL Open Font License, Version 1.1 (http://scripts.sil.org/OFL)
- Source: <https://raw.githubusercontent.com/notofonts/noto-cjk/523d033d6cb47f4a80c58a35753646f5c3608a78/Sans/SubsetOTF/KR/NotoSansKR-Medium.otf>
- Project: <https://github.com/notofonts/noto-cjk>
- Retrieved: 2026-12-26
- Size: 4,669,816 bytes
- SHA-256: `b46988ef13e8bac08f3933af686eaf770972994f9b6d335be0184d60169b5431`

### `scripts/LICENSE-NotoSansCJK.txt`

- The licence file that comes with the three fonts above.
- Source: <https://raw.githubusercontent.com/notofonts/noto-cjk/523d033d6cb47f4a80c58a35753646f5c3608a78/LICENSE>
- Project: <https://github.com/notofonts/noto-cjk>
- Retrieved: 2026-12-26
- Size: 4,301 bytes
- SHA-256: `6a73f9541c2de74158c0e7cf6b0a58ef774f5a780bf191f2d7ec9cc53efe2bf2`

### `scripts/NotoSansArabic-Medium.ttf`

- Font: Noto Sans Arabic Medium, Version 2.013; ttfautohint (v1.8.4.16-eb64)
- Used for: Arabic script: Algeria, Bahrain, Egypt, Iraq, Jordan, Kuwait, Lebanon, Libya, Mauritania, Morocco, Oman, Palestine, Qatar, Saudi Arabia, Sudan, Syria, Tunisia, the United Arab Emirates, Western Sahara and Yemen; Iran and Afghanistan (Persian, Pashto); Pakistan (Urdu).
- Copyright: Copyright 2022 The Noto Project Authors (https://github.com/notofonts/arabic)
- Licence: SIL Open Font License, Version 1.1 (https://openfontlicense.org)
- Source: <https://raw.githubusercontent.com/notofonts/notofonts.github.io/fd17544827d0f0b9bb0c4c062f157bc2b324eea2/fonts/NotoSansArabic/hinted/ttf/NotoSansArabic-Medium.ttf>
- Project: <https://github.com/notofonts/arabic>
- Retrieved: 2026-12-26
- Size: 256,492 bytes
- SHA-256: `5aaa32f0fe7fdd828342aea06a3c645edb51bcea2620af68b4c385a3b9fb0c42`

### `scripts/NotoSansDevanagari-Medium.ttf`

- Font: Noto Sans Devanagari Medium, Version 2.007; ttfautohint (v1.8.4.16-eb64)
- Used for: India (Hindi) and Nepal.
- Copyright: Copyright 2022 The Noto Project Authors (https://github.com/notofonts/devanagari)
- Licence: SIL Open Font License, Version 1.1 (https://scripts.sil.org/OFL)
- Source: <https://raw.githubusercontent.com/notofonts/notofonts.github.io/fd17544827d0f0b9bb0c4c062f157bc2b324eea2/fonts/NotoSansDevanagari/hinted/ttf/NotoSansDevanagari-Medium.ttf>
- Project: <https://github.com/notofonts/devanagari>
- Retrieved: 2026-12-26
- Size: 243,716 bytes
- SHA-256: `9e5a7818700cac18ae596543362c59c36dbcd28f0c1efc40dd0690ec638ffb35`

### `scripts/NotoSansBengali-Medium.ttf`

- Font: Noto Sans Bengali Medium, Version 3.011; ttfautohint (v1.8.4.16-eb64)
- Used for: Bangladesh.
- Copyright: Copyright 2025 The Noto Project Authors (https://github.com/notofonts/bengali)
- Licence: SIL Open Font License, Version 1.1 (https://openfontlicense.org/)
- Source: <https://raw.githubusercontent.com/notofonts/notofonts.github.io/fd17544827d0f0b9bb0c4c062f157bc2b324eea2/fonts/NotoSansBengali/hinted/ttf/NotoSansBengali-Medium.ttf>
- Project: <https://github.com/notofonts/bengali>
- Retrieved: 2026-12-26
- Size: 148,524 bytes
- SHA-256: `1359cbbe4866a90e19041e8ae2e53051e5b8d66cb76652826637f487e89302e3`

### `scripts/NotoSansSinhala-Medium.ttf`

- Font: Noto Sans Sinhala Medium, Version 3.000; ttfautohint (v1.8.4.16-eb64)
- Used for: Sri Lanka.
- Copyright: Copyright 2022 The Noto Project Authors (https://github.com/notofonts/sinhala)
- Licence: SIL Open Font License, Version 1.1 (https://scripts.sil.org/OFL)
- Source: <https://raw.githubusercontent.com/notofonts/notofonts.github.io/fd17544827d0f0b9bb0c4c062f157bc2b324eea2/fonts/NotoSansSinhala/hinted/ttf/NotoSansSinhala-Medium.ttf>
- Project: <https://github.com/notofonts/sinhala>
- Retrieved: 2026-12-26
- Size: 162,428 bytes
- SHA-256: `b17502c04bdd7c530672ce084d68e4b5eebdde60e52b239806c4cd62667a48e5`

### `scripts/NotoSansThaana-Medium.ttf`

- Font: Noto Sans Thaana Medium, Version 3.001; ttfautohint (v1.8.4.7-5d5b)
- Used for: The Maldives.
- Copyright: Copyright 2022 The Noto Project Authors (https://github.com/notofonts/thaana)
- Licence: SIL Open Font License, Version 1.1 (https://scripts.sil.org/OFL)
- Source: <https://raw.githubusercontent.com/notofonts/notofonts.github.io/fd17544827d0f0b9bb0c4c062f157bc2b324eea2/fonts/NotoSansThaana/hinted/ttf/NotoSansThaana-Medium.ttf>
- Project: <https://github.com/notofonts/thaana>
- Retrieved: 2026-12-26
- Size: 27,344 bytes
- SHA-256: `2d3978b17041ec2f131a541186c3b7fb6e887f7acf43723d1ccbd07328d9c68b`

### `scripts/NotoSerifTibetan-Medium.ttf`

- Font: Noto Serif Tibetan Medium, Version 2.103
- Used for: Bhutan (Dzongkha is written in Tibetan script). Noto has no sans-serif Tibetan.
- Copyright: Copyright 2022 The Noto Project Authors (https://github.com/notofonts/tibetan)
- Licence: SIL Open Font License, Version 1.1 (https://scripts.sil.org/OFL)
- Source: <https://raw.githubusercontent.com/notofonts/notofonts.github.io/fd17544827d0f0b9bb0c4c062f157bc2b324eea2/fonts/NotoSerifTibetan/hinted/ttf/NotoSerifTibetan-Medium.ttf>
- Project: <https://github.com/notofonts/tibetan>
- Retrieved: 2026-12-26
- Size: 608,512 bytes
- SHA-256: `e144a22ce21c839820ce359a14d71997014bc1494a4ff388a728d8f053309324`

### `scripts/NotoSansKhmer-Medium.ttf`

- Font: Noto Sans Khmer Medium, Version 2.004; ttfautohint (v1.8.4.7-5d5b)
- Used for: Cambodia.
- Copyright: Copyright 2022 The Noto Project Authors (https://github.com/notofonts/khmer)
- Licence: SIL Open Font License, Version 1.1 (https://scripts.sil.org/OFL)
- Source: <https://raw.githubusercontent.com/notofonts/notofonts.github.io/fd17544827d0f0b9bb0c4c062f157bc2b324eea2/fonts/NotoSansKhmer/hinted/ttf/NotoSansKhmer-Medium.ttf>
- Project: <https://github.com/notofonts/khmer>
- Retrieved: 2026-12-26
- Size: 114,172 bytes
- SHA-256: `8546350046c0391088f3d9c94a688befc14e27c1500b1d96fbe55d3e665affbe`

### `scripts/NotoSansMyanmar-Medium.ttf`

- Font: Noto Sans Myanmar Medium, Version 2.107; ttfautohint (v1.8.4.7-5d5b)
- Used for: Myanmar.
- Copyright: Copyright 2022 The Noto Project Authors (https://github.com/notofonts/myanmar)
- Licence: SIL Open Font License, Version 1.1 (https://scripts.sil.org/OFL)
- Source: <https://raw.githubusercontent.com/notofonts/notofonts.github.io/fd17544827d0f0b9bb0c4c062f157bc2b324eea2/fonts/NotoSansMyanmar/hinted/ttf/NotoSansMyanmar-Medium.ttf>
- Project: <https://github.com/notofonts/myanmar>
- Retrieved: 2026-12-26
- Size: 197,360 bytes
- SHA-256: `7d6828dcd79091e31abc4e10750db707f1a19562b57b5f1188163a9872225b68`

### `scripts/NotoSansJP-Medium.otf`

- Font: Noto Sans JP Medium, Version 2.004;hotconv 1.0.118;makeotfexe 2.5.65603
- Used for: Japan. Not in use yet; see the note on Chinese characters.
- Copyright: © 2014-2021 Adobe (http://www.adobe.com/).
- Licence: SIL Open Font License, Version 1.1 (http://scripts.sil.org/OFL)
- Source: <https://raw.githubusercontent.com/notofonts/noto-cjk/523d033d6cb47f4a80c58a35753646f5c3608a78/Sans/SubsetOTF/JP/NotoSansJP-Medium.otf>
- Project: <https://github.com/notofonts/noto-cjk>
- Retrieved: 2026-12-26
- Size: 4,549,132 bytes
- SHA-256: `f396a3b57256e4515be9cb41f7aac54766d654890082a9f1b5c2451b5c093d8a`
