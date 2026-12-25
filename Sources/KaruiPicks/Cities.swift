import Foundation

extension CalendarFeed {
    /// A city whose events can be chosen from: each has a calendar of Luma's to subscribe
    /// to. The list is Luma's own (luma.com/discover), checked 2026-12-25; how much is on
    /// varies, from 40 events a month in London to none in some.
    public struct City: Identifiable, Hashable, Sendable {
        public enum Region: CaseIterable, Sendable { case asiaPacific, europe, northAmerica, southAmerica, africa }

        /// Luma's name for its page, kept in Settings: "nyc".
        public let id: String
        /// In English. The app has the other languages.
        public let name: String
        public let region: Region
        public let timeZoneID: String
        private let place: String

        private init(_ id: String, _ name: String, _ region: Region, _ timeZoneID: String, _ place: String) {
            self.id = id
            self.name = name
            self.region = region
            self.timeZoneID = timeZoneID
            self.place = place
        }

        public init?(id: String) {
            guard let city = Self.all.first(where: { $0.id == id }) else { return nil }
            self = city
        }

        /// The one a device in this time zone starts with: the city the zone is named for.
        /// A zone named for a city that isn't here says too little to guess.
        public static func near(_ timeZone: TimeZone) -> City? {
            guard let zoneCity = canonical(timeZone.identifier).split(separator: "/").last?.replacingOccurrences(of: "_", with: " ") else { return nil }
            return sharing(timeZone).first { $0.name.folding(options: .diacriticInsensitive, locale: nil).hasPrefix(zoneCity) }
        }

        /// Every city in this time zone, for the top of the list.
        public static func sharing(_ timeZone: TimeZone) -> [City] {
            let zone = canonical(timeZone.identifier)
            return all.filter { $0.timeZoneID == zone }
        }

        /// iOS still uses some zones' older names.
        private static func canonical(_ identifier: String) -> String {
            ["Asia/Calcutta": "Asia/Kolkata", "Asia/Saigon": "Asia/Ho_Chi_Minh",
             "America/Buenos_Aires": "America/Argentina/Buenos_Aires"][identifier] ?? identifier
        }

        public var timeZone: TimeZone? { TimeZone(identifier: timeZoneID) }

        /// Luma's calendar for the city, then groups worth adding.
        public var calendars: [String] {
            ["https://api2.luma.com/ics/get?entity=discover&id=discplace-\(place)"] + (Self.groups[id] ?? [])
        }

        /// Whether it has groups beyond Luma's own calendar.
        public var hasGroups: Bool { Self.groups[id] != nil }

        /// Groups that run tech events in English, or in both languages (checked
        /// 2026-12-25). Meetup has no feed for a city, only for each group.
        private static let groups: [String: [String]] = [
            "tokyo": [
                "cal-H6qTsxbF3YBEDle", // Tokyo AI
                "cal-OHzZ7aECQoxxYEG", // Tokyo Tech Talks
                "cal-fYChsfQxK4eH6Zp", // Vibe Coders Tokyo
                "cal-y9wIMoS7BSFwZ7F", // Tokyo Tech Leads Circle
                "cal-nLiUNyBFDyab8y7", // Tokyo Connect
                "cal-wUAq0WyDzflBqEi", // GDG Shibuya
                "cal-0kEB7llt5ZB6AsN", // Data Minds
                "cal-Gmz6cD8kMzd4Cxv", // Tokyo Tech Meetup x Career Event
            ].map { "https://api2.luma.com/ics/get?entity=calendar&id=\($0)" }
            + ["guidable", "devjapan", "producttank-tokyo", "health-and-medical-tech-meetup", "tokyo-tech-meetup-group",
               "tokyopython", "tokyo-startup-engineering", "Machine-Learning-Tokyo", "golang-tokyo", "Tokyo-Rust-Meetup",
               "a11ytokyo", "japan-test-community", "tokyo-design-career",
            ].map { "https://www.meetup.com/\($0)/events/ical/" },
        ]

