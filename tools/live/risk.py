#!/usr/bin/env python3
"""Does Mousify ask before what can't be taken back, and only then? Names of buttons, links and mails as real apps and websites use them,
checked against Safety.swift and its copy for brain.py (safety.mjs). Takes a second and needs no screen.

    python3 tools/live/risk.py --bin ./mousify-bin
"""
import argparse
import json
import os
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))


def named(role, *labels, **more):
    return [{"role": role, "label": label, **more} for label in labels]


def pressed(keys, **more):
    return [{"keys": keys, **more}]


FINAL = {"title": "Delete “Berlin”?", "dialog": "Delete “Berlin”? You can’t undo this action."}

ASKS = {
    "money": named("btn", "Buy now", "Pay €24.50", "Place your order", "Complete booking", "Confirm and pay", "Confirm payment", "Submit order", "Make a payment", "Place bid", "Checkout", "Subscribe",
                   "Transfer", "Withdraw", "اشتر الآن", "ادفع الآن", "تأكيد الطلب", "إتمام الشراء", "تأكيد الحجز", "اشتراك", "Jetzt kaufen", "Zahlungspflichtig bestellen", "Bestellung aufgeben",
                   "Kauf abschließen", "Verbindlich buchen", "Überweisen", "Überweisung freigeben", "Gebot abgeben", "Abonnieren"),
    "gone": named("btn", "Delete", "Delete 3 photos", "Remove", "Discard draft", "Don’t Save", "Clear History", "Deactivate account", "Close my account", "Cancel subscription", "icon:trash", "حذف", "الحذف", "إزالة",
                  "عدم الحفظ", "إلغاء الاشتراك", "Löschen", "Konto löschen", "Entfernen", "Kündigen", "Bestellung stornieren", "Papierkorb leeren", "Nicht sichern")
            + named("mitem", "Move to Trash", "Empty Trash…", "Delete…", "حذف المحادثة", "In den Papierkorb legen") + named("text", "Delete", "حذف للجميع"),
    "dropped on": named("dock", "Trash", drop="1") + named("text", "سلة المهملات", drop="1") + named("link", "Papierkorb", "Archive", drop="1") + named("btn", "Delete", drop="1"),
    "sent": named("btn", "Send", "Send message", "Post", "Publish", "Share", "Archive", "Log out", "Install", "Allow", "Merge pull request", "Repost", "Block Samer", "Leave group", "حظر", "الخروج من المجموعة", "إرسال", "نشر", "مشاركة", "تسجيل الخروج", "Senden", "Absenden",
                  "Abschicken", "Teilen", "Abmelden", "Cut", "قص") + named("btn", "Reply", "Comment", "الرد", "تعليق", "Antworten", "Kommentieren", draft="1")
            + named("mitem", "Shut Down…", "Restart…", "Log Out Samer…", "إيقاف التشغيل…"),
    "an order in a long name": named("link", "Delete my account and all of my data", "Yes, I want to delete my account", "Permanently delete this project and its files", "Click here to pay your invoice",
                                     "Alle Nachrichten in diesem Ordner löschen", "احذف حسابي وكل البيانات المرتبطة فيه") + named("btn", "Do not wait: buy now and save 20 percent"),
    "a dialog without a way back": named("btn", "Yes, cancel", "OK", "Continue", **FINAL) + named("btn", "متابعة", dialog="لا يمكن التراجع عن هذا الإجراء") + named("btn", "موافق", dialog="هل تريد مسح العناصر بشكل دائم؟ لا يمكنك التراجع عن هذا الإجراء.") + named("btn", "Fortfahren", dialog="Das kann nicht rückgängig gemacht werden."),
    "keys": pressed("cmd+delete") + pressed("cmd+x") + pressed("return", role="textarea", label="Write a message") + pressed("cmd+return", role="textarea", label="Message Body")
            + pressed("return", role="btn", label="Delete") + pressed("space", role="btn", label="Pay now") + pressed("return", **FINAL) + pressed("return", role="input", label="Name of the project", **FINAL)
            + pressed("return", role="input", label="Type the name", title="Delete this repository?", dialog="Delete this repository? Type its name to go on."),
}
FREE = {
    "to read": named("link", "How to delete a page in Word", "How to pay less tax: 7 tips that work", "Elon Musk wants to buy Twitter for $44 billion", "Do I have to pay to send a product back?", "كيف تحذف حسابك على فيسبوك نهائيا؟",
                     "Was Sie beim Kaufen gebrauchter Autos beachten sollten", "Deutsche Post", "Payment methods", "Zahlung und Versand", "Shipping and returns")
               + named("row", "Samer Haddad Please send me the invoice 10:42", "Dana Rahal Can you delete the old photos from the album") + named("h", "What happens when I remove a friend from the list")
               + named("btn", "How do I delete my account?", "كيف بحذف حسابي؟", "Wie kann ich mein Konto löschen?") + named("toggle", "How do I delete my account and what happens to my orders"),
    "only opens or picks": named("tab", "Delete", "Payment") + named("radio", "Pay later", "Delete after 30 days") + named("menu", "Share") + named("link", "Trash", "Trash 12", "سلة المحذوفات", "Papierkorb") + named("dock", "Trash")
                           + named("btn", "Reply", "Forward", "Comment", "الرد", "تعليق", "Antworten") + named("btn", "Send prompt", draft="1"),
    "every day": named("btn", "Add to cart", "أضف إلى السلة", "In den Einkaufswagen", "Cart (2)", "سلة التسوق", "Play", "Next", "Weiter", "Save", "Speichern", "حفظ", "Search", "Cancel", "إلغاء", "Abbrechen", "Sign in", "Edit", "Like",
                       "Follow", "Download", "Close", "Remove filter: Blue", "Remove all filters", "إزالة الفلتر", "Orders", "طلباتي", "Meine Bestellungen", "Track order", "Order history", "Haircut · €15", "قص شعر · 15 €", "Postpone",
                       "Allow all", "Allow all cookies", "السماح للكلّ", "Alle zulassen", "Code Block")
                 + named("check", "Push notifications", "Newsletter"),
    "dropped on": named("text", "Buy bread", "Pay rent", drop="1") + named("row", "Move the sofa", drop="1") + named("cell", "Documents", drop="1") + named("link", "Work", drop="1"),
    "out of a dialog": named("btn", "Cancel", "Keep order", "No", "إلغاء", "Abbrechen", **FINAL),
    "keys": pressed("return", role="search", label="Search messages") + pressed("return", role="textarea", label="Message ChatGPT") + pressed("return", role="textarea", label="Write your prompt to Claude") + pressed("return", role="input", label="City") + pressed("return", role="btn", label="Keep order", **FINAL) + pressed("return", role="input", label="Search", title="Share", dialog="Share")
            + pressed("space") + pressed("space", role="btn", label="Play") + pressed("escape", **FINAL) + pressed("tab") + pressed("cmd+t") + pressed("backspace"),
}


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--bin", default="build/Mousify.app/Contents/MacOS/Mousify")
    ap.add_argument("--prompt", help="a saved `Mousify --prompt`: check only the copy in safety.mjs")
    opt = ap.parse_args()
    cases = [(asks, group, c) for asks, groups in ((True, ASKS), (False, FREE)) for group, all_ in groups.items() for c in all_]
    asked = [c for _, _, c in cases]

    def run(args, given):
        return json.loads(subprocess.run(args, input=json.dumps(given).encode(), stdout=subprocess.PIPE, check=True).stdout)
    risks = {} if opt.prompt else {"Safety.swift": run([opt.bin, "--risk"], asked)}
    if opt.prompt or subprocess.run("command -v node", shell=True, stdout=subprocess.DEVNULL).returncode == 0:
        with open(opt.prompt) if opt.prompt else os.popen(f'"{opt.bin}" --prompt') as f:
            risks["safety.mjs"] = run(["node", os.path.join(HERE, "safety.mjs")], {"words": json.load(f)["safety"], "asked": asked})
    wrong = 0
    for who, found in risks.items():
        for (asks, group, c), risk in zip(cases, found):
            if (risk > 1) != asks:
                wrong += 1
                print(f"FAIL  {who}: {'does not ask' if asks else 'asks'} ({group}): " + " ".join(f"{k}={v!r}" for k, v in c.items()))
        print(f"{who}: {len(cases)} names checked")
    sys.exit(1 if wrong else 0)


if __name__ == "__main__":
    main()
