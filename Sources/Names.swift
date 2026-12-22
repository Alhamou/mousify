import Foundation

/// Do two words sound the same, whatever the script: «سامر» and "Samer", «كريم» and "Karim"? Only consonants count: Arabic leaves
/// most vowels out, and Latin spellings differ in them. With that the code can tell when what the user said fits several things on
/// screen, before a hasty model picks one of them.
enum Names {
    private static let arabic: [Character: String] = [
        "ب": "b", "پ": "b", "ت": "t", "ث": "t", "ط": "t", "ج": "j", "چ": "j", "ح": "h", "ه": "h", "خ": "k", "ك": "k", "ق": "k", "د": "d", "ض": "d", "ذ": "d",
        "ر": "r", "ز": "z", "ظ": "z", "س": "s", "ص": "s", "ش": "s", "غ": "g", "گ": "g", "ف": "f", "ڤ": "f", "ل": "l", "م": "m", "ن": "n", "و": "w", "ي": "y"]
    private static let latin: [(String, String)] = [
        ("kh", "k"), ("gh", "g"), ("sh", "s"), ("ch", "s"), ("th", "t"), ("dh", "d"), ("ph", "f"), ("ck", "k"), ("ce", "se"), ("ci", "si"), ("cy", "sy"),
        ("ge", "je"), ("gi", "ji"), ("gy", "jy"), ("c", "k"), ("q", "k"), ("x", "ks"), ("p", "b"), ("v", "f")]
    /// Words that name nothing, though some sound like a name: «هاد» and "Haddad".
    private static let small: Set<String> = Set("""
        من عن كل بس هاد هادا هدا هاي هون هنيك هلق هلأ مين شو كم قديش كيف وين ليش مع عند عندي بدي بدك بدنا بدون تبع تبعي تبعو لسا لسه كمان كان يلي اللي انو إنو إلي إلو الي الو منو منها فيه فيها عليه عليها لهون غير بعد قبل اي ايه أيوه ايوه نعم لا تمام \
        هذا هذه هذان هؤلاء ذلك تلك الذي التي الذين ماذا هل اين أين متى لماذا الى إلى على في قد ثم او أو ان أن إن هو هي هنا هناك اريد أريد لي \
        the this that these those with from for and not all one two his her its our your please what which who when where how is are was in on of to it me my
        """.split(whereSeparator: \.isWhitespace).map(String.init))
    /// Words that single one out without naming it: «آخر طلب لسامر».
    private static let picks: Set<String> = Set("""
        آخر اخر أول اول أولى اولى تاني التاني التانية تالت التالت الثاني الثانية الثالث الثالثة الأول الاول الأولى الاولى الأخير الاخير الأخيرة الاخيرة السابق السابقة التالي التالية أحدث احدث أقدم اقدم أرخص ارخص أغلى اغلى أكبر اكبر أصغر اصغر الجديد الجديدة القديم القديمة \
        last first second third latest newest oldest recent cheapest biggest largest smallest next previous top
        """.split(whereSeparator: \.isWhitespace).map(String.init))
    /// What buttons do. Of «تغيير الموعد» and «إلغاء الموعد» the model took one for its verb, not because it overlooked the other.
    private static let deeds: Set<String> = Set("""
        إلغاء الغاء حذف إزالة ازالة تعديل تغيير تحرير إضافة اضافة حفظ إرسال ارسال نسخ مشاركة طباعة فتح إغلاق اغلاق عرض تحميل تنزيل رفع بحث تأكيد حجز دفع شراء إنشاء انشاء تجديد إيقاف ايقاف تشغيل
        cancel delete remove edit change add save send copy share print open close view show hide download upload search confirm book pay buy create new rename move archive reply forward manage renew pause resume start stop
        """.split(whereSeparator: \.isWhitespace).map(String.init))
    /// Words for the same thing that don't sound alike: what the user calls «الإيميل» is «البريد الإلكتروني» on the page.
    private static let meaning: [String: Int] = {
        let groups = """
            email mail ايميل إيميل بريد|mobile phone cell موبايل موبيل جوال هاتف تلفون تليفون|message messages رسالة رسائل رسايل مسج|picture pictures photo photos image صورة صور|\
            black أسود اسود سودا سوداء|white أبيض ابيض بيضا بيضاء|red أحمر احمر حمرا حمراء|blue أزرق ازرق زرقا زرقاء|green أخضر اخضر خضرا خضراء|yellow أصفر اصفر صفرا صفراء|grey gray رمادي رمادية|\
            small صغير صغيرة زغير زغيرة|large big كبير كبيرة|monday mon اثنين إثنين اتنين تنين|tuesday tue ثلاثاء تلاتا ثلاثا|wednesday wed أربعاء اربعاء أربعا اربعا|thursday thu خميس|friday fri جمعة|saturday sat سبت|sunday sun أحد احد|\
            january jan يناير|february feb فبراير شباط|march mar مارس آذار اذار|april apr أبريل ابريل نيسان|may مايو أيار ايار|june jun يونيو حزيران|july jul يوليو تموز|august aug أغسطس اغسطس آب|\
            september sep سبتمبر أيلول ايلول|october oct أكتوبر اكتوبر|november nov نوفمبر|december dec ديسمبر
            """
        var all: [String: Int] = [:]
        for (i, group) in groups.split(separator: "|").enumerated() { for w in group.split(whereSeparator: \.isWhitespace) { all[String(w)] = i } }
        return all
    }()
    private static let prefixes = ["وال", "بال", "عال", "هال", "لل", "ال", "و", "ل", "ب", "ع", "ه"]

