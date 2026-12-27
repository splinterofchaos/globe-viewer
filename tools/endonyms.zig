//! Endonyms: each country's name in an official language of its own,
//! keyed by Natural Earth's ADM0_A3. `zig build bake` stores them in the
//! world files beside the English names; the "Display name" setting of the
//! menu's Map group shows them.
//!
//! Wikidata is the authority: the app does not arbitrate what a country is
//! called in its own language. An entry is Wikidata's name for the country
//! in the language chosen below.
//!
//! Rules for an entry:
//!
//! - Form: Wikidata's label in that language, verbatim. That is the common
//!   name for most countries ("Türkiye") and the full one for some
//!   ("中华人民共和国"); the table neither shortens nor vocalises it.
//! - Language: an official language of the country, not the most widely
//!   spoken one ("Sénégal", not Wolof "Senegaal"). Among several official
//!   languages, the one with the most speakers there ("Schweiz", "België").
//! - No entry where that name equals the English one (France, Chile, Kenya,
//!   and the countries governed in English). The English name is shown.
//! - Encoding: UTF-8 in logical order. An editor's bidi layout may display
//!   the line of a right-to-left entry reordered; the bytes are not. Joining
//!   forms, reordering and conjuncts are the shaper's work (src/shaping.zig).
//!   A ZERO WIDTH JOINER that a conjunct needs (Sinhala rakaransaya) is
//!   written as an escape, to be visible.
//!
//! Verification: `python tools/check_endonyms.py` compares every entry with
//! the Wikidata item that Natural Earth's WIKIDATAID gives for the country.
//! An entry is attested if, after NFC normalisation, it equals the item's
//! native label (P1705) or its label in an official language (P37). A match
//! only on an alias, short name (P1813) or official name (P1448), or no
//! match, is a finding to fix.
//!
//! `capitals` overrides the default uppercase mapping where that is wrong
//! for the language (Turkish i maps to İ, not I).

pub const Endonym = struct {
    /// Natural Earth's code for the country (ADM0_A3), always three ASCII bytes.
    country: *const [3]u8,
    name: []const u8,
    capitals: []const u8 = "",
};

