import Foundation

/// The four safety modes, from most to least careful.
enum SafetyMode: Int, CaseIterable {
    case careful, balanced, guarded, full

    var title: String { Lang.current == .ar ? ["حذر", "متوسط", "كامل محمي", "كامل"][rawValue] : ["Careful", "Balanced", "Full + guard", "Full"][rawValue] }
    var detail: String {
        switch self {
        case .careful: return L("asks before anything sensitive: save, send, close, delete", "يسألك قبل كل خطوة حساسة: حفظ، إرسال، إغلاق، حذف")
        case .balanced: return L("everyday actions alone; delete, move, send and pay need your OK", "الأمور العادية وحده، والحذف والنقل والقص والإرسال والدفع بموافقتك")
        case .guarded: return L("everything alone, except delete, pay and other risky actions", "كل شيء وحده، إلا الحذف والدفع والأمور الخطيرة")
        case .full: return L("everything alone, never asks", "كل شيء وحده دون الرجوع إليك")
        }
    }
    var symbol: String { ["lock.shield", "shield.lefthalf.filled", "shield", "bolt.shield"][rawValue] }

    static var current: SafetyMode {
        get { SafetyMode(rawValue: UserDefaults.standard.object(forKey: "safetyMode") as? Int ?? 1) ?? .balanced }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "safetyMode") }
    }
}

enum Risk: Int, Comparable {
    case none, light, moderate, critical
    static func < (a: Risk, b: Risk) -> Bool { a.rawValue < b.rawValue }
    var arabic: String { Lang.current == .ar ? ["", "حساس", "تعديل/إرسال", "خطير"][rawValue] : ["", "sensitive", "change/send", "risky"][rawValue] }
}

enum Safety {
    // Whole words, in English, Arabic (with ال, too) and German.
    static let critical = ["delete", "remove", "trash", "erase", "discard", "don't save", "uninstall", "wipe", "destroy", "clear history", "clear browsing data", "clear data",
                                   "empty trash", "pay", "buy", "purchase", "checkout", "place order", "order now", "transfer", "withdraw", "donate", "subscribe",
                                   "cancel subscription", "cancel membership", "deactivate", "close account", "close my account", "close your account",
                                   "حذف", "احذف", "إزالة", "ازالة", "أزل", "ازل", "سلة المحذوفات", "سلة المهملات", "تفريغ", "إفراغ", "افراغ", "عدم الحفظ", "مسح السجل", "مسح البيانات",
                                   "دفع", "ادفع", "شراء", "اشتر", "اشتري", "اطلب", "تحويل", "حوّل", "اشتراك", "اشترك", "تبرع", "إلغاء الاشتراك", "إغلاق الحساب",
                                   "löschen", "entfernen", "verwerfen", "nicht sichern", "nicht speichern", "papierkorb", "leeren", "deinstallieren", "bezahlen", "jetzt zahlen", "zahlungspflichtig", "kostenpflichtig",
                                   "verbindlich", "kaufen", "bestellen", "überweisen", "spenden", "abonnieren", "kündigen", "kündigung", "stornieren", "konto schließen"]
    /// As critical when both are there: "Place your order", "تأكيد الحجز", "Kauf abschließen".
    static let finishing = ["place", "complete", "confirm", "submit", "finish", "make", "إتمام", "اتمام", "تأكيد", "تاكيد", "تقديم", "aufgeben", "abgeben", "abschließen", "bestätigen", "ausführen", "freigeben"]
    static let deals = ["order", "booking", "reservation", "payment", "bid", "طلب", "طلبية", "حجز", "bestellung", "kauf", "buchung", "reservierung", "zahlung", "überweisung", "gebot"]
    static let moderate = ["move", "send", "publish", "share", "repost", "archive", "unfriend", "leave group", "exit group", "shut down", "restart",
                                   "sign out", "log out", "logout", "install", "allow", "replace", "merge", "deploy", "push",
                                   "نقل", "انقل", "إرسال", "ارسال", "أرسل", "ارسل", "نشر", "انشر", "مشاركة", "شارك",
                                   "أرشف", "أرشفة", "ارشف", "ارشفة", "تسجيل الخروج", "تثبيت", "سماح", "اسمح", "استبدال",
                                   "حظر", "مغادرة المجموعة", "الخروج من المجموعة", "إيقاف التشغيل", "إعادة التشغيل",
                                   "verschieben", "senden", "absenden", "abschicken", "schicken", "veröffentlichen", "teilen", "freigeben", "archivieren", "abmelden", "installieren", "erlauben", "zulassen", "ersetzen",
                                   "blockieren", "gruppe verlassen", "herunterfahren", "neu starten"]
    private static let light = ["save", "submit", "confirm", "ok", "apply", "continue", "sign in", "log in", "login",
                                "sign up", "register", "create", "download", "upload", "close", "quit", "accept", "agree",
                                "حفظ", "احفظ", "تأكيد", "أكد", "موافق", "متابعة", "تسجيل الدخول", "إنشاء", "تنزيل",
                                "تحميل", "رفع", "إغلاق", "اغلاق", "قبول",
                                "speichern", "bestätigen", "anwenden", "weiter", "anmelden", "registrieren", "erstellen", "herunterladen", "hochladen", "schließen", "beenden", "akzeptieren", "zustimmen"]
    /// These open a text box first. They send something only when there is a text in it.
    static let replies = ["reply", "forward", "comment", "رد", "تعليق", "antworten", "weiterleiten", "kommentieren"]
    /// Often a part of a name: «Deutsche Post», "Code Block", «قص شعر». Some count only as the first word, the others only alone.
    static let firstOnly = ["post", "posten", "block"], aloneOnly = ["cut", "قص", "ausschneiden"]