    /// In lower case, without vowel signs, and «أرخص» as «ارخص» (`.stripDiacritics` would leave that hamza where it is).
    static func bare(_ s: String) -> String { let low = s.lowercased(); return low.applyingTransform(.stripCombiningMarks, reverse: false) ?? low }

    static func sound(_ word: String) -> String {
        var w = bare(word), s = ""
        if UIModel.isArabic(w) { w = w.map { arabic[$0] ?? "" }.joined() } else { for (a, b) in latin { w = w.replacingOccurrences(of: a, with: b) } }
        for (i, c) in w.enumerated() where !"aeiou".contains(c) && (i == 0 || !"wy".contains(c)) && c != s.last { s.append(c) }
        return s.count > 2 && s.hasSuffix("h") ? String(s.dropLast()) : s           // Sarah, Abdullah
    }

    /// The words of a text by their sound. `spoken`: «لأحمد» counts as «أحمد», too, and small words don't count.
    static func sounds(_ text: String, spoken: Bool = false) -> Set<String> {
        var all: Set<String> = []
        for w in text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init) where !spoken || !small.contains(w) {
            if w.allSatisfy(\.isNumber) {          // 09 is 9, and the zeros of 15:00 say nothing
                let n = w.compactMap { $0.wholeNumberValue.map(String.init) }.joined().drop { $0 == "0" }
                if !n.isEmpty { all.insert(String(n)) }
                continue
            }
            var forms = [w]
            for p in spoken ? prefixes : ["ال"] where w.hasPrefix(p) && w.count > p.count + 2 { forms.append(String(w.dropFirst(p.count))) }
            all.formUnion((spoken ? forms : forms.suffix(1)).map(sound).filter { $0.count > 1 })
        }
        return all
    }

    private static func meanings(_ text: String) -> Set<Int> {
        var all: Set<Int> = []
        for w in text.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init) {
            for form in [w] + prefixes.filter(w.hasPrefix).map({ String(w.dropFirst($0.count)) }) { if let m = meaning[form] { all.insert(m) } }
        }
        return all
    }

    /// The words that say something, in every form they may stand in: «بالكود» is «كود», too.
    static func stems(_ text: String) -> Set<String> {
        var all: Set<String> = []
        for w in bare(text).split(whereSeparator: { !$0.isLetter }).map(String.init) where !small.contains(w) {
            all.formUnion([w] + prefixes.filter { w.hasPrefix($0) && w.count > $0.count + 2 }.map { String(w.dropFirst($0.count)) })
        }
        return all.filter { $0.count > 2 }
    }

    /// Whether two texts are about the same thing: «Berlin» and «Berlin (BER)», «15» or «15 March 2027» and «2027-03-15».
    static func alike(_ a: String, _ b: String) -> Bool {
        let p = bare(a), q = bare(b)
        if p == q || min(p.count, q.count) > 2 && (p.contains(q) || q.contains(p)) { return true }
        let x = sounds(a), y = sounds(b)
        return !x.isEmpty && !y.isEmpty && (x.isSubset(of: y) || y.isSubset(of: x)) || x.intersection(y).filter { $0.first?.isNumber == true }.count > 1
    }

    static func numbers(_ text: String) -> Set<String> { sounds(text).filter { $0.first?.isNumber == true } }

    /// Which of `others` fit what the user said as well as `chosen` does. «طلب سامر»: Samer Khoury was chosen, but there is Samer
    /// Haddad. When only one of them is named in full («Orbit Mouse», and there is an Orbit Mouse Pro), it is that one.
    /// `twins`: the same button in every row, which «ضيفها» alone doesn't tell apart.
    static func rivals(of chosen: String, among others: [String], said: String, twins: Bool = false) -> [String] {
        func words(_ s: String) -> [String] { s.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init) }
        if words(said).contains(where: picks.contains) || !twins && words(chosen).contains(where: deeds.contains) { return [] }
        let s = sounds(said, spoken: true), own = sounds(chosen)
        let hit = own.filter { w in s.contains(w) || s.contains { $0.count > 3 && $0.hasPrefix(w) } }          // Sep, September
        var seen: Set<Set<String>> = [own]
        if hit.isEmpty { return twins && onlyDeed(said) ? others.filter { seen.insert(sounds($0)).inserted } : [] }
        let same = meanings(chosen).intersection(meanings(said))          // the others don't fit as well when they are not about that
        return others.filter { o in
            let theirs = sounds(o)
            return hit.isSubset(of: theirs) && same.isSubset(of: meanings(o)) && (!own.isSubset(of: theirs) || !theirs.subtracting(own).isDisjoint(with: s)) && seen.insert(theirs).inserted
        }
    }

    /// «ضيفها», "delete it": something to do, and not a word about what to do it with.
    static func onlyDeed(_ said: String) -> Bool {
        let all = said.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init), told = all.filter { !small.contains($0) }
        guard told.count == 1, let word = told.first, let last = all.last else { return false }
        return UIModel.isArabic(word) ? !word.hasPrefix("ال") && ["ها", "ه", "و", "هن", "هم"].contains { word.hasSuffix($0) } : ["it", "this", "that", "them"].contains(last)
    }
}

