import Foundation

/// The four safety modes, from most to least careful.
enum SafetyMode: Int, CaseIterable {
    case careful, balanced, guarded, full

    var title: String { Lang.current == .ar ? ["حذر", "متوسط", "كامل محمي", "كامل"][rawValue] : ["Careful", "Balanced", "Full + guard", "Full"][rawValue] }
    var detail: String {
        switch self {
        case .careful: return L("asks before anything sensitive: save, send, close, delete", "بسألك قبل أي كبسة حساسة: حفظ، إرسال، إغلاق، حذف")
        case .balanced: return L("everyday actions alone; delete, move, send and pay need your OK", "العادي لحاله. الحذف والنقل والقص والإرسال والدفع بموافقتك")
        case .guarded: return L("everything alone, except delete, pay and other risky actions", "كل شي لحاله، إلا الحذف والدفع والشغلات الخطيرة")
        case .full: return L("everything alone, never asks", "كل شي لحاله بدون ما يرجعلك")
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
    // English words match as whole words ("post" ≠ "posts"); Arabic ones match anywhere.
    static let critical = ["delete", "remove", "trash", "erase", "discard", "uninstall", "wipe", "destroy",
                                   "empty trash", "pay", "buy", "purchase", "checkout", "place order", "order now", "transfer", "donate", "subscribe",
                                   "حذف", "احذف", "إزالة", "ازالة", "أزل", "ازل", "سلة", "تفريغ", "دفع", "ادفع", "شراء", "اشتر", "اشتري",
                                   "اطلب", "تحويل", "حوّل", "اشتراك", "اشترك", "تبرع", "إلغاء الاشتراك"]
    static let moderate = ["move", "cut", "send", "post", "publish", "share", "reply", "forward", "archive",
                                   "sign out", "log out", "logout", "install", "allow", "replace", "merge", "deploy", "push",
                                   "نقل", "انقل", "قص", "إرسال", "ارسال", "أرسل", "ارسل", "نشر", "انشر", "مشاركة", "شارك",
                                   "الرد", "أرشف", "أرشفة", "ارشف", "ارشفة", "تسجيل الخروج", "تثبيت", "سماح", "اسمح", "استبدال"]
    private static let light = ["save", "submit", "confirm", "ok", "apply", "continue", "sign in", "log in", "login",
                                "sign up", "register", "create", "download", "upload", "close", "quit", "accept", "agree",
                                "حفظ", "احفظ", "تأكيد", "أكد", "موافق", "متابعة", "تسجيل الدخول", "إنشاء", "تنزيل",
                                "تحميل", "رفع", "إغلاق", "اغلاق", "قبول"]

    private static func has(_ text: String, _ words: [String]) -> String? {
        let low = text.lowercased()
        let tokens = Set(low.components(separatedBy: CharacterSet.letters.inverted).filter { !$0.isEmpty })
        for w in words {
            if w.unicodeScalars.first.map({ $0.value >= 0x0600 && $0.value <= 0x06FF }) == true {
                // whole Arabic word (optionally with ال), or the whole phrase for multi-word entries
                if w.contains(" ") ? low.contains(w) : (tokens.contains(w) || tokens.contains("ال" + w)) { return w }
            } else if low.range(of: "\\b\(NSRegularExpression.escapedPattern(for: w))\\b", options: .regularExpression) != nil {
                return w
            }
        }
        return nil
    }

    static func risk(of text: String) -> Risk {
        if has(text, critical) != nil { return .critical }
        if has(text, moderate) != nil { return .moderate }
        if has(text, light) != nil { return .light }
        return .none
    }

    /// The button that goes ahead in a dialog saying it is final ("You can't undo this") is as risky as "Delete", whatever it is
    /// called. The way out of the dialog is not.
    static func risk(of label: String, dialog text: String?) -> Risk {
        let own = risk(of: label), l = label.lowercased().trimmingCharacters(in: .whitespaces)
        guard let text = text?.lowercased().replacingOccurrences(of: "’", with: "'"), final.contains(where: text.contains) else { return own }
        let leaves = wayOut.contains { l == $0 || $0.hasSuffix(" ") && l.hasPrefix($0) }
        return leaves ? own : .critical
    }
    static let final = ["can't undo", "cannot undo", "can't be undone", "cannot be undone", "permanently", "irreversible", "no way back", "can't be recovered",
                        "لا يمكن التراجع", "لا يمكن استرجاع", "لا يمكن استعادة", "بشكل نهائي", "نهائياً", "نهائيًا"]
    static let wayOut = ["cancel", "close", "back", "no", "x", "keep ", "no, ", "don't ", "go back", "not now", "never mind",
                         "إلغاء", "الغاء", "رجوع", "لا", "إغلاق", "ليس الآن", "تراجع", "لا، ", "الاحتفاظ "]

    /// Buttons that close a notice or dialog without agreeing to it.
    static func closes(_ label: String) -> Bool {
        let l = label.lowercased().trimmingCharacters(in: .whitespaces)
        return !l.hasPrefix("skip to") && closers.contains { l == $0 || l.hasPrefix($0 + " ") }
    }
    private static let closers = ["close", "dismiss", "reject", "decline", "deny", "no thanks", "no, thanks", "not now", "later", "skip", "only necessary", "necessary only", "x", "×", "✕", "✖",
                                  "icon:close", "icon:x", "إغلاق", "اغلاق", "رفض", "لا شكرا", "لا، شكرا", "ليس الآن", "لاحقا", "لاحقاً", "تخطي", "schließen", "ablehnen", "alle ablehnen", "nur notwendige", "nein danke", "später"]

    static func risk(keys combo: String, focused label: String = "") -> Risk {
        let c = combo.lowercased().replacingOccurrences(of: " ", with: "")
        let alias = ["command": "cmd", "⌘": "cmd", "control": "ctrl", "option": "alt", "opt": "alt"]
        let mods = Set(c.split(separator: "+").dropLast().map { alias[String($0)] ?? String($0) })
        let key = String(c.split(separator: "+").last ?? "")
        if (key == "delete" || key == "backspace" || key == "forwarddelete") && (mods.contains("cmd") || mods.contains("command")) { return .critical }
        if key == "x" && mods.contains("cmd") { return .moderate }
        if ["q", "w", "s"].contains(key) && mods.contains("cmd") { return .light }
        if key == "return" || key == "enter" { return risk(typing: "x", into: label, submit: true) == .moderate ? .moderate : .light }
        return .none
    }

    /// Typing + Enter into something that looks like a message box is effectively "send".
    static func risk(typing text: String, into label: String, submit: Bool) -> Risk {
        guard submit else { return .none }
        let l = label.lowercased()
        let composer = ["message", "reply", "comment", "chat", "compose", "write", "tweet", "post",
                        "رسالة", "رد", "تعليق", "اكتب"].contains { l.contains($0) }
        return composer ? .moderate : .light
    }

    /// Password / card / one-time-code fields: Mousify never types into these.
    static func looksSecret(_ label: String) -> Bool {
        let l = label.lowercased()
        return ["password", "passcode", "passwort", "one-time", "otp", "verification code", "security code", "cvv", "cvc",
                "card number", "كلمة السر", "كلمة المرور", "رمز التحقق", "رقم البطاقة"].contains { l.contains($0) }
            || l.range(of: "\\bpin\\b", options: .regularExpression) != nil
    }

    static func needsApproval(_ r: Risk, _ mode: SafetyMode) -> Bool {
        switch mode {
        case .careful: return r >= .light
        case .balanced: return r >= .moderate
        case .guarded: return r >= .critical
        case .full: return false
        }
    }
}