    /// What may stand before an order: "Yes, I want to delete my account", "Click here to pay".
    static let before = ["yes", "ok", "please", "click", "here", "i", "want", "to", "permanently", "نعم", "أنا", "أريد", "اضغط", "هنا", "ja", "ich", "möchte", "hier"]
    /// Names of harmless things that have such a word in them: a switch, a filter of a shop, a cookie notice.
    static let harmless = "push notifications?|send prompt|allow all( cookies)?$|السماح للكل|alle (cookies )?(zulassen|erlauben)|remove (\\p{L}+ )?filters?|filter entfernen|(إزالة|ازالة) (\\p{L}+ )?(ال)?(فلتر|فلاتر|تصفية)"
    /// Where it lies in a list, it opens. As a button it deletes.
    static let bin = ["trash", "bin", "papierkorb", "سلة المحذوفات", "سلة المهملات"]

    private static func words(_ s: String) -> [String] { s.lowercased().components(separatedBy: CharacterSet.letters.inverted).filter { !$0.isEmpty } }

    private enum Place { case anywhere, first, firstOrLast }
    private static func has(_ text: String, _ names: [String], _ place: Place = .anywhere) -> Bool {
        let all = words(text), start = all.prefix { before.contains($0) }.count, asks = text.contains("?") || text.contains("؟")
        return names.contains { name in
            let w = words(name)
            return all.indices.contains { i in
                (place == .anywhere || i == start || place == .firstOrLast && i + w.count == all.count && !asks)
                    && (all[i...].starts(with: w) || w.count == 1 && all[i] == "ال" + w[0])
            }
        }
    }

    /// `reading`: the name of something to read. A word counts only where an order has it: first or, in German, last. `draft`: a text box
    /// on the page has a text in it.
    static func risk(of text: String, reading: Bool = false, draft: Bool = true) -> Risk {
        let text = text.replacingOccurrences(of: harmless, with: "", options: [.regularExpression, .caseInsensitive]), place = reading ? Place.firstOrLast : .anywhere
        if has(text, critical, place) || has(text, finishing, place) && has(text, deals) { return .critical }
        if has(text, moderate, place) || has(text, firstOnly, .first) || words(text).count == 1 && has(text, aloneOnly) || draft && has(text, replies, place) { return .moderate }
        return has(text, light, place) ? .light : .none
    }

    /// What a click may do, going by the name of what is clicked. Only opening or picking something needs no OK: a tab, a menu, a
    /// choice, the folder "Trash", a question ("How do I delete my account?"), and a video, a mail or an article with a long name ("How
    /// to delete a page in Word"), unless that reads like an order ("Delete my account and all of my data").
    static func risk(of label: String, role: String, draft: Bool, dialog: String? = nil) -> Risk {
        let l = label.lowercased().trimmingCharacters(in: .whitespaces)
        let long = ["link", "row", "cell", "text", "h", "img", "toggle"].contains(role) && words(label).count > 4
        let opens = ["tab", "radio", "menu", "select"].contains(role) || ["link", "row", "cell", "text", "dock"].contains(role) && bin.contains(words(label).joined(separator: " "))
        let own = opens ? .none : risk(of: label, reading: long || l.hasSuffix("?") || l.hasSuffix("؟"), draft: draft)
        let leaves = wayOut.contains { l == $0 || $0.hasSuffix(" ") && l.hasPrefix($0) }
        return isFinal(dialog) && !leaves ? .critical : own
    }

    /// Dropping something on the Trash deletes it, on a button does what the button says. On another item of a list it only changes the order.
    static func risk(droppedOn label: String, role: String) -> Risk {
        bin.contains(words(label).joined(separator: " ")) ? .critical : Screen.pressable.contains(role) ? risk(of: label, role: role, draft: true) : .none
    }