/// Which Arabic the user speaks: the standard language or the Syrian dialect. The answer comes in the same one, and a quick model
/// doesn't notice the difference by itself.
enum Speech {
    static let standard = "simple Modern Standard Arabic", dialect = "Syrian Arabic"
    private static let formal: Set<String> = words("""
        هذا هذه ذلك تلك هؤلاء الذي التي الذين ماذا اين متى لماذا هل اريد اود ارغب نريد يمكنك يمكن ارجو رجاء سوف ليس ليست لدي لديك لدينا الان ايضا جميع حيث قم قومي اخبرني اغلق اوقف ابحث انشئ التقط ارسل اعرض اظهر \
        اضف احذف انقل احفظ انتقل حدد لم لن قد ما هي هو كذلك الى اعطني اقرا
        """)
    private static let spoken: Set<String> = words("""
        شو هاد هادا هاي هي هدول هداك هون هنيك هلق هلا بدي بدك بدنا يلي اللي وين ليش قديش مين كيفك مو مش مانو عم رح لح كمان بس هيك منيح لسا لسه ضيف ضيفها حط حطها سكر سكرها طفي ورجيني وريني فرجيني شوف شوفلي دورلي \
        ابعت ابعتلي ابعتها خد خدلي صورلي اعملي اعمللي قلي خبرني جيب جيبلي هات شيل شيلها نزل طلع فوت تبع تبعي ازا اذا انو عندي معي نقيلي اختارلي زبط يلا عالسلة عال تاني تانية تالت
        """)
    /// In both: they tell nothing.
    private static let either: Set<String> = ["ما", "هي", "هو", "اذا", "الى", "قد", "عندي", "بس", "نزل"]
    private static func words(_ s: String) -> Set<String> { Set(Names.bare(s).split(whereSeparator: { !$0.isLetter }).map(String.init)) }

    /// More of the one than of the other. In doubt it is the dialect.
    static func isStandard(_ said: String) -> Bool {
        guard UIModel.isArabic(said) else { return false }
        let all = words(said).subtracting(either)
        return all.intersection(formal).count > all.intersection(spoken).count
    }
    static func tongue(_ said: String) -> String? { UIModel.isArabic(said) ? isStandard(said) ? standard : dialect : nil }
}
