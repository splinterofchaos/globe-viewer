//! Endonyms: what each country is called in its own language, for the
//! "Endonyms" switch in the Names menu. The baker stores them in the map
//! files beside the English names.
//!
//! These are a map-maker's choices, so they are a table to edit:
//!
//! - The everyday short name is used, not the formal one: "Türkiye", not
//!   "Türkiye Cumhuriyeti".
//! - A country with several languages gets the name in the one most of its
//!   people speak ("Schweiz", "België").
//! - A country is left out when its own name is the English one already
//!   (France, Chile, Kenya, and the countries where English is the language
//!   of government), and then the English name is shown.
//! - Names are typed in the order they are read, whichever way the script
//!   runs, and an editor may show a right-to-left name's line of the table
//!   in a confusing order. The app's shaper (src/shaping.zig) turns them
//!   round, joins Arabic letters and stacks the syllables of the Indian
//!   scripts.
//! - Arabic is written without its vowel marks, as on signs and maps, but
//!   for Oman's, which tells it from Amman.
//!
//! `capitals` is only for a name whose capitals the usual rules get wrong
//! (Turkish has a dotted capital İ).

pub const Endonym = struct {
    /// Natural Earth's code for the country (ADM0_A3), always three letters.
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
    .{ .country = "KOS", .name = "Kosova" },
    .{ .country = "LTU", .name = "Lietuva" },
    .{ .country = "LUX", .name = "Lëtzebuerg" },
    .{ .country = "LVA", .name = "Latvija" },
    .{ .country = "MKD", .name = "Северна Македонија" },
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
    .{ .country = "ARE", .name = "الإمارات" },
    .{ .country = "ARM", .name = "Հայաստան" },
    .{ .country = "AZE", .name = "Azərbaycan" },
    .{ .country = "BGD", .name = "বাংলাদেশ" },
    .{ .country = "BHR", .name = "البحرين" },
    .{ .country = "BTN", .name = "འབྲུག་ཡུལ" },
    .{ .country = "CHN", .name = "中国" },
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
    .{ .country = "LAO", .name = "ລາວ" },
    .{ .country = "LBN", .name = "لبنان" },
    .{ .country = "LKA", .name = "ශ්\u{200D}රී ලංකා" },
    .{ .country = "MAC", .name = "澳門" },
    .{ .country = "MDV", .name = "ދިވެހިރާއްޖެ" },
    .{ .country = "MMR", .name = "မြန်မာ" },
    .{ .country = "MNG", .name = "Монгол Улс" },
    .{ .country = "NPL", .name = "नेपाल" },
    .{ .country = "OMN", .name = "عُمان" },
    .{ .country = "PAK", .name = "پاکستان" },
    .{ .country = "PHL", .name = "Pilipinas" },
    .{ .country = "PRK", .name = "조선" },
    .{ .country = "PSX", .name = "فلسطين" },
    .{ .country = "QAT", .name = "قطر" },
    .{ .country = "SAU", .name = "السعودية" },
    .{ .country = "SYR", .name = "سوريا" },
    .{ .country = "THA", .name = "ไทย" },
    .{ .country = "TJK", .name = "Тоҷикистон" },
    .{ .country = "TKM", .name = "Türkmenistan" },
    .{ .country = "TLS", .name = "Timor-Leste" },
    .{ .country = "TWN", .name = "臺灣" },
    .{ .country = "UZB", .name = "Oʻzbekiston" },
    .{ .country = "VNM", .name = "Việt Nam" },
    .{ .country = "YEM", .name = "اليمن" },

    // Africa
    .{ .country = "BEN", .name = "Bénin" },
    .{ .country = "CAF", .name = "Centrafrique" },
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
    .{ .country = "SOL", .name = "Soomaaliland" },
    .{ .country = "SOM", .name = "Soomaaliya" },
    .{ .country = "STP", .name = "São Tomé e Príncipe" },
    .{ .country = "SWZ", .name = "eSwatini" },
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