    /// A dialog that says there is no way back ("You can't undo this"). The button that goes ahead there is as risky as "Delete",
    /// whatever it is called. The way out of the dialog is not.
    static func isFinal(_ dialog: String?) -> Bool {
        guard let text = dialog?.lowercased().replacingOccurrences(of: "’", with: "'") else { return false }
        return final.contains(where: text.contains)
    }
    static let final = ["can't undo", "cannot undo", "can't be undone", "cannot be undone", "permanently", "irreversible", "no way back", "can't be recovered",
                        "لا يمكن التراجع", "لا يمكنك التراجع", "لا يمكن استرجاع", "لا يمكن استعادة", "بشكل نهائي", "بشكل دائم", "نهائياً", "نهائيًا", "نهائيا",
                        "nicht rückgängig", "nicht widerrufen", "unwiderruflich", "endgültig", "dauerhaft gelöscht"]
    static let wayOut = ["cancel", "close", "back", "no", "x", "keep ", "no, ", "don't ", "go back", "not now", "never mind",
                         "إلغاء", "الغاء", "رجوع", "لا", "إغلاق", "ليس الآن", "تراجع", "لا، ", "الاحتفاظ ", "abbrechen", "schließen", "zurück", "nein", "nein, ", "behalten"]

    /// Buttons that close a notice or dialog without agreeing to it.
    static func closes(_ label: String) -> Bool {
        let l = label.lowercased().trimmingCharacters(in: .whitespaces)
        return !l.hasPrefix("skip to") && closers.contains { l == $0 || l.hasPrefix($0 + " ") }
    }
    private static let closers = ["close", "dismiss", "reject", "decline", "deny", "no thanks", "no, thanks", "not now", "later", "skip", "only necessary", "necessary only", "x", "×", "✕", "✖",
                                  "icon:close", "icon:x", "إغلاق", "اغلاق", "رفض", "لا شكرا", "لا، شكرا", "ليس الآن", "لاحقا", "لاحقاً", "تخطي", "schließen", "ablehnen", "alle ablehnen", "nur notwendige", "nein danke", "später"]

    /// `role` and `label`: what has the focus. `title` and `dialog`: the open dialog and all it says.
    static func risk(keys combo: String, role: String = "", label: String = "", draft: Bool = true, title: String? = nil, dialog: String? = nil) -> Risk {
        let c = combo.lowercased().replacingOccurrences(of: " ", with: "")
        let alias = ["command": "cmd", "⌘": "cmd", "control": "ctrl", "option": "alt", "opt": "alt"]
        let mods = Set(c.split(separator: "+").dropLast().map { alias[String($0)] ?? String($0) })
        let key = String(c.split(separator: "+").last ?? "")
        if (key == "delete" || key == "backspace" || key == "forwarddelete") && (mods.contains("cmd") || mods.contains("command")) { return .critical }
        if key == "x" && mods.contains("cmd") { return .moderate }
        if ["q", "w", "s"].contains(key) && mods.contains("cmd") { return .light }
        let enter = key == "return" || key == "enter", presses = mods.isEmpty && Screen.pressable.contains(role) && !Screen.typed.contains(role)
        if presses, enter || key == "space" { return max(enter ? .light : .none, risk(of: label, role: role, draft: draft, dialog: dialog)) }
        return enter ? risk(enterIn: label, title: title, dialog: dialog) : .none
    }

    /// Enter in a message box is "send". In a dialog it goes ahead with what the dialog is about ("Delete this project? Type its name").
    static func risk(enterIn label: String, title: String? = nil, dialog: String? = nil) -> Risk {
        if has(label, searches) { return .light }
        return isFinal(dialog) ? .critical : max(composes(label) ? .moderate : .light, title.map { risk(of: $0) } ?? .none)
    }
    /// A box for a text to somebody. A search field isn't one ("Search messages"), nor is a question to a machine ("Message ChatGPT").
    static func composes(_ label: String) -> Bool {
        let l = label.lowercased()
        return (composers.contains { l.contains($0) } || has(label, ["post", "رد"])) && !has(label, searches)
    }
    static let composers = ["message", "reply", "comment", "chat", "compose", "write", "tweet", "رسالة", "تعليق", "اكتب", "nachricht", "antwort", "komment", "schreib"]
    static let searches = ["search", "find", "filter", "بحث", "ابحث", "suche", "suchen", "prompt", "chatgpt", "claude", "copilot", "gemini", "deepseek", "grok"]

    /// Password / card / one-time-code fields: Mousify never types into these.
    static func looksSecret(_ label: String) -> Bool {
        let l = label.lowercased()
        return secrets.contains { l.contains($0) } || l.range(of: "\\bpin\\b", options: .regularExpression) != nil
    }
    static let secrets = ["password", "passcode", "passwort", "kennwort", "one-time", "otp", "verification code", "security code", "cvv", "cvc", "card number", "كلمة السر", "كلمة المرور", "رمز التحقق", "رقم البطاقة",
                          "kartennummer", "sicherheitscode", "bestätigungscode", "einmalcode", "prüfnummer", "prüfziffer"]

    static func needsApproval(_ r: Risk, _ mode: SafetyMode) -> Bool {
        switch mode {
        case .careful: return r >= .light
        case .balanced: return r >= .moderate
        case .guarded: return r >= .critical
        case .full: return false
        }
    }
}