pub const table = [_]Endonym{
    // Europe
    .{ .country = "ALB", .name = "Shqipëria" },
    .{ .country = "AUT", .name = "Österreich" },
    .{ .country = "BEL", .name = "België" },
    .{ .country = "BGR", .name = "България" },
    .{ .country = "BIH", .name = "Bosna i Hercegovina" },
    .{ .country = "BLR", .name = "Беларусь" },
    .{ .country = "CHE", .name = "Schweiz" },
    .{ .country = "CYN", .name = "Kuzey Kıbrıs" },
    .{ .country = "CYP", .name = "Κύπρος" },
    .{ .country = "CZE", .name = "Česko" },
    .{ .country = "DEU", .name = "Deutschland" },
    .{ .country = "DNK", .name = "Danmark" },
    .{ .country = "ESP", .name = "España" },
    .{ .country = "EST", .name = "Eesti" },
    .{ .country = "FIN", .name = "Suomi" },
    .{ .country = "FRO", .name = "Føroyar" },
    .{ .country = "GRC", .name = "Ελλάδα" },
    .{ .country = "GRL", .name = "Kalaallit Nunaat" },
    .{ .country = "HRV", .name = "Hrvatska" },
    .{ .country = "HUN", .name = "Magyarország" },
    .{ .country = "IRL", .name = "Éire" },
    .{ .country = "ISL", .name = "Ísland" },
    .{ .country = "ITA", .name = "Italia" },
    .{ .country = "KOS", .name = "Kosovë" },
    .{ .country = "LTU", .name = "Lietuva" },
    .{ .country = "LUX", .name = "Lëtzebuerg" },
    .{ .country = "LVA", .name = "Latvija" },
    .{ .country = "MKD", .name = "Македонија" },
    .{ .country = "MNE", .name = "Crna Gora" },
    .{ .country = "NLD", .name = "Nederland" },
    .{ .country = "NOR", .name = "Norge" },
    .{ .country = "POL", .name = "Polska" },
    .{ .country = "ROU", .name = "România" },
    .{ .country = "RUS", .name = "Россия" },
    .{ .country = "SRB", .name = "Србија" },
    .{ .country = "SVK", .name = "Slovensko" },
    .{ .country = "SVN", .name = "Slovenija" },
    .{ .country = "SWE", .name = "Sverige" },
    .{ .country = "TUR", .name = "Türkiye", .capitals = "TÜRKİYE" },
    .{ .country = "UKR", .name = "Україна" },
    .{ .country = "VAT", .name = "Città del Vaticano" },

    // Asia
    .{ .country = "AFG", .name = "افغانستان" },
    .{ .country = "ARE", .name = "الإمارات العربية المتحدة" },
    .{ .country = "ARM", .name = "Հայաստան" },
    .{ .country = "AZE", .name = "Azərbaycan" },
    .{ .country = "BGD", .name = "বাংলাদেশ" },
    .{ .country = "BHR", .name = "البحرين" },
    .{ .country = "BTN", .name = "འབྲུག་ཡུལ་" },
    .{ .country = "CHN", .name = "中华人民共和国" },
    .{ .country = "GEO", .name = "საქართველო" },
    .{ .country = "HKG", .name = "香港" },
    .{ .country = "IND", .name = "भारत" },
    .{ .country = "IRN", .name = "ایران" },
    .{ .country = "IRQ", .name = "العراق" },
    .{ .country = "ISR", .name = "ישראל" },
    .{ .country = "JOR", .name = "الأردن" },
    .{ .country = "JPN", .name = "日本" },
    .{ .country = "KAZ", .name = "Қазақстан" },
    .{ .country = "KGZ", .name = "Кыргызстан" },
    .{ .country = "KHM", .name = "កម្ពុជា" },
    .{ .country = "KOR", .name = "대한민국" },
    .{ .country = "KWT", .name = "الكويت" },
    .{ .country = "LAO", .name = "ປະເທດລາວ" },
    .{ .country = "LBN", .name = "لبنان" },
    .{ .country = "LKA", .name = "ශ්\u{200D}රී ලංකාව" },
    .{ .country = "MAC", .name = "澳門" },
    .{ .country = "MDV", .name = "ދިވެހިރާއްޖެ" },
    .{ .country = "MMR", .name = "မြန်မာ" },
    .{ .country = "MNG", .name = "Монгол Улс" },
    .{ .country = "NPL", .name = "नेपाल" },
    .{ .country = "OMN", .name = "سلطنة عمان" },
    .{ .country = "PAK", .name = "پاکستان" },
    .{ .country = "PHL", .name = "Pilipinas" },
    .{ .country = "PRK", .name = "조선민주주의인민공화국" },
    .{ .country = "PSX", .name = "فلسطين" },
    .{ .country = "QAT", .name = "قطر" },
    .{ .country = "SAU", .name = "السعودية" },
    .{ .country = "SYR", .name = "سوريا" },
    .{ .country = "THA", .name = "ประเทศไทย" },
    .{ .country = "TJK", .name = "Тоҷикистон" },
    .{ .country = "TKM", .name = "Türkmenistan" },
    .{ .country = "TLS", .name = "Timor-Leste" },
    .{ .country = "TWN", .name = "臺灣" },
    .{ .country = "UZB", .name = "Oʻzbekiston" },
    .{ .country = "VNM", .name = "Việt Nam" },
    .{ .country = "YEM", .name = "اليمن" },

    // Africa
    .{ .country = "BEN", .name = "Bénin" },
    .{ .country = "CAF", .name = "Ködörösêse tî Bêafrîka" },
    .{ .country = "CIV", .name = "Côte d'Ivoire" },
    .{ .country = "CMR", .name = "Cameroun" },
    .{ .country = "COD", .name = "République démocratique du Congo" },
    .{ .country = "COG", .name = "République du Congo" },
    .{ .country = "COM", .name = "Komori" },
    .{ .country = "CPV", .name = "Cabo Verde" },
    .{ .country = "DZA", .name = "الجزائر" },
    .{ .country = "EGY", .name = "مصر" },
    .{ .country = "ERI", .name = "ኤርትራ" },
    .{ .country = "ETH", .name = "ኢትዮጵያ" },
    .{ .country = "GIN", .name = "Guinée" },
    .{ .country = "GNB", .name = "Guiné-Bissau" },
    .{ .country = "GNQ", .name = "Guinea Ecuatorial" },
    .{ .country = "LBY", .name = "ليبيا" },
    .{ .country = "MAR", .name = "المغرب" },
    .{ .country = "MDG", .name = "Madagasikara" },
    .{ .country = "MOZ", .name = "Moçambique" },
    .{ .country = "MRT", .name = "موريتانيا" },
    .{ .country = "SAH", .name = "الصحراء الغربية" },
    .{ .country = "SDN", .name = "السودان" },
    .{ .country = "SEN", .name = "Sénégal" },
    .{ .country = "SOM", .name = "Soomaaliya" },
    .{ .country = "STP", .name = "São Tomé e Príncipe" },
    .{ .country = "SWZ", .name = "Umbuso weSwatini" },
    .{ .country = "TCD", .name = "Tchad" },
    .{ .country = "TUN", .name = "تونس" },

    // The Americas
    .{ .country = "BLM", .name = "Saint-Barthélemy" },
    .{ .country = "BRA", .name = "Brasil" },
    .{ .country = "DOM", .name = "República Dominicana" },
    .{ .country = "HTI", .name = "Ayiti" },
    .{ .country = "MAF", .name = "Saint-Martin" },
    .{ .country = "MEX", .name = "México" },
    .{ .country = "PAN", .name = "Panamá" },
    .{ .country = "PER", .name = "Perú" },
    .{ .country = "SPM", .name = "Saint-Pierre-et-Miquelon" },

    // Oceania and the southern seas
    .{ .country = "ATF", .name = "Terres australes et antarctiques françaises" },
    .{ .country = "NCL", .name = "Nouvelle-Calédonie" },
    .{ .country = "PLW", .name = "Belau" },
    .{ .country = "PYF", .name = "Polynésie française" },
    .{ .country = "WLF", .name = "Wallis-et-Futuna" },
    .{ .country = "WSM", .name = "Sāmoa" },
};

pub fn of(country: []const u8) ?Endonym {
    const std = @import("std");
    for (table) |endonym| {
        if (std.mem.eql(u8, endonym.country, country)) return endonym;
    }
    return null;
}