        public static let all: [City] = [
            City("auckland", "Auckland", .asiaPacific, "Pacific/Auckland", "NvBaYaVTkHmsPVy"),
            City("bangkok", "Bangkok", .asiaPacific, "Asia/Bangkok", "1bk5q2gBJbv7Ngw"),
            City("bengaluru", "Bengaluru", .asiaPacific, "Asia/Kolkata", "G0tGUVYwl7T17Sb"),
            City("brisbane", "Brisbane", .asiaPacific, "Australia/Brisbane", "SQBjjDiskwFZwtG"),
            City("dubai", "Dubai", .asiaPacific, "Asia/Dubai", "d3kg1aLIJ5ROF6S"),
            City("ho-chi-minh-city", "Ho Chi Minh City", .asiaPacific, "Asia/Ho_Chi_Minh", "3ixpMOGpQaA4dWG"),
            City("hongkong", "Hong Kong", .asiaPacific, "Asia/Hong_Kong", "z9B5Guglh2WINA1"),
            City("honolulu", "Honolulu", .asiaPacific, "Pacific/Honolulu", "Ce0yAAavKebPHcB"),
            City("jakarta", "Jakarta", .asiaPacific, "Asia/Jakarta", "D0vMN5ttALav9XP"),
            City("kuala-lumpur", "Kuala Lumpur", .asiaPacific, "Asia/Kuala_Lumpur", "O15L1VZiYe0GYGm"),
            City("manila", "Manila", .asiaPacific, "Asia/Manila", "XeAvnK62YmCW54R"),
            City("melbourne", "Melbourne", .asiaPacific, "Australia/Melbourne", "DlA8FnyHTxhIkN2"),
            City("mumbai", "Mumbai", .asiaPacific, "Asia/Kolkata", "Q5hkYsjZs1ZDJcU"),
            City("new-delhi", "New Delhi", .asiaPacific, "Asia/Kolkata", "CzipmKodUYN2Dfx"),
            City("osaka", "Osaka", .asiaPacific, "Asia/Tokyo", "jiWYrxy3DvINpjv"),
            City("seoul", "Seoul", .asiaPacific, "Asia/Seoul", "eQieweHXBFCWbCj"),
            City("singapore", "Singapore", .asiaPacific, "Asia/Singapore", "mUbtdfNjfWaLQ72"),
            City("sydney", "Sydney", .asiaPacific, "Australia/Sydney", "TPdKGPI56hGfOdi"),
            City("taipei", "Taipei", .asiaPacific, "Asia/Taipei", "fi7MDZq99wfKWfa"),
            City("tel-aviv", "Tel Aviv", .asiaPacific, "Asia/Jerusalem", "fHkSoyCyugTZSbr"),
            City("tokyo", "Tokyo", .asiaPacific, "Asia/Tokyo", "9H7asQEvWiv6DA9"),
            City("amsterdam", "Amsterdam", .europe, "Europe/Amsterdam", "FC4SDMUVXiFtMOr"),
            City("barcelona", "Barcelona", .europe, "Europe/Madrid", "WcS4REeayDPXV4n"),
            City("berlin", "Berlin", .europe, "Europe/Berlin", "gCfX0s3E9Hgo3rG"),
            City("brussels", "Brussels", .europe, "Europe/Brussels", "CMxOe3Mv06uUk7l"),
            City("budapest", "Budapest", .europe, "Europe/Budapest", "zS3rBqHSdNGTSZB"),
            City("copenhagen", "Copenhagen", .europe, "Europe/Copenhagen", "CmmHAjPdBSsqmJf"),
            City("dublin", "Dublin", .europe, "Europe/Dublin", "ffI8KmAB4gC5LMC"),
            City("frankfurt", "Frankfurt", .europe, "Europe/Berlin", "9fJOlBTzIKNMSda"),
            City("geneva", "Geneva", .europe, "Europe/Zurich", "RnVxN1SH4HYTeqF"),
            City("hamburg", "Hamburg", .europe, "Europe/Berlin", "xZzD6rDcDK12oi7"),
            City("helsinki", "Helsinki", .europe, "Europe/Helsinki", "gEii5B2Ju5KKRNH"),
            City("istanbul", "Istanbul", .europe, "Europe/Istanbul", "0vKyo1D6kdT4ml6"),
            City("lausanne", "Lausanne", .europe, "Europe/Zurich", "SmrXTBH5rgPvd1h"),
            City("lisbon", "Lisbon", .europe, "Europe/Lisbon", "mgGFFo5EDdyekyE"),
            City("london", "London", .europe, "Europe/London", "QCcNk3HXowOR97j"),
            City("madrid", "Madrid", .europe, "Europe/Madrid", "03jiEcS4mvwJuDa"),
            City("milan", "Milan", .europe, "Europe/Rome", "9AyCYUvGH7xiqhh"),
            City("munich", "Munich", .europe, "Europe/Berlin", "P00kEGGGHNLEYGe"),
            City("oslo", "Oslo", .europe, "Europe/Oslo", "Q5DXX8la0vuCuz2"),
            City("paris", "Paris", .europe, "Europe/Paris", "NdLrh1xJfeotJZC"),
            City("prague", "Prague", .europe, "Europe/Prague", "6xx9LRci5NFgdJ5"),
            City("rome", "Rome", .europe, "Europe/Rome", "CLGg2G8Q96daz0w"),
            City("stockholm", "Stockholm", .europe, "Europe/Stockholm", "e7EG0Ef6S2aQnvN"),
            City("vienna", "Vienna", .europe, "Europe/Vienna", "3YgdIjqj7Pveid3"),
            City("warsaw", "Warsaw", .europe, "Europe/Warsaw", "PTcuEQVHuySJe8N"),
            City("zurich", "Zurich", .europe, "Europe/Zurich", "tSRc3NkTycobe0w"),
            City("atlanta", "Atlanta", .northAmerica, "America/New_York", "C6hWuH5suHJIUqC"),
            City("austin", "Austin", .northAmerica, "America/Chicago", "0tPy8KGz3xMycnt"),
            City("boston", "Boston", .northAmerica, "America/New_York", "VWeZ1zUvnawYHMj"),
            City("calgary", "Calgary", .northAmerica, "America/Edmonton", "7AxSBoZHQy3igIZ"),
            City("chicago", "Chicago", .northAmerica, "America/Chicago", "NdGm35qFD0vaXNF"),
            City("cincinnati", "Cincinnati", .northAmerica, "America/New_York", "WdZuTYoQlHeu403"),
            City("dallas", "Dallas", .northAmerica, "America/Chicago", "Ez9iuaZfs6AZDls"),
            City("denver", "Denver", .northAmerica, "America/Denver", "I94ZmQKKyVnCQKv"),
            City("detroit", "Detroit", .northAmerica, "America/Detroit", "nkE8zpyEW5OBLlE"),
            City("edmonton", "Edmonton", .northAmerica, "America/Edmonton", "Boo0oZU0eJQMr24"),
            City("houston", "Houston", .northAmerica, "America/Chicago", "aQeJaEtqg3shHZ1"),
            City("las-vegas", "Las Vegas", .northAmerica, "America/Los_Angeles", "RF9Yq9JDUxmcpTr"),
            City("la", "Los Angeles", .northAmerica, "America/Los_Angeles", "OgfEAh5KgfMzise"),
            City("mexico-city", "Mexico City", .northAmerica, "America/Mexico_City", "ntiNB0E437TyRqt"),
            City("miami", "Miami", .northAmerica, "America/New_York", "fSrrRYurTwydAGK"),
            City("minneapolis", "Minneapolis", .northAmerica, "America/Chicago", "IHi0OqR5c6t4Hb3"),
            City("montreal", "Montréal", .northAmerica, "America/Toronto", "CXKKcJmNkbj6ikW"),
            City("nyc", "New York", .northAmerica, "America/New_York", "Izx1rQVSh8njYpP"),
            City("philadelphia", "Philadelphia", .northAmerica, "America/New_York", "VGLZZfVwOKRD1Yd"),
            City("phoenix", "Phoenix", .northAmerica, "America/Phoenix", "Vk9M1gTb4AMVXuD"),
            City("pittsburgh", "Pittsburgh", .northAmerica, "America/New_York", "Dt211oc2OdbLhnS"),
            City("portland", "Portland", .northAmerica, "America/Los_Angeles", "HthnjGVBzGh90sQ"),
            City("raleigh", "Raleigh", .northAmerica, "America/New_York", "gpqryTpxaqtM41R"),
            City("sacramento", "Sacramento", .northAmerica, "America/Los_Angeles", "3ewzk9TI8gm2QCC"),
            City("salt-lake-city", "Salt Lake City", .northAmerica, "America/Denver", "gxZJbB572Ls8RRu"),
            City("sd", "San Diego", .northAmerica, "America/Los_Angeles", "MNBATdzid940kqJ"),
            City("sf", "San Francisco", .northAmerica, "America/Los_Angeles", "BDj7GNbGlsF7Cka"),
            City("seattle", "Seattle", .northAmerica, "America/Los_Angeles", "FQ4E58PeBMHGTKK"),
            City("toronto", "Toronto", .northAmerica, "America/Toronto", "Cx3JMS6vXKAbhV5"),
            City("vancouver", "Vancouver", .northAmerica, "America/Vancouver", "4fa7ldlAkBTTivm"),
            City("dc", "Washington, DC", .northAmerica, "America/New_York", "AANPgOymN6bqFn8"),
            City("waterloo_ca", "Waterloo", .northAmerica, "America/Toronto", "idpnif8MiNuyYI7"),
            City("bogota", "Bogotá", .southAmerica, "America/Bogota", "Rac9aE9RdKypLVS"),
            City("buenos-aires", "Buenos Aires", .southAmerica, "America/Argentina/Buenos_Aires", "wX2J5xGwAJpznew"),
            City("medellin", "Medellín", .southAmerica, "America/Bogota", "K11Mq0Pw6sbManZ"),
            City("rio", "Rio de Janeiro", .southAmerica, "America/Sao_Paulo", "EWglyhh4fsHKo2F"),
            City("saopaulo", "São Paulo", .southAmerica, "America/Sao_Paulo", "AQZnCu9wl4LmOIp"),
            City("capetown", "Cape Town", .africa, "Africa/Johannesburg", "YBoSEMjeIijj03X"),
            City("lagos", "Lagos", .africa, "Africa/Lagos", "ARF3ZNcu47bs56x"),
            City("nairobi", "Nairobi", .africa, "Africa/Nairobi", "YSx1DPerjjIyq7M"),
        ]
    }
}
