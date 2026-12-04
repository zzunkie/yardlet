import Foundation
import YardletAgentTools

/// Values the vault filled into pages lately, kept in memory for 30 minutes so that no tool result
/// carries one back to the model (design §5.3, the way CI logs mask their secrets), in the spellings a
/// page or a result most often turns them into. Short values are left alone: they would blank out
/// ordinary text.
struct VaultScrubList {
    private var entries: [(value: [UInt8], until: Date)] = []
    static let keep: TimeInterval = 30 * 60
    static let shortest = 4

    mutating func add(_ value: String?, now: Date = Date()) {
        guard let value, value.count >= Self.shortest else { return }
        let until = now.addingTimeInterval(Self.keep)
        for spelling in Set(Self.spellings(of: value)) {
            let bytes = Array(spelling.utf8)
            entries.removeAll { $0.until < now || $0.value == bytes }
            entries.append((bytes, until))
        }
    }

    /// The value as written, escaped in JSON (a script's result), and as base64 (plain, unpadded and
    /// URL-safe) and hex. Each is also found percent-encoded, in either case, once or twice (an address
    /// inside another's query), and with `+` for a space (a form's fields in an address). A page can
    /// still make a spelling this misses; these keep the usual ones from passing for something else.
    static func spellings(of value: String) -> [String] {
        let bytes = Data(value.utf8)
        let base64 = bytes.base64EncodedString()
        let unpadded = base64.trimmingCharacters(in: CharacterSet(charactersIn: "="))
        let urlSafe = unpadded.replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
        let hex = bytes.map { String(format: "%02x", $0) }.joined()
        let json = [JSONEncoder.OutputFormatting(), .withoutEscapingSlashes].compactMap { formatting -> String? in
            let encoder = JSONEncoder()
            encoder.outputFormatting = formatting
            return (try? encoder.encode(value)).flatMap { String(data: $0, encoding: .utf8) }.map { String($0.dropFirst().dropLast()) }
        }
        return [value, base64, unpadded, urlSafe, hex, hex.uppercased()] + json
    }

    func scrub(_ text: String, now: Date = Date()) -> String {
        let live = entries.filter { $0.until >= now }.map(\.value).sorted { $0.count > $1.count }
        guard !live.isEmpty else { return text }
        let bytes = Array(text.utf8)
        var scrubbed: [UInt8] = []
        var index = 0
        var changed = false
        while index < bytes.count {
            if let end = live.lazy.compactMap({ Self.end(of: $0, in: bytes, at: index) }).first {
                scrubbed += Array("[saved value]".utf8)
                index = end
                changed = true
            } else {
                scrubbed.append(bytes[index])
                index += 1
            }
        }
        return changed ? String(decoding: scrubbed, as: UTF8.self) : text
    }

    /// Whether the text carries a value in any of its spellings: an address or title not to keep.
    func carries(_ text: String, now: Date = Date()) -> Bool {
        let live = entries.filter { $0.until >= now }.map(\.value)
        guard !live.isEmpty else { return false }
        let bytes = Array(text.utf8)
        return bytes.indices.contains { index in live.contains { Self.end(of: $0, in: bytes, at: index) != nil } }
    }

    /// Where `spelling` ends when it starts at `start` in `text`, each byte as itself, as `%XX` or `%25XX`,
    /// and a space also as `+` or `%2B`.
    static func end(of spelling: [UInt8], in text: [UInt8], at start: Int) -> Int? {
        func hex(_ at: Int) -> UInt8? {
            guard at + 1 < text.count, let high = Self.hexDigit(text[at]), let low = Self.hexDigit(text[at + 1]) else { return nil }
            return high << 4 | low
        }
        func matches(_ byte: UInt8, _ wanted: UInt8) -> Bool { byte == wanted || (wanted == 0x20 && byte == 0x2B) }
        func end(_ next: Int, _ at: Int) -> Int? {
            guard next < spelling.count else { return at }
            guard at < text.count else { return nil }
            let wanted = spelling[next]
            if text[at] == 0x25, let byte = hex(at + 1) {
                if matches(byte, wanted), let found = end(next + 1, at + 3) { return found }
                if byte == 0x25, let inner = hex(at + 3), matches(inner, wanted), let found = end(next + 1, at + 5) { return found }
            }
            return matches(text[at], wanted) ? end(next + 1, at + 1) : nil
        }
        return end(0, start)
    }

    private static func hexDigit(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 0x30...0x39: byte - 0x30
        case 0x41...0x46: byte - 0x41 + 10
        case 0x61...0x66: byte - 0x61 + 10
        default: nil
        }
    }
}

/// A password or a code the vault filled into a page: the document (the main frame's `loaderId`) and where the
/// tab's event log stood (a main-frame navigation after it ends the fill). A fill into a frame (design §6.2) names it,
/// for a snapshot to leave out its filled fields too; the tab's document holds it all the same.
struct BrowserAgentVaultFill: Equatable {
    var loaderID: String
    var eventMark: Int
    var frame: VaultFrame.Place? = nil
}

/// A frame of the tab as the browser reports it (`VaultPageScripts.frames`).
struct VaultFrame: Equatable {
    /// Where a frame answers: its id and the session that answers for it (nil for the tab's own).
    struct Place: Equatable, Hashable {
        var id: String
        var session: String?
    }

    var id: String
    /// The frame that holds it; nil for the tab's main frame.
    var parentID: String?
    /// The document it shows.
    var loaderID: String
    /// Its origin as the browser reports it; empty for an opaque one (a sandboxed frame, a `data:` document).
    var origin: String
    var url: String
    var session: String?

    var place: Place { Place(id: id, session: session) }
}

/// A document the vault may fill (design §6.2): the tab's main frame's, or a frame's whose origin and those around it
/// are pages of the item's sites.
struct VaultFillFrame: Equatable {
    var frame: VaultFrame
    /// The origins of the frames around it, from the one that holds it to the main frame; empty for the main frame.
    var framedBy: [String]
    /// The tab's document (the main frame's `loaderId`): the fill is recorded for it, and goes in only while it shows.
    var pageLoaderID: String

    var isMain: Bool { framedBy.isEmpty && frame.parentID == nil && frame.session == nil }
    /// The frame a fill record names: nil for the main frame.
    var recordedPlace: VaultFrame.Place? { isMain ? nil : frame.place }
}

/// The vault's fills in one tab, the agent's and the person's (the key button, the code bar) alike, so that what an
/// agent may observe there does not depend on who filled it (design §5.3). Each document a secret went into stays
/// closed to the agent's scripts while it is shown, also when going back shows it again.
@MainActor
final class BrowserVaultFills {
    private(set) var fills: [BrowserAgentVaultFill] = []
    /// The documents (main frame `loaderId`) a script of the agent's may reach (`showsScriptedDocument` while they were
    /// shown): a fill there asks the person first (`VaultFillRequest.afterAgentScript`), also when going back shows one
    /// again.
    private(set) var scriptedDocuments: Set<String> = []
    /// Whether a script of the agent's may reach the document the tab shows now: it ran there, or in a tab linked to this
    /// one (`BrowserTab.linkedTabs`) while it was shown, or the document came while a linked tab showed such a document.
    /// A live script reaches the linked windows of its origin and can leave code in them, which stays when its own tab
    /// moves on or closes; a new document while no linked tab shows one ends it.
    private(set) var showsScriptedDocument = false

    /// A script of the agent's may reach the document shown now, `loaderID` when known.
    func noteScript(in loaderID: String?) {
        showsScriptedDocument = true
        noteScriptedDocument(loaderID)
    }

    /// Keeps `loaderID` as a document a script of the agent's may reach, for when it shows again.
    func noteScriptedDocument(_ loaderID: String?) {
        guard let loaderID, !loaderID.isEmpty else { return }
        scriptedDocuments.insert(loaderID)
        if scriptedDocuments.count > 200 { scriptedDocuments.removeFirst() }
    }

    /// The tab started another document, which a script of the agent's may reach only from a linked tab
    /// (`BrowserTab.noteDocumentStarted`).
    func documentStarted(reachedFromLinkedTab: Bool) {
        showsScriptedDocument = reachedFromLinkedTab
    }

    var documents: Set<String> { Set(fills.map(\.loaderID)) }

    /// Records a fill before its values go in: the page can act on them (a dialog, a navigation, a submission)
    /// before the call that fills it answers.
    func record(_ fill: BrowserAgentVaultFill) {
        fills.append(fill)
        if fills.count > 50 { fills.removeFirst() }
    }

    /// Takes back a recorded fill that put nothing in.
    func withdraw(_ fill: BrowserAgentVaultFill) {
        if let index = fills.lastIndex(of: fill) { fills.remove(at: index) }
    }

    /// Whether the tab shows a filled document now: the one filled last, until the main frame opens another by a
    /// navigation or a reload, or one filled earlier that going back brought again.
    func holdShownDocument(
        in log: [(method: String, params: JSONValue)],
        startMark: Int = 0,
        lastMainNavigation: BrowserDevToolsClient.MainNavigation? = nil
    ) -> Bool {
        guard let last = fills.last else { return false }
        let endMark = startMark + log.count
        if endMark > last.eventMark {
            let offset = max(0, last.eventMark - startMark)
            if offset < log.count, let shown = log[offset...].last(where: Self.isMainNavigation) {
                return shown.params["frame"]?["loaderId"]?.stringValue.map(documents.contains) ?? false
            }
        }
        if last.eventMark < startMark, let nav = lastMainNavigation, nav.mark >= last.eventMark {
            return nav.loaderID.map(documents.contains) ?? false
        }
        return true
    }

    /// Whether the document the log starts in, which no navigation in it names, was filled.
    func holdsFirstDocument(
        of log: [(method: String, params: JSONValue)],
        startMark: Int = 0,
        lastEvictedMainNavigation: BrowserDevToolsClient.MainNavigation? = nil
    ) -> Bool {
        let first = startMark + (log.firstIndex(where: Self.isMainNavigation) ?? log.count)
        if let evicted = lastEvictedMainNavigation {
            if evicted.loaderID.map(documents.contains) == true { return true }
            return fills.contains { $0.eventMark >= evicted.mark && $0.eventMark <= first }
        }
        return fills.contains { $0.eventMark <= first }
    }

    static func isMainNavigation(_ event: (method: String, params: JSONValue)) -> Bool {
        event.method == "Page.frameNavigated" && event.params["frame"]?["parentId"] == nil
    }
}

extension Notification.Name {
    /// The vault filled a value into a page for an agent; `userInfo[VaultFillNotice.tabKey]` is its tab.
    static let vaultFilled = Notification.Name("YardletVaultFilled")
}

enum VaultFillNotice {
    static let tabKey = "tab"
}

/// The person's side of the vault in a tab (design §8.3, §14): filling for them from the address field's
/// key button and the code bar, noticing that they signed in, to offer saving it, and noticing a
/// two-factor code field or setup QR code, to offer filling or saving the code.
@MainActor
enum VaultPageScripts {
    /// The binding the watch calls with a JSON object of strings whose `kind` says what it saw:
    /// - `signIn`, with `username` and `password`: the person submitted a sign-in. With `made` set instead of
    ///   `password`, the form held a password the vault made, which Yardlet already has. `fields` and `secrets` hold the
    ///   form's other fields as JSON, the plain ones and the masked ones a sign-in asks for beside its password.
    /// - `typedSecret`: someone typed into a password field (trusted input), told once a document.
    /// - `passwordFocus`, with `page`, and `isNew` set for a new-password field still empty; `passwordBlur`:
    ///   a password field took or lost the focus.
    /// - `signInFocus`, with `page` and `step` (`username` or `password`): an empty field of a sign-in form took the
    ///   focus. A password step sends `username` too when the page names its account (a filled username field, hidden
    ///   ones included, or an account chip), so the host can offer that account's item. The host offers to fill a saved item at the field (design §6.1); Yardlet fills nothing without the
    ///   person's click on the bar.
    /// - `madeCleared`: the person emptied the fields that held a password the vault made (Chrome then drops it).
    /// - `codeField`, with `page`: a one-time code field showed.
    /// - `qr`, with `page`: a graphic the size and shape of a QR code showed; Yardlet reads the screen.
    /// - `setup`, with `page` and `text`: a link to set up a code (`otpauth://`).
    static let offerBinding = "__yardletVaultOffer"

    /// `isCodeField(e)`: whether an input takes a one-time code (design §5.2 step 3), for fills.
    /// `looksLikeCodeField(e)`: the stricter test for offering one, which a short numeric field alone passes only when
    /// it says nothing else, and a field with a weaker name only when the page asks for a code around it (§14.3).
    static let codeFieldTests = #"""
        const codeTypes = ['text', 'tel', 'number', ''];
        const codePattern = (...parts) => new RegExp(parts.map(p => p.source).join('|'), 'u');
        // What the field says it is: its name, id, placeholder, title and accessible name or labels, in words
        // (camelCase and separators split, lowercased), with a space at each end for whole-word tests.
        const codeFieldWords = e => ' ' + [e.name, e.id, e.placeholder, e.title, e.getAttribute('aria-label')]
          .concat((e.getAttribute('aria-labelledby') || '').split(/\s+/).map(id => id && document.getElementById(id)))
          .concat(Array.from(e.labels || []))
          .map(p => (p instanceof Element ? p.textContent : p) || '').join(' ')
          .replace(/(\p{Ll})(\p{Lu})/gu, '$1 $2').toLowerCase().replace(/[^\p{L}\p{N}]+/gu, ' ') + ' ';
        // Names of a one-time code, as Chrome's password manager (`kOneTimePwdRe`) and Bitwarden (`TotpFieldNames`)
        // read them, and in other languages.
        const codeNames = codePattern(
          /one ?time|\s(otp|otc|totp|mfa|2fa|tfa|2sv|sms)\s|(otp|otc|totp|mfa|2fa|sms)\s?(code|token|pin|pass|input|field|value)/,
          /(two|2|second)\s?(factor|step)|verif\w*\s?code|verification\s?pin|\svcode\s|auth\w*\s?code|authenticator|security\s?code|passcode/,
          /approvals?\s?code|log\s?in\s?code|sign\s?in\s?code|code\s(we\s)?sent|sent\s(you\s)?(a\s)?code/,
          /인증\s?(번호|코드)|보안\s?코드|확인\s?(코드|번호)|일회용|2\s?단계|otp\s?번호|전송된\s?코드|받은\s?코드/,
          /認証\s?(コード|番号)|確認\s?(コード|番号)|ワンタイム|セキュリティ\s?コード|2\s?段階|検証\s?コード/,
          /验证码|驗證碼|认证码|認證碼|动态码|動態碼|校验码|校驗碼|安全码|安全碼|一次性/,
          /c[oó]digo\s(de\s)?(verifica|seguran|seguridad|autentica|confirma|acceso|acesso)/,
          /code\s(de\s)?(v[ée]rification|s[ée]curit[ée]|confirmation|connexion|unique)/,
          /(best[äa]tigungs|sicherheits|verifizierungs|authentifizierungs|anmelde|einmal)\s?code|einmal\s?(passwort|kennwort)/,
          /codice\s(di\s)?(verifica|sicurezza|conferma|autenticazione)|код\s(подтверждения|безопасности|проверки|из)|одноразов/);
        // Words too weak to tell a code field alone (Bitwarden's `AmbiguousTotpFieldNames`).
        const codeHints = /\s(code|pin|token|verification|verify|코드|인증|コード|代码|代碼|código|codigo|codice|kod|код)\s/u;
        // Other codes and numbers, which no name of a one-time code outweighs.
        const otherCodeNames = codePattern(
          /\s(zip|postal|post|promo|promotion|coupon|discount|voucher|gift|referral|invite|invitation)(\s?(code|number|no))?\s/,
          /\s(country|area|dial|captcha|recovery|backup|redeem|activation|tracking|booking|reservation)(\s?(code|number|no))?\s/,
          /\s(access|product|bank|branch|tax)(\s?(code|number|no))?\s/,
          /우편|쿠폰|할인|추천인|초대|국가|지역\s?번호|복구|백업|자동\s?입력\s?방지|郵便|クーポン|招待|復旧/,
          /邮编|郵遞|优惠|優惠|邀请|邀請|图形|圖形|画像認証|恢复|恢復/);
        // Other fields, unless the field names a one-time code.
        const otherFieldNames = codePattern(
          /\s(search|query|q|keyword|find|phone|mobile|tel|telephone|cell|msisdn|e\s?mail|mail|user\s?name|user|login|account)\s/,
          /\s(card|cc|cvc|cvv|csc|amount|price|quantity|qty|age|birth|year|month|day|date|name|address|city|street|company|url)\s/,
          /검색|휴대폰|휴대전화|전화|핸드폰|이메일|메일|아이디|계정|이름|주소|카드|생년|検索|電話|携帯|メール|名前|住所|カード/,
          /搜索|电话|手机|手機|邮箱|郵箱|姓名|地址|卡号|卡號/);
        const otherAutocomplete = codePattern(/^(username|email|tel|tel-.+|cc-.+|postal-code|street-address|address-.+)$/,
          /^(country|country-name|name|given-name|family-name|additional-name|nickname|organization|bday|bday-.+)$/,
          /^(sex|url|current-password|new-password|transaction-.+)$/);
        const codeCardNames = codePattern(/card\s?(number|num|no)|cc\s?(number|num)|credit\s?card|expir/,
          /카드\s?번호|유효\s?기간|カード番号|有効期限|卡号|卡號|有效期/,
          /n[uú]mero\s(de\s)?(la\s)?tarjeta|kartennummer|num[ée]ro\s(de\s)?(la\s)?carte|numero\s(della\s)?carta/);
        // What a page asking for a two-factor code says around the field.
        const codeAsking = codePattern(
          /two.?step|two.?factor|2.?fa\b|2.?step|verif|authenticat|one.?time|\botp\b|passcode|security code/,
          /2단계|인증|본인\s?확인|認証|2段階|ワンタイム|验证|驗證|認證/,
          /verificaci|verificação|vérification|bestätig|verifizier|verifica|подтвержд/);
        const codeNouns = /code|digit|코드|번호|자리|コード|番号|桁|码|碼|código|codice|код/u;
        const codeAutocomplete = e => (e.getAttribute('autocomplete') || '').toLowerCase().split(/\s+/);
        // A field in a form that takes a card: its security code is not a one-time code.
        const codeInCardForm = e => Array.from((e.form || e.closest('form') || document).querySelectorAll('input'))
          .some(f => f !== e && (codeAutocomplete(f).some(t => /^cc-(number|exp)/.test(t))
            || codeCardNames.test(codeFieldWords(f))));
        // The page asks for a code around the field: the nearest region that holds no other field to type in
        // (one-character boxes beside one count as one) says it, within a dialog's or a step's length of text.
        const codeOtherFields = 'textarea, select, input:not([type=hidden]):not([type=checkbox]):not([type=radio])'
          + ':not([type=submit]):not([type=button]):not([type=reset]):not([type=image])';
        const codeAsked = e => {
          for (let area = e.parentElement; area && area !== document.documentElement; area = area.parentElement) {
            const others = Array.from(area.querySelectorAll(codeOtherFields))
              .filter(f => f !== e && !(e.maxLength === 1 && f.maxLength === 1));
            if (others.some(f => { const r = f.getBoundingClientRect(); return r.width > 0 && r.height > 0; })) return false;
            if ((area.textContent || '').length > 4000) return false;
            const text = (area.innerText || '').toLowerCase();
            if (codeAsking.test(text) && codeNouns.test(text)) return true;
          }
          return false;
        };
        // What tells whether an input takes a one-time code: `sure` for `autocomplete=one-time-code`, else null for a
        // field that is something else (another autocomplete kind, another code, another field's name), else its names.
        const codeSignals = e => {
          if (!(e instanceof HTMLInputElement) || !codeTypes.includes(e.type)) return null;
          const autocomplete = codeAutocomplete(e);
          if (autocomplete.includes('one-time-code')) return { sure: true };
          if (autocomplete.some(t => otherAutocomplete.test(t))) return null;
          const words = codeFieldWords(e);
          if (otherCodeNames.test(words)) return null;
          const named = codeNames.test(words);
          if (!named && otherFieldNames.test(words)) return null;
          return { named, hinted: codeHints.test(words),
                   numeric: e.inputMode === 'numeric' || e.type === 'tel' || e.type === 'number' };
        };
        const isCodeField = e => {
          const s = codeSignals(e);
          return !!s && (s.sure || ((s.named || s.hinted || (e.maxLength > 0 && e.maxLength <= 10) || e.inputMode === 'numeric'
            || codeAsked(e)) && !codeInCardForm(e)));
        };
        const looksLikeCodeField = e => {
          const s = codeSignals(e);
          return !!s && !e.disabled && !e.readOnly && (s.sure || ((s.named || (e.maxLength > 0 && e.maxLength <= 8 && s.numeric)
            || codeAsked(e)) && !codeInCardForm(e)));
        };
        """#

    /// `walletKind(e)`: what an address or card form's field takes (design §18), by the HTML `autocomplete` names: the
    /// field's own token (past `section-*`, `shipping`, `billing` and the like; `off` is not read, as Chrome does not),
    /// else its name, id, labels and placeholder in English or Korean; null for any other field. `walletFields(scope)`:
    /// the shown fields of the scope (a form, else the page) that take one, each with its kind; `isCardForm` and
    /// `isAddressForm` tell a card form (a card number field) and an address form (a street and two more address fields).
    static let walletFieldTests = #"""
        const walletKindNames = ['cc-name', 'cc-number', 'cc-exp', 'cc-exp-month', 'cc-exp-year', 'cc-csc', 'name',
          'given-name', 'family-name', 'organization', 'street-address', 'address-line1', 'address-line2', 'address-line3',
          'address-level1', 'address-level2', 'postal-code', 'country', 'country-name', 'tel', 'email'];
        const walletGuesses = [
          ['cc-csc', /cvc|cvv|csc|card.?(security|verification)|security.?code|보안\s?코드|cvc\s?번호/],
          ['cc-number', /card.?(number|no\b|num)|cc.?num|cardnum|credit.?card|카드\s?번호/],
          ['cc-name', /card.?holder|name.?on.?card|cc.?name|카드\s?(소유자|명의)/],
          ['cc-exp', /mm\s?\/?\s?yy|exp.?date|valid.?thru/],
          ['cc-exp-month', /(exp|expir|유효).*(month|\bmm\b|월)|cc.?month/],
          ['cc-exp-year', /(exp|expir|유효).*(year|\byy|년)|cc.?year/],
          ['cc-exp', /expir|유효\s?기간/],
          ['email', /e-?mail|이메일/],
          ['postal-code', /zip|postal|post.?code|우편\s?번호/],
          ['address-line2', /address.?(line)?.?2|addr2|apartment|\bapt\b|suite|상세\s?주소|나머지\s?주소/],
          ['address-line1', /address.?(line)?.?1|addr1|street|address|주소/],
          ['address-level2', /city|town|suburb|시\s?[\/·]\s?군|도시/],
          ['address-level1', /state|province|region|시\s?[\/·]\s?도/],
          ['country', /country|국가/],
          ['given-name', /first.?name|given.?name/],
          ['family-name', /last.?name|family.?name|surname/],
          ['organization', /company|organi[sz]ation|회사/],
          ['tel', /phone|\btel\b|mobile|휴대|전화/],
          ['name', /full.?name|recipient|\bname\b|받는\s?(분|사람)|이름|성명/]];
        const walletKind = e => {
          if (!(e instanceof HTMLInputElement || e instanceof HTMLSelectElement || e instanceof HTMLTextAreaElement)) return null;
          if (e instanceof HTMLInputElement && !['text', 'email', 'tel', 'number', 'search', ''].includes(e.type)) return null;
          const tokens = (e.getAttribute('autocomplete') || '').toLowerCase().split(/\s+/)
            .filter(t => t && t !== 'on' && t !== 'off' && !/^(section-|shipping|billing|home|work|mobile|fax|pager)/.test(t));
          const token = tokens[tokens.length - 1];
          if (token) return walletKindNames.includes(token) ? (token === 'country-name' ? 'country' : token) : null;
          if (e instanceof HTMLInputElement && e.type === 'email') return 'email';
          const words = [e.name, e.id, e.placeholder, e.getAttribute('aria-label')]
            .concat(Array.from(e.labels || []).map(l => l.textContent)).join(' ').toLowerCase();
          if (/search|query|coupon|promo|captcha|password|user.?name|login/.test(words)) return null;
          const found = walletGuesses.find(guess => guess[1].test(words));
          return found ? found[0] : null;
        };
        const walletShown = e => { const r = e.getBoundingClientRect(); return r.width > 0 && r.height > 0; };
        const walletFields = scope => Array.from((scope || document).querySelectorAll('input, select, textarea'))
          .filter(f => !f.disabled && walletShown(f)).map(field => ({ field, kind: walletKind(field) })).filter(x => x.kind);
        const isCardForm = fields => fields.some(x => x.kind === 'cc-number');
        const isAddressForm = fields => fields.some(x => x.kind === 'street-address' || x.kind === 'address-line1')
          && new Set(fields.filter(x => !x.kind.startsWith('cc-')).map(x => x.kind)).size >= 3;
        const walletScope = e => (e && (e.form || e.closest('form'))) || null;
        """#

    /// `isPasswordField(e)`: a password field, or a text field that has been one, as Chrome's password manager reads a
    /// password the page shows with its own "Show password" (Blink's `HasBeenPasswordField`); the watch notes such
    /// fields in `wasPassword()` as their type changes. `passwordFieldsIn(scope)`: the scope's password fields.
    /// `autocompleteOf(e)`, `isCurrentPassword(e)` and `newPasswordFields(e)`: the fields a new password goes
    /// into when `e` is one of them (design §15). The form's fields marked `new-password`; else, past the
    /// current password (marked so, or named so in its name, id, placeholder or label), the form's other one
    /// or two (a change's new password and its confirmation); else both of a form's two (a sign-up's password
    /// and confirmation) or the last two of three; else a lone field named new. A sign-in's field has none, and nor do
    /// password fields with a field to type in between them (`standApart`): those are one sign-in's several secrets,
    /// such as an organization's ID and password in masked fields before the person's own ID and password.
    /// `madePasswords()` holds the fields that took a password the vault made, until the person types in one.
    static let newPasswordTests = """
        const wasPassword = () => window.__yardletWasPassword || (window.__yardletWasPassword = new WeakSet());
        const isPasswordField = e => e instanceof HTMLInputElement
          && (e.type === 'password' || (wasPassword().has(e) && ['text', 'email', 'tel', ''].includes(e.type)));
        const passwordFieldsIn = scope => Array.from((scope || document).querySelectorAll('input')).filter(isPasswordField);
        const autocompleteOf = e => (e.getAttribute('autocomplete') || '').toLowerCase().split(/\\s+/);
        const fieldWords = e => [e.name, e.id, e.placeholder, e.getAttribute('aria-label')]
          .concat(Array.from(e.labels || []).map(l => l.textContent)).join(' ');
        const isCurrentPassword = e => autocompleteOf(e).includes('current-password')
          || (!autocompleteOf(e).includes('new-password') && /current|old|existing|기존|현재/i.test(fieldWords(e)));
        const passwordFieldsWith = e => passwordFieldsIn(e.form || e.closest('form') || document)
          .filter(f => f === e || (!f.disabled && !f.readOnly && f.getBoundingClientRect().width > 0));
        // Whether a field to type in (shown or holding a value) stands between the first and the last of the password fields.
        const standApart = passwords => {
          if (passwords.length < 2) return false;
          const inputs = Array.from((passwords[0].form || passwords[0].closest('form') || document).querySelectorAll('input'));
          const first = inputs.indexOf(passwords[0]), last = inputs.indexOf(passwords[passwords.length - 1]);
          return inputs.slice(first + 1, Math.max(first + 1, last)).some(f => !isPasswordField(f) && !f.disabled && !f.readOnly
            && ['text', 'email', 'tel', 'number', ''].includes(f.type) && (f.value || f.getBoundingClientRect().width > 0));
        };
        const newPasswordFields = e => {
          if (!isPasswordField(e)) return [];
          const fields = passwordFieldsWith(e);
          const marked = fields.filter(f => autocompleteOf(f).includes('new-password'));
          if (marked.length) return marked.includes(e) ? marked : [];
          if (standApart(fields)) return [];
          const rest = fields.filter(f => !isCurrentPassword(f));
          if (!rest.includes(e)) return [];
          if (rest.length < fields.length) return rest.length <= 2 ? rest : [];
          if (fields.length === 2) return fields;
          if (fields.length === 3) return fields.indexOf(e) > 0 ? fields.slice(1) : [];
          return fields.length === 1 && /new|신규|새/i.test(fieldWords(e)) ? [e] : [];
        };
        const madePasswords = () => window.__yardletMade || (window.__yardletMade = new WeakSet());
        """

    /// Runs in the vault's isolated world of every document of a panel's tab. It listens for the person
    /// submitting a form whose password field they typed into, or that holds a password the vault made
    /// (not one the vault filled from an item), and tells Yardlet through the binding, once per submission; a click
    /// on a button that says it cancels or closes is none, and a field the page shows as text stays a password field.
    /// A page that sends a new password with its own script from a `[role=button]` counts once the password
    /// leaves the page (`inPlace`). It tells when a password field takes or loses the focus, and whether it is an empty new-password
    /// field, for the strong password suggestion. It also looks, at most twice a second while the
    /// page changes, for a one-time code field (told once while it shows) and for a QR code's square on
    /// screen (each element once, ten QR looks a document) and tells Yardlet; no value leaves the page
    /// that way.
    static let watchScript = """
        (() => {
          if (window.__yardletVaultWatch) return;
          window.__yardletVaultWatch = true;
          const send = message => { if (typeof window.__yardletVaultOffer === 'function') window.__yardletVaultOffer(JSON.stringify(message)); };
          \(newPasswordTests)
          \(walletFieldTests)
          const typed = new WeakSet(), typedText = new WeakSet();
          const textTypes = ['text', 'email', 'tel', ''];
          let toldTyped = false;
          addEventListener('input', e => {
            if (!e.isTrusted || !(e.target instanceof HTMLInputElement)) return;
            if (!isPasswordField(e.target)) {
              typedText.add(e.target);
              // A card's number, expiry or security code typed in keeps the page from the agent's scripts (design §18).
              if (!toldTyped && /^cc-(number|csc|exp)/.test(walletKind(e.target) || '')) { toldTyped = true; send({ kind: 'typedSecret' }); }
              return;
            }
            typed.add(e.target);
            if (!toldTyped) { toldTyped = true; send({ kind: 'typedSecret' }); }
            // Once no field of its form holds it: a confirmation emptied alone leaves the new password in.
            if (madePasswords().delete(e.target) && !e.target.value
                && !newPasswordFields(e.target).some(f => f.value && madePasswords().has(f))) send({ kind: 'madeCleared' });
          }, true);
          // A password field the page shows as text ("Show password") stays one (`isPasswordField`).
          new MutationObserver(records => {
            for (const r of records) if (r.target instanceof HTMLInputElement && (r.oldValue || '').toLowerCase() === 'password') wasPassword().add(r.target);
          }).observe(document, { subtree: true, attributes: true, attributeFilter: ['type'], attributeOldValue: true });
          let last = '';
          const tell = message => {
            const payload = JSON.stringify(message);
            if (payload === last) return;
            last = payload;
            send(message);
          };
          // A sign-in that asks for several secrets (an organization's ID in a masked field and its password before the
          // person's own ID and password), told from a change or sign-up form as Chromium's form parser tells them: no
          // field marked new-password, and the password fields stand apart (`standApart`), or none is named as a change's
          // and no two hold the same value (a new password and its confirmation). Its password, the one a change replaces,
          // is the one marked current-password when only one is, else the first after the username, else the last: a
          // sign-in names its account first. The others are kept beside it as secrets.
          const changeNames = /current|old|existing|new|confirm|again|repeat|retype|re-?enter|verify|기존|현재|새|신규|확인|재입력|다시/i;
          const severalSecrets = (fields, passwords) => {
            if (passwords.length < 2 || passwords.some(f => autocompleteOf(f).includes('new-password'))) return null;
            if (!standApart(passwords) && (passwords.some(f => changeNames.test(fieldWords(f)))
                || new Set(passwords.map(f => f.value)).size < passwords.length)) return null;
            const marked = passwords.filter(f => autocompleteOf(f).includes('current-password'));
            const afterUser = passwords.find((f, i) => fields.slice(i ? fields.indexOf(passwords[i - 1]) + 1 : 0, fields.indexOf(f))
              .some(e => textTypes.includes(e.type) && e.value && !isPasswordField(e)));
            const main = marked.length === 1 ? marked[0] : afterUser || passwords[passwords.length - 1];
            return { main, others: passwords.filter(f => f !== main) };
          };
          \(usernameExtractionHelper)
          // What submitting the scope tells: the password field it is about, and the message.
          const reading = scope => {
            const fields = Array.from((scope || document).querySelectorAll('input'));
            const made = fields.find(e => isPasswordField(e) && e.value && madePasswords().has(e));
            // A field the vault filled counts once the person typed another password into it.
            const own = fields.filter(e => isPasswordField(e) && e.value && typed.has(e)
              && !((window.__yardletVault || []).includes(e) && (window.__yardletVaultSecrets || []).includes(e.value)));
            // A sign-in's several secrets, the vault's fills among them once the person typed into one.
            const secrets = !made && own.length
              ? severalSecrets(fields, fields.filter(e => isPasswordField(e) && e.value && (typed.has(e) || shown(e)))) : null;
            // A change form's new password, not the current one typed above it.
            const pass = made || (secrets && secrets.main) || own.find(e => newPasswordFields(e).length) || own[0];
            if (!pass) return null;
            const user = bestUsernameField(fields, fields.indexOf(pass));
            const message = made ? { kind: 'signIn', username: user ? user.value : '', made: '1' }
              : { kind: 'signIn', username: user ? user.value : '', password: pass.value };
            const others = otherFields(pass, user);
            if (others.length) message.fields = JSON.stringify(others);
            // At most three, each with what tells it on a page.
            const kept = (secrets ? secrets.others : []).map(describeField).filter(f => f.id || f.name || f.label).slice(0, 3);
            if (kept.length) message.secrets = JSON.stringify(kept);
            return { pass, message };
          };
          // The sign-in form's other fields, such as an account ID beside the username, as the person typed them or the
          // page or the vault filled them in: text that tells the account, never a code, a captcha, a card's or a
          // password, in the password's form, else in the nearest region holding the password and the username.
          const fieldLabel = e => (Array.from(e.labels || []).map(l => l.textContent).join(' ') || e.getAttribute('aria-label')
            || e.placeholder || '').replace(/\\s+/g, ' ').trim().slice(0, 80);
          const describeField = e => ({ id: e.id || '', name: e.getAttribute('name') || '', label: fieldLabel(e), value: e.value });
          const otherFields = (pass, user) => {
            let region = pass.form || pass.closest('form');
            for (let area = pass.parentElement; !region && user && user.type !== 'hidden' && area; area = area.parentElement) {
              if (area.contains(user)) region = area;
            }
            if (!region || region === document.documentElement || region === document.body) return [];
            return Array.from(region.querySelectorAll('input')).filter(e => e !== user && e.value && e.value !== (user && user.value)
                && !isPasswordField(e)
                && (typedText.has(e) || shown(e))
                && e.value.length <= 200 && (textTypes.includes(e.type) || e.type === 'number') && !isCodeField(e)
                && !otherCodeNames.test(codeFieldWords(e)) && !codeCardNames.test(codeFieldWords(e))
                && !autocompleteOf(e).some(t => /^(cc-|one-time-code|username|email|new-password|current-password)/.test(t)))
              .slice(0, 3).map(describeField);
          };
          // A first step that asks for the username alone (Chrome's username-first flow): Yardlet keeps it for the
          // password step that follows in the tab.
          const usernameStep = scope => {
            const inputs = Array.from((scope || document).querySelectorAll('input'));
            if (inputs.some(e => isPasswordField(e) && shown(e))) return null;
            const named = inputs.filter(e => e.value && typedText.has(e) && shown(e) && textTypes.includes(e.type) && !isCodeField(e)
              && e.getAttribute('role') !== 'searchbox'
              && !/\\b(search|query|filter|find|lookup)\\b|검색|필터|찾기/i.test(codeFieldWords(e))
              && (e.type === 'email' || autocompleteOf(e).some(t => t === 'username' || t === 'email')
                || /user|e-?mail|login|account|아이디|이메일|계정/i.test(fieldWords(e))));
            return named.length === 1 ? named[0].value : null;
          };
          const offer = scope => {
            walletSent(scope);
            const read = reading(scope);
            if (read) return tell(read.message);
            const username = usernameStep(scope);
            if (username) tell({ kind: 'username', username });
          };
          // A card or an address the person sent, for Yardlet to offer saving (design §18): never a card's security
          // code, and not a card the vault filled.
          const walletSent = scope => {
            const fields = walletFields(scope);
            const value = kind => { const x = fields.find(f => f.kind === kind && f.field.value); return x ? x.field.value.trim() : ''; };
            const number = value('cc-number').replace(/[\\s-]/g, '');
            if (isCardForm(fields) && number && !(window.__yardletVaultSecrets || []).includes(number)) {
              const exp = value('cc-exp').match(/(\\d{1,2})\\s*[\\/-]?\\s*(\\d{2,4})$/);
              tell({ kind: 'card', name: value('cc-name'), number, month: exp ? exp[1] : value('cc-exp-month'),
                     year: exp ? exp[2] : value('cc-exp-year') });
            }
            if (isAddressForm(fields)) {
              const values = {};
              for (const x of fields) if (!x.kind.startsWith('cc-') && x.field.value && !values[x.kind]) values[x.kind] = x.field.value.trim();
              tell({ kind: 'address', values: JSON.stringify(values) });
            }
          };
          // A page that sends a new password with its own script from a [role=button] (a dialog changing it in
          // place), as Chrome's dynamic form submission counts a form that goes away: the person's click or key on
          // one after the password, made or typed into a new-password field, in the nearest region holding a filled
          // password field, counts once that field is removed or hidden and no other field shown holds the password
          // (a page that redraws its form after an error keeps it), within 30 seconds and before another click. An
          // emptied field still shown does not count, nor does a button that says it cancels, closes or goes back.
          const shown = e => { if (!e.isConnected) return false; const r = e.getBoundingClientRect(), s = getComputedStyle(e);
            return r.width > 0 && r.height > 0 && s.visibility !== 'hidden'; };
          const dismissing = /\\b(cancel|close|dismiss|back|not now|skip)\\b|취소|닫기|뒤로|이전|나중에|건너뛰기/i;
          // A button that says it cancels, closes or goes back, or is marked disabled, sends nothing.
          const sends = button => button.getAttribute('aria-disabled') !== 'true' && !dismissing.test(
            (button.getAttribute('aria-label') || '') + ' ' + (button instanceof HTMLInputElement ? button.value : button.textContent));
          let sentInPlace = null;
          const inPlace = button => {
            if (!sends(button)) return null;
            for (let area = button.parentElement; area && area !== document.documentElement; area = area.parentElement) {
              if (!passwordFieldsIn(area).some(f => f.value)) continue;
              const read = reading(area);
              if (!read || !(madePasswords().has(read.pass) || newPasswordFields(read.pass).length)
                  || !(read.pass.compareDocumentPosition(button) & Node.DOCUMENT_POSITION_FOLLOWING)) return null;
              return { field: read.pass, value: read.pass.value, message: read.message, until: Date.now() + 30000 };
            }
            return null;
          };
          const sentAway = () => {
            if (!sentInPlace) return;
            const sent = sentInPlace;
            if (Date.now() > sent.until) { sentInPlace = null; return; }
            if (shown(sent.field) || Array.from(document.querySelectorAll('input')).some(f => f.value === sent.value && shown(f))) return;
            sentInPlace = null;
            tell(sent.message);
          };
          addEventListener('submit', e => offer(e.target), true);
          addEventListener('click', e => {
            const target = e.target instanceof Element ? e.target : null;
            const b = target && target.closest('button, input[type=submit]');
            const role = !b && e.isTrusted && target && target.closest('[role=button]');
            sentInPlace = role ? inPlace(role) : null;
            if (b && sends(b)) offer(b.form || b.closest('form'));
          }, true);
          addEventListener('keydown', e => {
            if (e.key === 'Enter' && isPasswordField(e.target))
              offer(e.target.form || e.target.closest('form'));
            const role = e.isTrusted && (e.key === 'Enter' || e.key === ' ') && e.target instanceof Element && e.target.closest('[role=button]');
            if (role) sentInPlace = inPlace(role);
          }, true);
          addEventListener('focusin', e => {
            // An empty field of a card or an address form: Yardlet offers to fill a saved one (design §18).
            const kind = !e.target.value && walletKind(e.target);
            if (kind) {
              const fields = walletFields(walletScope(e.target));
              const which = kind.startsWith('cc-') ? (isCardForm(fields) ? 'card' : '') : (isAddressForm(fields) ? 'address' : '');
              if (which) {
                send({ kind: 'walletFocus', which, page: location.href });
                return; // A wallet field is not also a sign-in field; fall-through would double-report.
              }
            }
            // An empty username/email or password field (design §6.1): the host offers a saved sign-in in a bar. The
            // target has to pass the strict visibility test (size on screen, visibility, display, opacity, and
            // `checkVisibility` where the engine has it) and be neither disabled nor readOnly, so a clicked "Fill"
            // on a readOnly field never reports "no sign-in field to fill". A new-password field, a one-time code
            // field and a search field never send `signInFocus`: they have bars of their own, and a search box
            // dropdown would be wrong.
            const strictVisible = f => {
              if (!(f instanceof Element) || f.disabled || f.readOnly || !f.isConnected) return false;
              const r = f.getBoundingClientRect();
              if (r.width <= 0 || r.height <= 0) return false;
              if (typeof f.checkVisibility === 'function'
                  && !f.checkVisibility({ opacityProperty: true, visibilityProperty: true })) return false;
              const st = getComputedStyle(f);
              return st.visibility !== 'hidden' && st.display !== 'none' && st.opacity !== '0';
            };
            // The account a password step is for, as the page shows it (a step after the username keeps it): a
            // username or email field holding a value, hidden or readOnly too, in the field's form and then in the
            // document, else an account chip's `data-identifier` or `data-email`. Never a password field. The host
            // only uses it to choose among the items it already offers for the page's own site.
            const accountOn = field => {
              const account = v => { v = (v || '').trim(); return v.length <= 254 && !/\\s/.test(v) ? v : ''; };
              const accountName = /^(identifier|user_?name|e-?mail|email_?address|login)$/i;
              const named = f => ['text', 'email', 'tel', 'hidden', ''].includes(f.type)
                && (f.type === 'email' || autocompleteOf(f).some(t => t === 'username' || t === 'email')
                    || accountName.test(f.getAttribute('name') || '') || accountName.test(f.id || ''));
              for (const scope of [field.form || field.closest('form'), document]) {
                if (!scope) continue;
                for (const f of scope.querySelectorAll('input')) {
                  if (f === field || isPasswordField(f) || wasPassword().has(f) || !named(f)) continue;
                  const value = account(f.value);
                  if (value) return value;
                }
              }
              for (const chip of document.querySelectorAll('[data-identifier], [data-email]')) {
                if (chip instanceof HTMLInputElement) continue;
                const value = account(chip.getAttribute('data-identifier')) || account(chip.getAttribute('data-email'));
                if (value) return value;
              }
              return '';
            };
            if (e.target instanceof HTMLInputElement && !e.target.value && strictVisible(e.target)
                && !isCodeField(e.target) && !looksLikeCodeField(e.target)
                && e.target.type !== 'search' && e.target.getAttribute('role') !== 'searchbox') {
              if (isPasswordField(e.target)) {
                // A new-password field goes to the strong-password bar (`passwordFocus`, `isNew`), not the sign-in bar.
                if (!newPasswordFields(e.target).length) {
                  const username = accountOn(e.target);
                  send(username ? { kind: 'signInFocus', step: 'password', page: location.href, username }
                    : { kind: 'signInFocus', step: 'password', page: location.href });
                }
              } else {
                const ac = (e.target.getAttribute('autocomplete') || '').toLowerCase().split(/\\s+/);
                // `one-time-code` on the autocomplete, and known search/filter words in the field's name or label,
                // keep `signInFocus` off; every branch is guarded by `textTypes` so that an input of type checkbox
                // or radio (which a page could still mark `autocomplete="username"`) is never a sign-in field.
                const isSearchy = /\\b(search|query|filter|find|lookup)\\b|검색|필터|찾기/i.test(codeFieldWords(e.target));
                const looksLikeUsername = !ac.includes('one-time-code') && !isSearchy
                  && textTypes.includes(e.target.type)
                  && (e.target.type === 'email'
                      || ac.some(t => t === 'username' || t === 'email')
                      || /user|e\\s?mail|login|account|아이디|이메일|계정/i.test(codeFieldWords(e.target)));
                if (looksLikeUsername) send({ kind: 'signInFocus', step: 'username', page: location.href });
              }
            }
            if (!isPasswordField(e.target)) return;
            const fresh = newPasswordFields(e.target);
            send({ kind: 'passwordFocus', page: location.href,
                   isNew: fresh.length && fresh.every(f => !f.value && !madePasswords().has(f)) ? '1' : '' });
          }, true);
          addEventListener('focusout', e => {
            if (isPasswordField(e.target)) send({ kind: 'passwordBlur', page: location.href });
          }, true);

          \(codeFieldTests)
          const onScreen = r => r.width > 0 && r.height > 0 && r.bottom > 0 && r.right > 0 && r.top < innerHeight && r.left < innerWidth;
          const toldFields = new WeakSet(), seenGraphics = new WeakSet(), seenLinks = new Set();
          let codeField = null, qrLooks = 0, pending = 0;
          const look = () => {
            pending = 0;
            sentAway();
            // Once while a code field shows; again when a later step shows another.
            if (!codeField || !codeField.isConnected || !onScreen(codeField.getBoundingClientRect())) {
              const field = Array.from(document.querySelectorAll('input'))
                .find(e => !toldFields.has(e) && onScreen(e.getBoundingClientRect()) && looksLikeCodeField(e));
              if (field) { codeField = field; toldFields.add(field); send({ kind: 'codeField', page: location.href }); }
            }
            for (const link of document.querySelectorAll('a[href^="otpauth" i]')) {
              if (seenLinks.has(link.href)) continue;
              seenLinks.add(link.href);
              send({ kind: 'setup', page: location.href, text: link.href });
            }
            if (qrLooks >= 10) return;
            let square = false;
            for (const e of document.querySelectorAll('img, canvas, svg')) {
              if (seenGraphics.has(e) || (e.parentElement && e.parentElement.closest('svg'))) continue;
              if (e instanceof HTMLImageElement && !e.complete) { e.addEventListener('load', schedule, { once: true }); continue; }
              const r = e.getBoundingClientRect();
              // Not laid out or not on screen yet: looked at again when it is.
              if (!onScreen(r)) continue;
              seenGraphics.add(e);
              if (r.width >= 96 && r.width <= 640 && Math.abs(r.width - r.height) <= r.width * 0.15) square = true;
            }
            if (square) { qrLooks += 1; send({ kind: 'qr', page: location.href }); }
          };
          const schedule = () => { if (!pending) pending = setTimeout(look, 500); };
          new MutationObserver(schedule).observe(document, { subtree: true, childList: true, attributes: true,
            attributeFilter: ['src', 'class', 'style', 'hidden', 'open'] });
          addEventListener('scroll', schedule, true);
          addEventListener('resize', schedule);
          addEventListener('load', schedule);
          schedule();
        })();
        """

    /// The field the person's fill goes to: the focused field, else the page's first visible password field, else its
    /// first visible username or email field (Apple's `#account_name_text_field` and the like, which a multi-step
    /// sign-in's first page shows while hiding the password field for its next step), else its first one-time code
    /// field. For the code bar (`codeOnly`), the focused code field, else the first code field. A field hidden by
    /// `display: none`, `visibility: hidden`, `opacity: 0` on itself or on an ancestor (via `checkVisibility`), zero
    /// size, `disabled` or `readonly` is not picked, so a page's placeholder for the next step does not stand in for
    /// the one the person sees.
    static func personTarget(codeOnly: Bool) -> String {
        """
        (() => {
          \(codeFieldTests)
          \(usernameFieldTests)
          const visible = e => {
            if (!(e instanceof Element) || e.disabled || e.readOnly) return false;
            if (!e.isConnected) return false;
            const r = e.getBoundingClientRect();
            if (r.width <= 0 || r.height <= 0) return false;
            // checkVisibility (when the engine has it) walks ancestors for visibility/display/opacity; the own-element
            // getComputedStyle check is the fallback for engines that do not, and also keeps the test strict when
            // checkVisibility returns true but the field is still off-screen (handled above).
            if (typeof e.checkVisibility === 'function'
                && !e.checkVisibility({ opacityProperty: true, visibilityProperty: true })) return false;
            const s = getComputedStyle(e);
            return s.visibility !== 'hidden' && s.display !== 'none' && s.opacity !== '0';
          };
          const focused = document.activeElement;
          const inputs = Array.from(document.querySelectorAll('input')).filter(visible);
          if (\(codeOnly)) {
            return isCodeField(focused) ? focused : inputs.find(looksLikeCodeField) || inputs.find(isCodeField) || null;
          }
          if (focused instanceof HTMLInputElement && visible(focused)) return focused;
          return inputs.find(e => e.type === 'password')
            || inputs.find(e => signInTextTypes.includes(e.type) && looksLikeUsername(e))
            || inputs.find(looksLikeCodeField) || null;
        })()
        """
    }

    /// `bestUsernameField(fields, beforeIndex)`: the best username field among `fields`, before position
    /// `beforeIndex` (the password's index in the array).  Returns the element, or null.  Uses richer
    /// filtering when the calling context has `isCodeField`, `walletKind` etc. (the watch script does;
    /// `newPasswordContext` does not).  Both `reading(scope)` and `newPasswordContext` call it, keeping
    /// the exclusion and priority logic in one place.
    static let usernameExtractionHelper = #"""
        const bestUsernameField = (fields, beforeIndex) => {
          const tt = ['text', 'email', 'tel', ''];
          const explicit = fields.find(e => (tt.includes(e.type) || e.type === 'hidden')
            && autocompleteOf(e).includes('username') && e.value);
          if (explicit) return explicit;
          if (beforeIndex < 0) return null;
          const uw = typeof codeFieldWords === 'function' ? codeFieldWords
            : (e => ' ' + [e.name, e.id, e.placeholder, e.getAttribute('aria-label')]
               .concat(Array.from(e.labels || []).map(l => l.textContent)).join(' ')
               .replace(/(\p{Ll})(\p{Lu})/gu, '$1 $2').toLowerCase().replace(/[^\p{L}\p{N}]+/gu, ' ') + ' ');
          const nonAccountAC = /^(one-time-code|cc-|given-name|family-name|additional-name|nickname|organization|postal-code|street-address|address-|country|country-name|bday|sex|new-password|current-password|transaction-)/;
          const nameAC = /^(name|tel)$/;
          const searchWords = /\b(search|query|filter|find|lookup)\b|검색|필터|찾기/i;
          const candidates = fields.slice(0, beforeIndex).reverse().filter(e => {
            if (!tt.includes(e.type) || !e.value || isPasswordField(e)) return false;
            const r = e.getBoundingClientRect(), s = getComputedStyle(e);
            if (r.width <= 0 || r.height <= 0 || s.visibility === 'hidden' || s.display === 'none' || s.opacity === '0') return false;
            const ac = autocompleteOf(e);
            if (ac.some(t => nonAccountAC.test(t) || nameAC.test(t))) return false;
            if (typeof isCodeField === 'function' && isCodeField(e)) return false;
            const w = uw(e);
            if (typeof otherCodeNames !== 'undefined' && otherCodeNames.test(w)) return false;
            if (e.type === 'search' || e.getAttribute('role') === 'searchbox' || searchWords.test(w)) return false;
            if (typeof walletKind === 'function' && walletKind(e)) return false;
            return true;
          });
          if (!candidates.length) return null;
          const emailF = candidates.find(e => e.type === 'email' || autocompleteOf(e).some(t => t === 'email'));
          if (emailF) return emailF;
          const usernameP = /user|e\s?mail|login|account|아이디|이메일|계정/i;
          const named = candidates.find(e => usernameP.test(uw(e)));
          return named || candidates[0];
        };
    """#

    /// Helpers that tell a sign-in's username or email field from its id, name, placeholder, title, `<label>` text,
    /// `aria-label` and `aria-labelledby` targets, and `autocomplete`. `personTarget`, `personFieldKind` and the
    /// fill function share them so every side picks the same field; a change in one of the tests cannot leave the
    /// others looking at a different field. The word pattern uses `e\s?mail` because `fieldWords` folds every non-letter,
    /// non-digit character (including the hyphen in "e-mail") to a space, so `e-?mail` would never match.
    static let usernameFieldTests = #"""
        const signInTextTypes = ['text', 'email', 'tel', 'url', ''];
        const autocompleteOf = e => (e.getAttribute('autocomplete') || '').toLowerCase().split(/\s+/);
        const usernameWords = /user|e\s?mail|login|account|아이디|이메일|계정/i;
        // The field's words from the same sources as `codeFieldWords`, including its <label> text and the elements
        // named in `aria-labelledby`: a field whose only username-ish marker is a <label> would be skipped without this.
        const signInFieldWords = e => ' ' + [e.name, e.id, e.placeholder, e.title, e.getAttribute('aria-label')]
          .concat((e.getAttribute('aria-labelledby') || '').split(/\s+/).map(id => id && document.getElementById(id)))
          .concat(Array.from(e.labels || []))
          .map(p => (p instanceof Element ? p.textContent : p) || '').join(' ')
          .replace(/(\p{Ll})(\p{Lu})/gu, '$1 $2').toLowerCase().replace(/[^\p{L}\p{N}]+/gu, ' ') + ' ';
        // A non-text input (`<input type="checkbox" autocomplete="username">` and the like) is never a sign-in field,
        // so the shared helper guards every branch with `signInTextTypes.includes(e.type)` — including the autocomplete
        // and `type === 'email'` branches, which would otherwise let a non-text input through.
        const looksLikeUsername = e => signInTextTypes.includes(e.type) && (
          e.type === 'email'
          || autocompleteOf(e).some(t => t === 'username' || t === 'email')
          || usernameWords.test(signInFieldWords(e))
        );
        """#

    /// What the person's fill from the key button would put into the page (design §16), by its target field
    /// (`personTarget`): `code` for a field that looks like a one-time code field, `signIn` for a password field, a
    /// username or email field, or another field of a form with a password field; nothing for a page with no field or
    /// a field that says neither, where the list offers every item. The field may be in a frame the page's items with
    /// `sites` could fill (`fillFrames`).
    static func personFieldKind(_ cdp: any BrowserAgentCDP, sites: [String]? = nil, timeout: Duration) async -> VaultPickerKind? {
        let kind = """
            function() {
              \(codeFieldTests)
              \(usernameFieldTests)
              const target = this;
              if (!(target instanceof HTMLInputElement)) return '';
              if (looksLikeCodeField(target)) return 'code';
              const autocomplete = autocompleteOf(target);
              const visible = e => {
                if (!(e instanceof Element) || e.disabled || e.readOnly) return false;
                if (!e.isConnected) return false;
                const r = e.getBoundingClientRect();
                if (r.width <= 0 || r.height <= 0) return false;
                if (typeof e.checkVisibility === 'function'
                    && !e.checkVisibility({ opacityProperty: true, visibilityProperty: true })) return false;
                const s = getComputedStyle(e);
                return s.visibility !== 'hidden' && s.display !== 'none' && s.opacity !== '0';
              };
              const scope = target.form || target.closest('form') || document;
              // A text/email field with a username-shaped name (Apple's `#account_name_text_field`) names a sign-in, even
              // when the page hides the password field for its next step. `looksLikeUsername` and `signInFieldWords`
              // share the helpers above, so this side sees the same field the person's fill does.
              const signIn = target.type === 'password' || (window.__yardletWasPassword || new WeakSet()).has(target)
                || target.type === 'email' || autocomplete.some(t => ['username', 'email', 'current-password'].includes(t))
                || (signInTextTypes.includes(target.type) && looksLikeUsername(target))
                || (!isCodeField(target) && Array.from(scope.querySelectorAll('input[type=password]')).some(visible));
              return signIn ? 'signIn' : '';
            }
            """
        guard let frames = try? await fillFrames(cdp, sites: sites, timeout: timeout),
              let field = await personField(cdp, in: frames, target: personTarget(codeOnly: false), timeout: timeout),
              let found = try? await cdp.send("Runtime.callFunctionOn", [
                  "functionDeclaration": .string(kind), "objectId": .string(field.objectID), "returnByValue": .bool(true)
              ], session: field.frame.frame.session, timeout: timeout) else { return nil }
        switch found["result"]?["value"]?.stringValue {
        case "code": return .code
        case "signIn": return .signIn
        default: return nil
        }
    }

    /// The person's fill with the target field as `this`: the code into a code field when the item has
    /// one, else the sign-in into the field's form.
    static let personFillFunction = """
        function(username, password, code, origin, fields, secrets) {
          \(codeFieldTests)
          const kind = typeof code === 'string' && (looksLikeCodeField(this) || (isCodeField(this) && typeof password !== 'string'))
            ? 'one_time_code' : 'login';
          return (\(BrowserAgentTools.fillFunction)).call(this, kind, username, password, code, origin, fields, secrets);
        }
        """

    /// The value the person typed in the page's username field, for "Add to Password Manager…": the field marked so,
    /// else the text before the last password field (a sign-in may ask for an organization's secrets before the
    /// person's own ID).
    static let typedUsername = """
        (() => {
          const textTypes = ['text', 'email', 'tel', ''];
          const fields = Array.from(document.querySelectorAll('input'));
          const pass = fields.filter(e => e.type === 'password').pop();
          const explicit = fields.find(e => (textTypes.includes(e.type) || e.type === 'hidden')
            && (e.autocomplete || '').toLowerCase().split(/\\s+/).includes('username') && e.value);
          if (explicit) return explicit.value;
          if (!pass) return '';
          const nonAccountAC = /^(one-time-code|cc-|given-name|family-name|name|additional-name|nickname|organization|tel|postal-code|street-address|address-|country|country-name|bday|sex|new-password|current-password|transaction-)/;
          const searchWords = /\\b(search|query|filter|find|lookup)\\b|검색|필터|찾기/i;
          const words = e => ' ' + [e.name, e.id, e.placeholder, e.getAttribute('aria-label')].join(' ')
            .replace(/(\\p{Ll})(\\p{Lu})/gu, '$1 $2').toLowerCase().replace(/[^\\p{L}\\p{N}]+/gu, ' ') + ' ';
          const candidates = fields.slice(0, fields.indexOf(pass)).reverse().filter(e => {
            if (!textTypes.includes(e.type) || !e.value || e.type === 'password') return false;
            const r = e.getBoundingClientRect(), s = getComputedStyle(e);
            if (r.width <= 0 || r.height <= 0 || s.visibility === 'hidden' || s.display === 'none' || s.opacity === '0') return false;
            const ac = (e.autocomplete || '').toLowerCase().split(/\\s+/);
            if (ac.some(t => nonAccountAC.test(t))) return false;
            if (e.type === 'search' || e.getAttribute('role') === 'searchbox' || searchWords.test(words(e))) return false;
            return true;
          });
          if (!candidates.length) return '';
          const emailF = candidates.find(e => e.type === 'email' || (e.autocomplete || '').toLowerCase().split(/\\s+/).includes('email'));
          if (emailF) return emailF.value;
          const usernameP = /user|e\\s?mail|login|account|아이디|이메일|계정/i;
          const named = candidates.find(e => usernameP.test(words(e)));
          return (named || candidates[0]).value;
        })()
        """

    /// The field the person's strong password goes to: the focused password field, else the page's first
    /// new-password field.
    static let newPasswordTarget = """
        (() => {
          \(newPasswordTests)
          const focused = document.activeElement;
          if (focused instanceof HTMLInputElement && focused.type === 'password') return focused;
          return Array.from(document.querySelectorAll('input[type=password]'))
            .find(e => newPasswordFields(e).length && e.getBoundingClientRect().width > 0) || null;
        })()
        """

    /// With a password field as `this`: what a password made for it must meet (the site's `passwordrules`,
    /// the field's `minlength` and `maxlength`) and the username in its form, which the saved item takes.
    static let newPasswordContext = """
        function() {
          \(newPasswordTests)
          \(usernameExtractionHelper)
          const target = this;
          if (!(target instanceof HTMLInputElement) || target.type !== 'password') return { isPassword: false };
          const inputs = Array.from((target.form || target.closest('form') || document).querySelectorAll('input'));
          const first = newPasswordFields(target)[0] || target;
          const user = bestUsernameField(inputs, inputs.indexOf(first));
          return { isPassword: true, rules: target.getAttribute('passwordrules') || '', minLength: target.minLength,
                   maxLength: target.maxLength, username: user ? user.value.trim() : '' };
        }
        """

    /// The person's field for a strong password, in the vault's world of its document: the field's object, bound to
    /// that document, the document as the browser reports it, what the password must meet and the form's username; nil
    /// when the page has no password field. The new item keeps the main frame's site, so with `suffixes` the field may
    /// also be in a frame on that site (`fillFrames`).
    static func newPasswordField(_ cdp: any BrowserAgentCDP, suffixes: PublicSuffixList? = nil,
                                 timeout: Duration = .seconds(10)) async
        -> (objectID: String, frame: VaultFillFrame, context: JSONValue)? {
        guard let all = try? await frames(cdp, sessions: suffixes == nil ? [] : nil, timeout: timeout) else { return nil }
        let site = all.first.flatMap { main in suffixes.flatMap { VaultSite.suggestion(for: main.origin, suffixes: $0) } }
        guard let field = await personField(cdp, in: fillFrames(of: all, sites: site.map { [$0] }), target: newPasswordTarget,
                                            timeout: timeout),
              let context = try? await cdp.send("Runtime.callFunctionOn", [
                  "functionDeclaration": .string(newPasswordContext), "objectId": .string(field.objectID),
                  "returnByValue": .bool(true)
              ], session: field.frame.frame.session, timeout: timeout),
              context["result"]?["value"]?["isPassword"]?.boolValue == true else { return nil }
        return (field.objectID, field.frame, context["result"]?["value"] ?? .null)
    }

    /// What a fill of a made password did: it went in; nothing went in for sure (the page moved on first, or the fill
    /// found no password field); or the page gave no answer (the call timed out or its script broke off), so the
    /// field may hold it.
    enum NewPasswordFill { case filled, nothing, unanswered }

    /// Puts a password the vault made into the field and its confirmation, as `fillForPerson` puts a saved one: only
    /// into the document of `frame`, recorded on the tab before it goes in, and taken back only when nothing went in.
    static func fillNewPassword(_ cdp: any BrowserAgentCDP, frame: VaultFillFrame, fills: BrowserVaultFills,
                                into objectID: String, password: String, timeout: Duration = .seconds(10)) async -> NewPasswordFill {
        guard (try? await mainFrame(cdp, timeout: timeout))?.loaderID == frame.pageLoaderID else { return .nothing }
        let record = BrowserAgentVaultFill(loaderID: frame.pageLoaderID, eventMark: cdp.eventLogMark, frame: frame.recordedPlace)
        fills.record(record)
        let filled = try? await cdp.send("Runtime.callFunctionOn", [
            "functionDeclaration": .string(BrowserAgentTools.fillFunction), "objectId": .string(objectID),
            "arguments": .array([.string(VaultFillKind.newPassword.rawValue), .null, .string(password), .null,
                                 .string(frame.frame.origin)].map { .object(["value": $0]) }),
            "returnByValue": .bool(true)
        ], session: frame.frame.session, timeout: timeout)
        let answer = filled?["result"]?["value"]
        guard answer?["kinds"] != nil else {
            // The fill says why it put nothing in; with no answer the page may hold the value.
            guard answer?["error"] != nil else { return .unanswered }
            fills.withdraw(record)
            return .nothing
        }
        if let now = try? await mainFrame(cdp, timeout: timeout), now.loaderID != frame.pageLoaderID {
            // The page went on to another document of its own as the fill went in; it may hold the value too.
            fills.record(BrowserAgentVaultFill(loaderID: now.loaderID, eventMark: record.eventMark))
        }
        return .filled
    }

    /// What a fill put in that is secret (`fillFunction`'s kinds): a password, a sign-in's other secret, a code.
    static let secretKinds: Set<String> = ["password", "secret_field", "one_time_code"]

    /// An item's other fields as the fill function takes them.
    static func json(_ fields: [VaultFormField]?) -> JSONValue {
        guard let fields, !fields.isEmpty else { return .null }
        return .array(fields.map { .object(["id": .string($0.id), "name": .string($0.name), "label": .string($0.label),
                                             "value": .string($0.value)]) })
    }

    /// The person's fill of an address or a card (design §18), in the vault's world: into the empty fields of the form
    /// of the focused field, else of the page, each by its kind (`values` by `autocomplete` name). A select takes the
    /// option of that value or text; an expiry takes the length its field asks for. A card's fields and values are kept
    /// in the vault's world as a password's are, for snapshots to leave out (`secretElements`). Nothing goes into a
    /// document of another origin than the one the values were given for.
    static let walletFillFunction = """
        function(values, secret, origin) {
          \(walletFieldTests)
          if (location.origin !== origin) return { error: 'moved' };
          const card = Object.keys(values).some(k => k.startsWith('cc-'));
          const focused = document.activeElement;
          const fields = walletFields(walletKind(focused) ? walletScope(focused) : null)
            .filter(x => x.kind.startsWith('cc-') === card && x.kind !== 'cc-csc');
          const lower = v => String(v).trim().toLowerCase();
          const put = (e, v) => {
            e.focus();
            if (e instanceof HTMLSelectElement) {
              const wanted = lower(v), bare = wanted.replace(/^0/, '');
              const options = Array.from(e.options);
              const option = options.find(o => lower(o.value) === wanted || lower(o.text) === wanted)
                || options.find(o => lower(o.value).replace(/^0/, '') === bare || lower(o.value) === wanted.slice(-2)
                  || (wanted.length > 1 && lower(o.text).startsWith(wanted)));
              if (!option) return false;
              Object.getOwnPropertyDescriptor(HTMLSelectElement.prototype, 'value').set.call(e, option.value);
            } else {
              if (e.value) return false;
              const proto = e instanceof HTMLTextAreaElement ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;
              Object.getOwnPropertyDescriptor(proto, 'value').set.call(e, v);
              e.dispatchEvent(new InputEvent('input', { bubbles: true, inputType: 'insertReplacementText' }));
            }
            e.dispatchEvent(new Event('change', { bubbles: true }));
            return true;
          };
          const shaped = (e, kind, v) => {
            if (kind === 'cc-exp') {
              const [month, year] = v.split('/'), long = values['cc-exp-year'] || '';
              if (e.maxLength === 4 || /mmyy/i.test(e.placeholder || '')) return month + year;
              if (e.maxLength >= 7 || /yyyy/i.test(e.placeholder || '')) return month + '/' + long;
              return v;
            }
            if (kind === 'cc-exp-year' && e instanceof HTMLInputElement && e.maxLength === 2) return v.slice(-2);
            if (kind === 'street-address' && !(e instanceof HTMLTextAreaElement)) return v.split('\\n').join(' ');
            return v;
          };
          const secrets = [], kinds = [];
          for (const x of fields) {
            const v = values[x.kind];
            if (typeof v !== 'string' || !v || kinds.includes(x.kind)) continue;
            if (!put(x.field, shaped(x.field, x.kind, v))) continue;
            kinds.push(x.kind);
            if (secret && x.kind !== 'cc-name') secrets.push(x.field);
          }
          if (secret && secrets.length) {
            window.__yardletVault = (window.__yardletVault || []).concat(secrets);
            window.__yardletVaultSecrets = (window.__yardletVaultSecrets || []).concat(Object.values(values).filter(v => v.length >= 4));
          }
          return { kinds };
        }
        """

    /// Fills an address or a card for the person into the document of `frame` (`walletFillFunction`): a card is recorded
    /// on the tab before it goes in, as a password is, and taken back when nothing went in. The kinds filled, or nil.
    static func fillWallet(_ cdp: any BrowserAgentCDP, frame: (id: String, loaderID: String, origin: String),
                           fills: BrowserVaultFills, values: [String: String], secret: Bool,
                           timeout: Duration = .seconds(10)) async -> [String]? {
        guard let context = try? await vaultWorld(cdp, frame: frame.id, timeout: timeout),
              (try? await mainFrame(cdp, timeout: timeout))?.loaderID == frame.loaderID else { return nil }
        let record = BrowserAgentVaultFill(loaderID: frame.loaderID, eventMark: cdp.eventLogMark)
        if secret { fills.record(record) }
        let filled = try? await cdp.send("Runtime.callFunctionOn", [
            "functionDeclaration": .string(walletFillFunction), "executionContextId": .integer(context),
            "arguments": .array([.object(["value": .object(values.mapValues(JSONValue.string))]),
                                 .object(["value": .bool(secret)]), .object(["value": .string(frame.origin)])]),
            "returnByValue": .bool(true)
        ], timeout: timeout)
        let answer = filled?["result"]?["value"]
        let kinds = answer?["kinds"]?.arrayValue?.compactMap(\.stringValue)
        // Taken back only when the fill said it put nothing in.
        if secret, answer?["error"] != nil || kinds?.isEmpty == true { fills.withdraw(record) }
        return kinds
    }

    /// The tab's main frame: its ID, the document it shows and its origin, as the browser reports them.
    static func mainFrame(_ cdp: any BrowserAgentCDP, timeout: Duration) async throws
        -> (id: String, loaderID: String, origin: String) {
        let tree = try await cdp.send("Page.getFrameTree", [:], timeout: timeout)
        let frame = tree["frameTree"]?["frame"]
        let origin = securityOrigin(of: frame) ?? frame?["url"]?.stringValue.flatMap(VaultSite.origin(of:)) ?? ""
        return (frame?["id"]?.stringValue ?? "", frame?["loaderId"]?.stringValue ?? "", origin)
    }

    /// A frame's origin as the browser reports it, nil for an opaque one: a sandboxed frame or a `data:` document reads
    /// `null`, `://` or nothing, which is no site's page.
    static func securityOrigin(of frame: JSONValue?) -> String? {
        frame?["securityOrigin"]?.stringValue.flatMap { VaultSite.origin(of: $0) == nil ? nil : $0 }
    }

    /// The tab's frames as the browser reports them, the main frame first and the rest in the order of its tree: the
    /// frames of the tab's own process, then those of each frame session (`frameSessions`) with the frames of its
    /// process, or of `sessions` alone. A frame session's root frame (an out-of-process iframe, OOPIF) carries no
    /// `parentId` in its own tree, so its parent is read from the session it attached from (`BrowserFrameSession.parent`):
    /// first by looking up the OOPIF's id in the parent session's `Page.getFrameTree` (Chromium includes `RemoteFrame`
    /// placeholders there for most cases), and, when the parent tree omits it (one architecture may leave remote
    /// frames out of `childFrames`), by `DOM.getFrameOwner` + `DOM.getDocument` on the parent session to walk the DOM up
    /// to the owning `document` node's `frameId`. If both fail the frame is left out, so a fill never crosses an unknown
    /// link (fail-closed). A frame session that does not answer is left out with its frames. Throws when the tab's own
    /// tree cannot be read.
    static func frames(_ cdp: any BrowserAgentCDP, sessions: [String]? = nil, timeout: Duration) async throws -> [VaultFrame] {
        let attached = cdp.frameSessions
        let remote = Set(attached.map(\.frameID))
        // Duplicate session ids should not arise from the client, but a replay or a retry could; keep the latest so
        // the lookup stays total and sidesteps the `uniqueKeysWithValues` precondition trap.
        let sessionsByID = Dictionary(attached.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        let order: [String?] = [nil] + (sessions ?? attached.map(\.id)).map(Optional.some)
        var trees: [String?: JSONValue] = [:]
        for session in order {
            do {
                let tree = try await cdp.send("Page.getFrameTree", [:], session: session,
                                              timeout: session == nil ? timeout : min(timeout, .seconds(5)))
                trees[session] = tree
            } catch {
                if session == nil { throw error }
                continue
            }
        }
        // Finds the OOPIF's parent frame id without talking to the browser first: walks the parent session's tree for a
        // node whose `childFrames` holds the OOPIF's own frameId, and returns the containing frame's id.
        func parentFrameIDInTree(of frameID: String, parentSession: String?) -> String? {
            guard let tree = trees[parentSession], let root = tree["frameTree"] else { return nil }
            var pending: [JSONValue] = [root]
            while !pending.isEmpty {
                let node = pending.removeFirst()
                let currentID = node["frame"]?["id"]?.stringValue
                for child in node["childFrames"]?.arrayValue ?? [] {
                    if child["frame"]?["id"]?.stringValue == frameID { return currentID }
                    pending.append(child)
                }
            }
            return nil
        }
        // Fallback for Chromium builds whose `Page.getFrameTree` omits remote frames from `childFrames`: reads the
        // iframe element that owns the OOPIF on the parent session (`DOM.getFrameOwner`), then walks the parent's DOM
        // from `DOM.getDocument` down to that element and returns the enclosing document's frame id. No nesting level
        // is skipped — an iframe in a deeper local frame resolves to that local frame, not to the main — and no
        // "unknown nesting falls back to the containing document" step: when the engine omits a nested frame's id,
        // the branch resolves to `nil` and the OOPIF is dropped (fail-closed), so a cross-site middle hop cannot be
        // skipped over by mistake. `pierce: true` is what makes Chromium include `contentDocument` and `shadowRoots`
        // in the returned tree.
        func parentFrameIDByDOM(of frameID: String, parentSession: String?) async -> String? {
            let wait = min(timeout, .seconds(5))
            guard let owner = try? await cdp.send("DOM.getFrameOwner", ["frameId": .string(frameID)],
                                                  session: parentSession, timeout: wait),
                  let backendNodeID = owner["backendNodeId"]?.integerValue,
                  let document = try? await cdp.send("DOM.getDocument",
                                                     ["depth": .integer(-1), "pierce": .bool(true)],
                                                     session: parentSession, timeout: wait),
                  let root = document["root"] else { return nil }
            // Chromium's `DOM.Node` carries `frameId` on the owning `<iframe>` element (naming the subframe it hosts),
            // not on the `#document` node, so `contentDoc["frameId"]` is usually absent; the iframe element's own
            // `frameId` is the only reliable source. Passing `nil` down keeps a frame whose id cannot be read out of
            // the fillable list, which is what makes this fail-closed.
            func search(_ node: JSONValue, docFrameID: String?) -> String? {
                if node["backendNodeId"]?.integerValue == backendNodeID { return docFrameID }
                for child in node["children"]?.arrayValue ?? [] {
                    if let found = search(child, docFrameID: docFrameID) { return found }
                }
                // Open shadow roots that `pierce: true` reveals: a node in a shadow tree belongs to the same frame as
                // its host, so the same `docFrameID` carries down.
                for root in node["shadowRoots"]?.arrayValue ?? [] {
                    if let found = search(root, docFrameID: docFrameID) { return found }
                }
                if let contentDoc = node["contentDocument"] {
                    // The iframe element names its subframe's id; fall back to the document node's `frameId` for
                    // engines that place it there instead, but NEVER to the containing document's id: a nested
                    // frame whose id cannot be read stays `nil` so the OOPIF is dropped.
                    let nested = node["frameId"]?.stringValue ?? contentDoc["frameId"]?.stringValue
                    if let found = search(contentDoc, docFrameID: nested) { return found }
                }
                return nil
            }
            // The root `#document` node has no `frameId` in Chromium's CDP output, so seed from the parent session's
            // frameTree (`attached.parent`'s own root frame id); every nested frame reads its id from the owning
            // iframe element along the way.
            let rootFrameID = trees[parentSession]?["frameTree"]?["frame"]?["id"]?.stringValue
                ?? root["frameId"]?.stringValue
            return search(root, docFrameID: rootFrameID)
        }
        var frames: [VaultFrame] = []
        for session in order {
            guard let tree = trees[session] else { continue }
            var pending = tree["frameTree"].map { [$0] } ?? []
            var isRoot = true
            while !pending.isEmpty {
                let node = pending.removeFirst()
                defer { isRoot = false }
                // A frame from another site is read on its own session.
                guard let frame = node["frame"], let id = frame["id"]?.stringValue, isRoot || !remote.contains(id) else { continue }
                let main = session == nil && isRoot
                // Only the main frame's origin falls back to its address: a frame's opaque origin stays one.
                let origin = securityOrigin(of: frame) ?? (main ? frame["url"]?.stringValue.flatMap(VaultSite.origin(of:)) : nil) ?? ""
                // An OOPIF session's own root has no `parentId` in its tree; its parent frame lives in the session it
                // attached from. The main frame has no parent; a frame below the session's root carries its own `parentId`.
                let parentID: String?
                if main {
                    parentID = nil
                } else if isRoot, let session, let attached = sessionsByID[session] {
                    // Fail-closed: an OOPIF whose parent cannot be resolved stays out, so `fillFrames` (which reads the
                    // chain by `parentID`) can never place a fill into it.
                    var resolved = parentFrameIDInTree(of: attached.frameID, parentSession: attached.parent)
                    if resolved == nil {
                        resolved = await parentFrameIDByDOM(of: attached.frameID, parentSession: attached.parent)
                    }
                    if resolved == nil { resolved = frame["parentId"]?.stringValue }
                    guard let resolved else { continue }
                    parentID = resolved
                } else {
                    parentID = frame["parentId"]?.stringValue
                }
                frames.append(VaultFrame(id: id, parentID: parentID,
                                         loaderID: frame["loaderId"]?.stringValue ?? "", origin: origin,
                                         url: (frame["url"]?.stringValue ?? "") + (frame["urlFragment"]?.stringValue ?? ""),
                                         session: session))
                pending += node["childFrames"]?.arrayValue ?? []
            }
            // Without the tab's own frame first, a frame below it would pass for the main frame.
            guard !frames.isEmpty else { throw BrowserAgentToolError("The browser did not describe the page.") }
        }
        return frames
    }

    /// The sessions from the tab's own to `session`, each frame session after the one it was attached from: the
    /// sessions that answer for the frames around a frame on `session`.
    static func sessions(to session: String?, in cdp: any BrowserAgentCDP) -> [String] {
        var chain: [String] = []
        var current = session
        while let id = current, chain.count < 32, !chain.contains(id) {
            chain.insert(id, at: 0)
            current = cdp.frameSessions.first { $0.id == id }?.parent
        }
        return chain
    }

    /// The origins of the frames around `frame`, from the one that holds it to the tab's main frame (`frames.first`):
    /// empty for the main frame, nil when a frame on the way is not among `frames` or the way does not reach the main
    /// frame.
    static func origins(around frame: VaultFrame, in frames: [VaultFrame]) -> [String]? {
        guard let main = frames.first else { return nil }
        var around: [String] = []
        var current = frame
        while current.place != main.place {
            guard around.count < 32, let parentID = current.parentID,
                  let parent = frames.first(where: { $0.id == parentID }) else { return nil }
            around.append(parent.origin)
            current = parent
        }
        return around
    }

    /// The documents a fill of an item with `sites` may go into (design §6.2): the tab's main frame's, then each frame's
    /// whose origin and those of the frames around it are pages of the sites. `sites` nil gives the main frame alone.
    static func fillFrames(_ cdp: any BrowserAgentCDP, sites: [String]?, timeout: Duration) async throws -> [VaultFillFrame] {
        fillFrames(of: try await frames(cdp, sessions: sites == nil ? [] : nil, timeout: timeout), sites: sites)
    }

    /// `fillFrames` of the tab's `frames`.
    static func fillFrames(of all: [VaultFrame], sites: [String]?) -> [VaultFillFrame] {
        guard let main = all.first else { return [] }
        let framed = all.dropFirst().compactMap { frame -> VaultFillFrame? in
            guard let sites, let around = origins(around: frame, in: all),
                  VaultSite.matches(sites, origins: [frame.origin] + around) else { return nil }
            return VaultFillFrame(frame: frame, framedBy: around, pageLoaderID: main.loaderID)
        }
        return [VaultFillFrame(frame: main, framedBy: [], pageLoaderID: main.loaderID)] + framed
    }

    /// The field a person's fill goes to, among `frames` (`fillFrames`): the main frame's `target` (an expression that
    /// gives the field or null, such as `personTarget`), else that of the frame the page's keyboard focus is in, else
    /// that of the first frame of the main frame's own origin with one, else that of the first trusted same-site
    /// subframe with one. `frames` passes only subframes whose own origin and the origins around them are pages of
    /// one saved item's sites (`fillFrames` enforces this), so once the person picks an item from the key button a
    /// same-site subframe (such as Apple's `idmsa.apple.com` inside `account.apple.com`) may take the fill even without
    /// the focus in it; a cross-site iframe never enters `frames` and so can never take a fill. The field's object is
    /// bound to its frame's vault world.
    static func personField(_ cdp: any BrowserAgentCDP, in frames: [VaultFillFrame], target: String,
                            timeout: Duration) async -> (frame: VaultFillFrame, objectID: String)? {
        var sameOrigin: (frame: VaultFillFrame, objectID: String)?
        var trustedSameSite: (frame: VaultFillFrame, objectID: String)?
        for frame in frames {
            guard let context = try? await vaultWorld(cdp, frame: frame.frame.id, session: frame.frame.session, timeout: timeout),
                  let field = try? await cdp.send("Runtime.evaluate", [
                      "expression": .string(target), "contextId": .integer(context)
                  ], session: frame.frame.session, timeout: timeout),
                  let objectID = field["result"]?["objectId"]?.stringValue else { continue }
            if frame.isMain { return (frame, objectID) }
            if await holdsFocus(frame.frame, in: frames.map(\.frame), cdp: cdp, timeout: timeout) { return (frame, objectID) }
            if sameOrigin == nil, frame.frame.origin == frames.first?.frame.origin { sameOrigin = (frame, objectID) }
            // A subframe the item's sites may fill (`fillFrames`) is same-site end-to-end; the person already picked
            // this site's item, so Yardlet fills its field without a click into the iframe first.
            if trustedSameSite == nil { trustedSameSite = (frame, objectID) }
        }
        return sameOrigin ?? trustedSameSite
    }

    /// Whether the page's keyboard focus is in `frame`'s document: from the main frame down, each document's focused
    /// element is the iframe that holds the next one, as the browser reports the iframe (`DOM.getFrameOwner`).
    static func holdsFocus(_ frame: VaultFrame, in frames: [VaultFrame], cdp: any BrowserAgentCDP,
                           timeout: Duration) async -> Bool {
        var child = frame
        for _ in 0..<32 {
            guard let parentID = child.parentID else { return child.place == frames.first?.place }
            guard let parent = frames.first(where: { $0.id == parentID }),
                  let owner = try? await cdp.send("DOM.getFrameOwner", ["frameId": .string(child.id)], session: parent.session,
                                                  timeout: timeout)["backendNodeId"]?.integerValue,
                  let context = try? await vaultWorld(cdp, frame: parent.id, session: parent.session, timeout: timeout),
                  let focused = try? await cdp.send("Runtime.evaluate", [
                      "expression": .string("document.activeElement"), "contextId": .integer(context)
                  ], session: parent.session, timeout: timeout)["result"]?["objectId"]?.stringValue,
                  let node = try? await cdp.send("DOM.describeNode", ["objectId": .string(focused)], session: parent.session,
                                                 timeout: timeout)["node"]?["backendNodeId"]?.integerValue,
                  node == owner else { return false }
            child = parent
        }
        return false
    }

    /// Whether a frame the vault was to fill (`fillFrames`) still shows its document, of the same origin, among the same
    /// frames around it; true for the main frame, whose document the caller checks.
    static func stillShows(_ frame: VaultFillFrame, on cdp: any BrowserAgentCDP, timeout: Duration) async -> Bool {
        guard !frame.isMain else { return true }
        guard let all = try? await frames(cdp, sessions: sessions(to: frame.frame.session, in: cdp), timeout: timeout),
              all.first?.loaderID == frame.pageLoaderID,
              let now = all.first(where: { $0.place == frame.frame.place }) else { return false }
        return now.loaderID == frame.frame.loaderID && now.origin == frame.frame.origin
            && origins(around: now, in: all) == frame.framedBy
    }

    /// Whether the tab's main frame still shows `page`, the document a watch report named: a report the document sent
    /// as the tab left it arrives after the move, and its bar would stay over the next page.
    static func shows(_ page: String, _ cdp: any BrowserAgentCDP, timeout: Duration = .seconds(10)) async -> Bool {
        let tree = try? await cdp.send("Page.getFrameTree", [:], timeout: timeout)
        return BrowserURLPolicy.sameAddress(tree?["frameTree"]?["frame"]?["url"]?.stringValue, page)
    }

    /// The page a bar for a watch report from `page` stays with: `page` while the main frame shows it, or the main
    /// frame's address while a frame shows it that one item's sites (each of `sites`) may fill (`fillFrames`); nil
    /// once the tab shows neither. Every attached session is read, so a report from a frame in another process
    /// (Apple's `idmsa.apple.com` on `account.apple.com`) still matches a frame of the tab, and the cross-site
    /// refusal from `fillFrames` still refuses a frame on another site's chain.
    static func showing(_ page: String, _ cdp: any BrowserAgentCDP, sites: [[String]],
                        timeout: Duration = .seconds(10)) async -> String? {
        guard let all = try? await frames(cdp, timeout: timeout), let main = all.first else { return nil }
        if BrowserURLPolicy.sameAddress(main.url, page) { return page }
        let framed = sites.contains { sites in
            fillFrames(of: all, sites: sites).dropFirst().contains { BrowserURLPolicy.sameAddress($0.frame.url, page) }
        }
        return framed ? main.url : nil
    }

    /// A context in the vault's isolated world of a frame: the tab's main frame, or one on `session`.
    static func vaultWorld(_ cdp: any BrowserAgentCDP, frame: String, session: String? = nil,
                           timeout: Duration) async throws -> Int64 {
        let world = try await cdp.send("Page.createIsolatedWorld", [
            "frameId": .string(frame), "worldName": .string(BrowserAgentTools.vaultWorldName)
        ], session: session, timeout: timeout)
        guard let context = world["executionContextId"]?.integerValue else { throw BrowserAgentToolError("no context") }
        return context
    }

    /// Starts the watch in a panel's tab: in every new document and in the one shown now.
    static func installWatch(_ cdp: any BrowserAgentCDP, timeout: Duration = .seconds(10)) async {
        // Ask the browser to attach every out-of-process iframe (and nested ones in turn) to this client: without
        // this, `cdp.frameSessions` is empty when a human opens a page in the panel, and the OOPIF watch never runs.
        _ = try? await cdp.attachFrames()
        await installWatch(cdp, session: nil, timeout: timeout)
        // Each out-of-process iframe answers on a session of its own: the watch has to run in its world too so that
        // a focus or submit inside Apple's `idmsa.apple.com` reaches the panel. Cross-site OOPIFs still cannot raise
        // a sign-in bar — `showing` and the panel's cross-site check enforce the same-site chain for every event
        // the watch sends.
        for session in cdp.frameSessions {
            await installWatch(cdp, session: session.id, timeout: timeout)
        }
    }

    /// Installs the watch in an OOPIF that attached after `installWatch` ran, so the panel keeps receiving
    /// `signInFocus` / `passwordFocus` / `walletFocus` and sign-in submits from inside those frames. Called from the
    /// panel's tab-level event observer (`BrowserHostPaneController.adoptVault`) when `Target.attachedToTarget` for
    /// an `iframe` target arrives.
    static func installWatchForAttached(_ cdp: any BrowserAgentCDP, session: String, timeout: Duration = .seconds(10)) async {
        await installWatch(cdp, session: session, timeout: timeout)
    }

    /// `installWatch` on one session (`nil` for the tab's own, otherwise an attached OOPIF session). Adds the binding,
    /// registers the watch for every new document, and evaluates it against the document that is already shown.
    private static func installWatch(_ cdp: any BrowserAgentCDP, session: String?, timeout: Duration) async {
        _ = try? await cdp.send("Runtime.enable", [:], session: session, timeout: timeout)
        _ = try? await cdp.send("Page.enable", [:], session: session, timeout: timeout)
        _ = try? await cdp.send("Runtime.addBinding", [
            "name": .string(offerBinding), "executionContextName": .string(BrowserAgentTools.vaultWorldName)
        ], session: session, timeout: timeout)
        _ = try? await cdp.send("Page.addScriptToEvaluateOnNewDocument", [
            "source": .string(watchScript), "worldName": .string(BrowserAgentTools.vaultWorldName)
        ], session: session, timeout: timeout)
        // The tree on this session's own target: the main frame's for `nil`, the OOPIF's root frame for a session.
        guard let tree = try? await cdp.send("Page.getFrameTree", [:], session: session, timeout: timeout),
              let id = tree["frameTree"]?["frame"]?["id"]?.stringValue, !id.isEmpty,
              let context = try? await vaultWorld(cdp, frame: id, session: session, timeout: timeout) else { return }
        _ = try? await cdp.send("Runtime.evaluate", ["expression": .string(watchScript), "contextId": .integer(context)],
                                session: session, timeout: timeout)
    }

    /// The person's fill from the key button (the focused field's form, the page's sign-in form, or its
    /// code field) or from the code bar (`codeOnly`: the code alone, into the page's code field), into the document
    /// the values were given for (`frame`, the tab's main frame): a page that moved on since takes nothing. With the
    /// item's `sites`, a page with no such field there takes them in a frame those sites may fill (`fillFrames`). It is
    /// recorded in the tab's `fills` before the values go in, as an agent's fill is, so the agent's tools treat the page
    /// alike.
    @discardableResult
    static func fillForPerson(_ cdp: any BrowserAgentCDP, frame: (id: String, loaderID: String, origin: String),
                              sites: [String]? = nil, codeSites: [String]? = nil, fills: BrowserVaultFills,
                              username: String?, password: String?, code: String?, fields: [VaultFormField]? = nil,
                              secretFields: [VaultFormField]? = nil, codeOnly: Bool = false,
                              timeout: Duration = .seconds(10)) async -> Bool {
        // A code from another item of the account goes into a frame only where that item's sites hold it too; the
        // sign-in's own values go in where its item's do.
        func takesCode(_ frame: VaultFillFrame) -> Bool {
            frame.isMain || codeSites.map { VaultSite.matches($0, origins: [frame.frame.origin] + frame.framedBy) } ?? true
        }
        guard let frames = try? await fillFrames(cdp, sites: sites, timeout: timeout).filter({ !codeOnly || takesCode($0) }),
              frames.first?.pageLoaderID == frame.loaderID,
              let field = await personField(cdp, in: frames, target: personTarget(codeOnly: codeOnly), timeout: timeout),
              (try? await mainFrame(cdp, timeout: timeout))?.loaderID == frame.loaderID else { return false }
        let code = takesCode(field.frame) ? code : nil
        let values: [String?] = codeOnly ? [nil, nil, code] : [username, password, code]
        let secretFields = codeOnly ? nil : secretFields
        let secret = values[1] != nil || values[2] != nil || secretFields != nil
        let record = BrowserAgentVaultFill(loaderID: frame.loaderID, eventMark: cdp.eventLogMark,
                                           frame: field.frame.recordedPlace)
        if secret { fills.record(record) }
        let filled = try? await cdp.send("Runtime.callFunctionOn", [
            "functionDeclaration": .string(personFillFunction), "objectId": .string(field.objectID),
            "arguments": .array((values + [field.frame.frame.origin]).map { .object(["value": $0.map(JSONValue.string) ?? .null]) }
                + [.object(["value": codeOnly ? .null : VaultPageScripts.json(fields)]),
                   .object(["value": VaultPageScripts.json(secretFields)])]),
            "returnByValue": .bool(true)
        ], session: field.frame.frame.session, timeout: timeout)
        let kinds = filled?["result"]?["value"]?["kinds"]?.arrayValue?.compactMap(\.stringValue)
        guard secret else { return kinds != nil }
        if let kinds, !kinds.contains(where: VaultPageScripts.secretKinds.contains) {
            fills.withdraw(record)
        } else if let now = try? await mainFrame(cdp, timeout: timeout), now.loaderID != frame.loaderID {
            // The page went on to another document of its own as the fill went in; it may hold the values too.
            fills.record(BrowserAgentVaultFill(loaderID: now.loaderID, eventMark: record.eventMark))
        }
        return kinds != nil
    }

    /// How a two-factor setup key reads on a page: base32 in capitals or small letters, whole or in groups of four.
    static func spellings(ofSetupKey key: Data) -> [String] {
        let whole = Base32.encode(key)
        guard whole.count >= VaultScrubList.shortest else { return [] }
        let grouped = stride(from: 0, to: whole.count, by: 4).map { start in
            String(whole.dropFirst(start).prefix(4))
        }.joined(separator: " ")
        return [whole, whole.lowercased(), grouped, grouped.lowercased()]
    }

    /// The page shows secrets the vault keeps (a two-factor setup's key, which makes the codes for good): the agent's
    /// tools treat its document as one the vault filled, and a snapshot leaves out what shows them. The caller keeps
    /// them out of results (`VaultScrubList`).
    /// Returns whether the document was marked: false when the page did not say which document it shows.
    /// The secrets show in `place`'s document when given, a frame of the page's (design §6.2), else in the main frame's.
    @discardableResult
    static func noteSecretsShown(_ secrets: [String], on cdp: any BrowserAgentCDP, fills: BrowserVaultFills,
                                 in place: VaultFrame.Place? = nil, timeout: Duration = .seconds(10)) async -> Bool {
        guard let frame = try? await mainFrame(cdp, timeout: timeout) else { return false }
        fills.record(BrowserAgentVaultFill(loaderID: frame.loaderID, eventMark: cdp.eventLogMark, frame: place))
        guard !secrets.isEmpty,
              let context = try? await vaultWorld(cdp, frame: place?.id ?? frame.id, session: place?.session, timeout: timeout) else {
            return !frame.loaderID.isEmpty
        }
        _ = try? await cdp.send("Runtime.callFunctionOn", [
            "functionDeclaration": .string("function(values) { window.__yardletVaultSecrets = (window.__yardletVaultSecrets || []).concat(values); }"),
            "executionContextId": .integer(context),
            "arguments": .array([.object(["value": .array(secrets.map(JSONValue.string))])])
        ], session: place?.session, timeout: timeout)
        return !frame.loaderID.isEmpty
    }

    /// Whether the page shows a field for a one-time code, read in the vault's world.
    static func hasCodeField(_ cdp: any BrowserAgentCDP, timeout: Duration = .seconds(10)) async -> Bool {
        guard let frame = try? await mainFrame(cdp, timeout: timeout),
              let context = try? await vaultWorld(cdp, frame: frame.id, timeout: timeout),
              let found = try? await cdp.send("Runtime.evaluate", [
                  "expression": .string("(() => { \(codeFieldTests) return Array.from(document.querySelectorAll('input'))"
                      + ".some(e => looksLikeCodeField(e) && e.getBoundingClientRect().width > 0); })()"),
                  "contextId": .integer(context), "returnByValue": .bool(true)
              ], timeout: timeout) else { return false }
        return found["result"]?["value"]?.boolValue == true
    }

    /// Whether the page may be where a sign-in happens: one of its frames holds a password field, also one the page
    /// has since turned into a text field (`__yardletWasPassword`), or shows a field for a one-time code
    /// (`looksLikeCodeField`), open shadow roots included. Each frame is read in its own vault world, a frame from
    /// another site on its own session (`frameSessions`). A main frame that cannot be read may be; another frame that
    /// cannot be read is left out.
    static func holdsSignInField(_ cdp: any BrowserAgentCDP, timeout: Duration = .seconds(10)) async -> Bool {
        let sessions = cdp.frameSessions
        let remote = Set(sessions.map(\.frameID))
        let frameTimeout = min(timeout, .seconds(5))
        let order: [String?] = [nil] + sessions.map { $0.id }
        for session in order {
            guard let top = try? await cdp.send("Page.getFrameTree", [:], session: session,
                                                timeout: session == nil ? timeout : frameTimeout)["frameTree"],
                  let topID = top["frame"]?["id"]?.stringValue else {
                if session == nil { return true }
                continue
            }
            // The session's frame and those below it in its process; a frame from another site has a session of its own.
            var frames = [topID]
            var pending = top["childFrames"]?.arrayValue ?? []
            while let child = pending.popLast() {
                guard let id = child["frame"]?["id"]?.stringValue, !remote.contains(id) else { continue }
                frames.append(id)
                pending += child["childFrames"]?.arrayValue ?? []
            }
            for frame in frames {
                let main = session == nil && frame == topID
                let wait = main ? timeout : frameTimeout
                guard let context = try? await vaultWorld(cdp, frame: frame, session: session, timeout: wait),
                      let found = try? await cdp.send("Runtime.evaluate", [
                          "expression": .string(signInFieldScript), "contextId": .integer(context), "returnByValue": .bool(true)
                      ], session: session, timeout: wait),
                      let holds = found["result"]?["value"]?.boolValue else {
                    if main { return true }
                    continue
                }
                if holds { return true }
            }
        }
        return false
    }

    private static let signInFieldScript = """
        (() => {
          \(codeFieldTests)
          const shownAsText = window.__yardletWasPassword;
          const holds = root => Array.from(root.querySelectorAll('input')).some(e => e.type === 'password'
              || (shownAsText && shownAsText.has(e)) || (looksLikeCodeField(e) && e.getBoundingClientRect().width > 0))
            || Array.from(root.querySelectorAll('*')).some(e => e.shadowRoot && holds(e.shadowRoot));
          return holds(document);
        })()
        """

    /// Whether the field with the keyboard may be a password field, read in the vault's world: the focused element,
    /// through open shadow roots and frames of the page's own origin. One in a frame of another origin may be, and so may
    /// any on a page that cannot be read. The host's word that a password field took the keyboard (`passwordField`) can
    /// come after the key that moved the focus there.
    static func focusMayBePassword(_ cdp: any BrowserAgentCDP, timeout: Duration = .seconds(10)) async -> Bool {
        guard let frame = try? await mainFrame(cdp, timeout: timeout),
              let context = try? await vaultWorld(cdp, frame: frame.id, timeout: timeout),
              let found = try? await cdp.send("Runtime.evaluate", [
                  "expression": .string(focusedFieldScript), "contextId": .integer(context), "returnByValue": .bool(true)
              ], timeout: timeout) else { return true }
        return found["result"]?["value"]?.stringValue != "other"
    }

    private static let focusedFieldScript = """
        (() => { let e = document.activeElement; for (;;) { \
        if (e && e.shadowRoot && e.shadowRoot.activeElement) { e = e.shadowRoot.activeElement; continue; } \
        if (e && (e.tagName === 'IFRAME' || e.tagName === 'FRAME')) { let d = null; try { d = e.contentDocument; } catch (_) {} \
        if (!d) return 'unknown'; e = d.activeElement; continue; } break; } \
        return e && e.tagName === 'INPUT' && String(e.type).toLowerCase() === 'password' ? 'password' : 'other'; })()
        """

    /// The value in the page's username field, read in the vault's world.
    static func typedUsername(_ cdp: any BrowserAgentCDP, timeout: Duration = .seconds(10)) async -> String {
        guard let frame = try? await mainFrame(cdp, timeout: timeout),
              let context = try? await vaultWorld(cdp, frame: frame.id, timeout: timeout),
              let value = try? await cdp.send("Runtime.evaluate", [
                  "expression": .string(typedUsername), "contextId": .integer(context), "returnByValue": .bool(true)
              ], timeout: timeout) else { return "" }
        return value["result"]?["value"]?.stringValue ?? ""
    }
}

/// The secret of a two-factor setup address in text (`otpauth://totp/…?secret=…`, an export's
/// `otpauth-migration://offline?data=…`, also percent-encoded inside another address, as QR code images are
/// often made), which makes the account's codes for good. No result carries it, whoever's it is.
enum VaultSetupText {
    private static let address = try! NSRegularExpression(pattern:
        "(otpauth(?:-migration)?(?::|%3A)(?://|%2F%2F)[^\\s\"'<>]*?(?:[?&]|%3F|%26)(?:secret|data)(?:=|%3D))"
        + "((?:[^&\\s\"'<>%]|%(?!26)[0-9A-Fa-f]{2})+)", options: [.caseInsensitive])

    static func scrub(_ text: String) -> String {
        guard mentionsSetup(text) else { return text }
        return address.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text),
                                                withTemplate: "$1[saved value]")
    }

    /// Whether the text holds `otpauth` in any case, read in one pass over its UTF-8: every address the expression finds
    /// does, as no letter outside ASCII folds to one of its letters. A text whose UTF-8 cannot be read in place holds it.
    private static func mentionsSetup(_ text: String) -> Bool {
        var text = text
        text.makeContiguousUTF8()
        return text.utf8.withContiguousStorageIfAvailable { bytes in
            bytes.indices.contains { start in
                start + scheme.count <= bytes.count && scheme.indices.allSatisfy { bytes[start + $0] | 0x20 == scheme[$0] }
            }
        } ?? true
    }

    private static let scheme = Array("otpauth".utf8)
}

extension AgentToolResult {
    /// The result with each of its texts changed: its text content, and every string of its structured content, which
    /// a harness shows the model in place of the text (`AgentToolFailure`).
    func mappingText(_ change: (String) -> String) -> AgentToolResult {
        func map(_ value: ToolJSON) -> ToolJSON {
            switch value {
            case .string(let text): .string(change(text))
            case .array(let items): .array(items.map(map))
            case .object(let fields): .object(fields.mapValues(map))
            default: value
            }
        }
        var result = self
        result.content = content.map { item in
            switch item {
            case .text(let text): .text(change(text))
            case .json(let value): .json(map(value))
            case .image: item
            }
        }
        result.structuredContent = structuredContent.map(map)
        return result
    }
}

extension BrowserAgentTools {
    /// The world Yardlet's vault code runs in: the page's own scripts cannot see or patch it.
    static let vaultWorldName = "yardlet-vault"

    /// `browser_fill_credential` (design §5.2).
    func fillCredential(_ arguments: JSONValue, on page: BrowserAgentPage, sessionID: UUID?) async throws -> AgentToolResult {
        guard let vault, let sessionID else {
            throw BrowserAgentToolError("Yardlet's password manager is not available in this build.")
        }
        guard let kind = VaultFillKind(rawValue: arguments["kind"]?.stringValue ?? VaultFillKind.login.rawValue) else {
            throw BrowserAgentToolError("kind must be login, one_time_code or passkey.")
        }
        let itemName = arguments["item"]?.stringValue
        if kind == .passkey {
            return try await armPasskey(itemName: itemName, on: page, sessionID: sessionID)
        }
        guard let ref = arguments["ref"]?.stringValue else {
            throw BrowserAgentToolError("browser_fill_credential needs the ref of a field in the sign-in form.")
        }
        let element = try element(ref, on: page)
        // The document that holds the field: the main frame's, or a frame's whose origin and those around it may be an
        // item's sites (docs/BROWSER_VAULT_DESIGN.md, "How filling works"). Whether one item's sites hold them all is
        // `authorize`'s to say.
        let field = try await vaultField(ref, element, on: page)
        let frame = field.frame
        let objectID = field.objectID
        // A sign-in Yardlet has something to fill for is the task's own: one an item's sites hold, with the pages around
        // its frame.
        if kind == .newPassword || vault.items(for: frame.frame.origin).contains(where: {
            VaultSite.matches($0.sites, origins: [frame.frame.origin] + frame.framedBy)
        }) {
            try await takeOwnProfile(sessionID, on: page, how: "password manager fill", undone: "nothing was filled",
                                     again: "call browser_fill_credential again")
        }
        if kind == .newPassword {
            return try await fillNewPassword(vault, itemName: itemName, ref: ref, objectID: objectID, frame: frame,
                                             submit: arguments["submit"]?.boolValue, on: page, sessionID: sessionID)
        }
        let session = frame.frame.session

        var request = VaultFillRequest(sessionID: sessionID, itemName: itemName, kind: kind, origin: frame.frame.origin)
        request.framedBy = frame.framedBy
        request.afterAgentScript = page.scriptMayReach(frame.pageLoaderID)
        // A two-factor setup the page shows goes into the vault once the person saves it, and its first code is filled.
        var kept = ""
        if kind == .oneTimeCode, let setup = await setupShown(on: page, objectID: objectID, in: frame) {
            let item = try await askToKeep(setup, origin: frame.frame.origin, on: page, sessionID: sessionID)
            request.itemID = item.id
            kept = "The person saved the page's two-factor setup in “\(item.name)”. "
        }
        // Read only when the site has several items to choose from.
        if request.itemID == nil, itemName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true,
           vault.items(for: frame.frame.origin).count > 1,
           let accounts = try? await callInVaultWorld(page, objectID, Self.pageAccountsFunction, session: session) {
            request.pageAccounts = VaultPageAccounts(
                fieldValues: accounts["values"]?.arrayValue?.compactMap(\.stringValue) ?? [],
                text: accounts["text"]?.stringValue ?? "")
        }
        let grant: VaultFillGrant
        switch await vault.authorize(request) {
        case .success(let allowed): grant = allowed
        case .failure(let refusal): throw BrowserAgentToolError(refusal.message, refusal.failure)
        }
        // The page may have moved on while the person was asked.
        guard (try? await mainFrame(of: page))?.loaderID == frame.pageLoaderID,
              await VaultPageScripts.stillShows(frame, on: page.cdp, timeout: commandTimeout) else {
            vault.record(grant, for: request, filled: [], failure: "The page navigated before the fill.")
            throw BrowserAgentToolError("The page navigated before Yardlet could fill it; nothing was filled.")
        }
        // A secret goes only into a form that sends it to the item's own sites over https.
        let submission = try await callInVaultWorld(page, objectID, Self.submissionFunction, session: session)
        let targets = (submission["targets"]?.arrayValue ?? []).compactMap { target -> FormTarget? in
            guard let action = target["action"]?.stringValue, let method = target["method"]?.stringValue else { return nil }
            return FormTarget(action: action, method: method)
        }
        let secretValues = ([grant.password, grant.code] + (grant.secretFields ?? []).map(\.value)).compactMap { $0 }
        if !secretValues.isEmpty,
           let elsewhere = targets.first(where: { !Self.isItemDestination($0.action, of: grant.item) }) {
            let message = "Yardlet did not fill “\(grant.item.name)”: the form sends its fields to "
                + "\(VaultSite.origin(of: elsewhere.action) ?? "another address"), which is not one of the item's sites over https."
            vault.record(grant, for: request, filled: [], failure: message)
            throw BrowserAgentToolError(message)
        }
        // Before the values go in: the page can open a dialog, navigate or submit as they do, and the call that fills
        // may then fail without saying what went in; its address must not carry them either. A fill that put nothing in
        // takes its record back.
        secretValues.forEach { vaultScrub.add($0) }
        let record = !secretValues.isEmpty
            ? BrowserAgentVaultFill(loaderID: frame.pageLoaderID, eventMark: page.cdp.eventLogMark, frame: frame.recordedPlace) : nil
        if let record { page.vaultFills.record(record) }
        page.guardFilledValues(([grant.password] + (grant.secretFields ?? []).map(\.value)).compactMap { $0 }
            .filter { $0.count >= VaultScrubList.shortest }.flatMap(VaultScrubList.spellings(of:)))
        let filled = try await callInVaultWorld(page, objectID, Self.fillFunction, session: session, arguments: [
            .string(kind.rawValue),
            grant.username.map(JSONValue.string) ?? .null,
            grant.password.map(JSONValue.string) ?? .null,
            grant.code.map(JSONValue.string) ?? .null,
            .string(frame.frame.origin),
            kind == .login ? VaultPageScripts.json(grant.item.fields) : .null,
            kind == .login ? VaultPageScripts.json(grant.secretFields) : .null
        ])
        let kinds = filled["kinds"]?.arrayValue?.compactMap(\.stringValue) ?? []
        if let record, filled["error"] != nil || !kinds.contains(where: VaultPageScripts.secretKinds.contains) {
            page.vaultFills.withdraw(record)
        }
        if let failure = filled["error"]?.stringValue {
            let message = Self.fillFailure(failure, ref: ref)
            vault.record(grant, for: request, filled: [], failure: message)
            throw BrowserAgentToolError(message)
        }
        vault.record(grant, for: request, filled: kinds)
        NotificationCenter.default.post(name: .vaultFilled, object: nil, userInfo: [VaultFillNotice.tabKey: page.tabID])

        // A safe form is submitted unless the agent says not to, so the values stay on the page as briefly as they can;
        // another is left unsent whatever the agent asked. A field in no form is submitted with Enter only when asked.
        let asked = arguments["submit"]?.boolValue
        var submitted = false
        let secret = kinds.contains(where: VaultPageScripts.secretKinds.contains)
        var unsent = submission["form"]?.boolValue == true && secret
            ? Self.submissionRisk(targets, pageOrigin: frame.frame.origin,
                                  password: kinds.contains("password") || kinds.contains("secret_field")) : nil
        if asked != false, unsent == nil {
            switch try await callInVaultWorld(page, objectID, Self.submitFunction, session: session).stringValue {
            case "submitted":
                submitted = true
            case "address":
                unsent = Self.addressRisk
            default:
                if asked == true, let enter = BrowserAgentKeyPress.parse("Enter") {
                    try await dispatch(enter, on: page)
                    submitted = true
                }
            }
        }
        let named = [("username", "username"), ("password", "password"), ("secret_field", "other secrets")]
            .filter { kinds.contains($0.0) }.map(\.1)
        let what = named.isEmpty ? "the one-time code"
            : "the " + (named.count > 1 ? named.dropLast().joined(separator: ", ") + " and " + named[named.count - 1] : named[0])
        let host = VaultSite.host(of: frame.frame.origin)
        let chosen = Self.chosenNote(grant, host: host)
        if let unsent, asked != false {
            return .text("Filled \(what) of “\(grant.item.name)” into the form on \(host) but did not submit it: \(unsent) "
                + "Click the page's sign-in button: the page's own script usually sends the form another way. If the page "
                + "would put the password in an address or send it to another site, Yardlet stops it and says so. "
                + "The values are not shown to you." + chosen)
        }
        return .text(kept + "Filled \(what) of “\(grant.item.name)” into the form on \(host)"
            + (submitted ? " and submitted it." : ".") + " The values are not shown to you." + chosen)
    }

    /// A two-factor setup the page shows that the vault does not hold (design §20): an `otpauth://` link, else the QR
    /// code a near-square graphic on screen draws, read from the tab's picture. Every key found is kept out of results
    /// and makes the document one the vault filled, as the panel's watch does. Nil for a page that shows none, or an
    /// export of several accounts.
    private func setupShown(on page: BrowserAgentPage, objectID: String, in frame: VaultFillFrame) async -> OneTimeCodeSetup? {
        guard let vault, vault.isAllowedBuild, vault.isEnabled else { return nil }
        // A field in a frame (design §6.2) takes a setup only from its own document's links, and only where the pages
        // around it are on its site: the tab's picture shows those pages too, whose QR code is not the frame's.
        if !frame.isMain {
            guard let site = VaultSite.suggestion(for: frame.frame.origin, suffixes: vault.suffixes),
                  VaultSite.matches([site], origins: frame.framedBy) else { return nil }
        }
        guard let look = try? await callInVaultWorld(page, objectID, Self.setupLookFunction, session: frame.frame.session)
        else { return nil }
        var setups = (look["links"]?.arrayValue ?? []).compactMap(\.stringValue).flatMap { OneTimeCodeSetup.setups(in: $0).setups }
        if setups.isEmpty, frame.isMain, look["square"]?.boolValue == true, let read = setupsPictured,
           let shot = try? await send(page, "Page.captureScreenshot", ["format": .string("png")], timeout: loadTimeout),
           let image = shot["data"]?.stringValue.flatMap({ Data(base64Encoded: $0) }) {
            setups = await read(image)
        }
        guard !setups.isEmpty else { return nil }
        let spellings = setups.flatMap { VaultPageScripts.spellings(ofSetupKey: $0.secret.key) }
        spellings.forEach { vaultScrub.add($0) }
        await VaultPageScripts.noteSecretsShown(spellings, on: page.cdp, fills: page.vaultFills, in: frame.recordedPlace)
        var new: [OneTimeCodeSetup] = []
        for setup in setups where await !vault.holds(setup.secret) { new.append(setup) }
        return new.count == 1 ? new[0] : nil
    }

    /// Whether the page may show a two-factor setup, as the panel's watch looks for one: its `otpauth:` links, and
    /// whether a graphic of a QR code's size and shape is on screen.
    static let setupLookFunction = """
        function() {
          const onScreen = r => r.width > 0 && r.height > 0 && r.bottom > 0 && r.right > 0 && r.top < innerHeight && r.left < innerWidth;
          const links = Array.from(document.querySelectorAll('a[href^="otpauth" i]')).map(a => a.href);
          const square = Array.from(document.querySelectorAll('img, canvas, svg')).some(e => {
            if (e.parentElement && e.parentElement.closest('svg')) return false;
            const r = e.getBoundingClientRect();
            return onScreen(r) && r.width >= 96 && r.width <= 640 && Math.abs(r.width - r.height) <= r.width * 0.15;
          });
          return { links, square };
        }
        """

    /// Asks the person to keep a setup the agent's page shows (design §20): the task's panel opens on the tab with the
    /// setup bar, and Yardlet tells them as for a handoff. Waits for Save or Not Now, the page moving on, the end of the
    /// turn or the handoff's time, after which the bar stays and a call waits again. Returns the item the code went into.
    private func askToKeep(_ setup: OneTimeCodeSetup, origin: String, on page: BrowserAgentPage,
                           sessionID: UUID) async throws -> VaultItem {
        let host = VaultSite.host(of: origin)
        guard let asked = page.askToSaveSetup(setup, origin) else {
            throw BrowserAgentToolError("This browser cannot ask the person to save a two-factor code.")
        }
        let notice = Self.handoffNotice(asked.ask.id)
        if asked.isNew {
            handoffNotices[sessionID, default: []].insert(notice)
            handoffs?.handoffStarted(session: sessionID, tabKey: page.tabKey, reason: L10n.format(
                "Save the two-factor code the agent set up for %@, so that it can fill its codes.", host), notice: notice)
        }
        let timeout = min(Self.handoffDefaultWait, handoffs?.handoffWaitCeiling(for: sessionID) ?? .seconds(25 * 60))
        let start = ContinuousClock.now
        func end() {
            page.endSetupAsk()
            handoffNotices[sessionID]?.remove(notice)
            handoffs?.handoffEnded(notice: notice)
        }
        while true {
            let answer = page.setupAsk()?.answer
            if page.isClosed() || page.setupAsk() == nil {
                end()
                throw BrowserAgentToolError("The tab closed before the person answered; nothing was saved.")
            }
            switch answer {
            case .save(let target)?:
                end()
                guard let vault, let site = VaultSite.suggestion(for: origin, suffixes: vault.suffixes) else {
                    throw BrowserAgentToolError("Yardlet keeps two-factor codes only for https sites; nothing was saved.")
                }
                let into: VaultItem?
                switch target {
                case .suggested: into = vault.oneTimeCodeTarget(for: setup, origin: origin)
                case .item(let id): into = vault.items.first { $0.id == id }
                case .newItem: into = nil
                }
                do {
                    return try await vault.saveOneTimeCode(setup, site: site, into: into)
                } catch {
                    throw BrowserAgentToolError("Yardlet could not save the two-factor code: \(error.localizedDescription)")
                }
            case .declined?:
                end()
                throw BrowserAgentToolError("The person chose not to save the two-factor code for \(host) in Yardlet's "
                    + "password manager, so nothing was saved or filled. Hand the tab to the person if the setup is to go on.")
            case .personSentMessage?:
                end()
                throw BrowserAgentToolError("The person sent you a message instead of answering whether to save the two-factor "
                    + "code for \(host), so nothing was saved. " + PersonsMessageAnswer.followUp)
            case .pageMoved?:
                end()
                throw BrowserAgentToolError("The page went to another address before the person answered; nothing was saved.",
                                            AgentToolFailure(.refused, retry: .withChanges))
            case .turnEnded?:
                end()
                throw BrowserAgentToolError("The task's turn ended before the person answered; nothing was saved.")
            case nil:
                break
            }
            if ContinuousClock.now - start >= timeout {
                let waited = Self.format(Double((ContinuousClock.now - start).components.seconds))
                throw BrowserAgentToolError("The person has not answered after \(waited) seconds. The bar asking them to save "
                    + "the two-factor code stays in the task's browser panel until they answer or your turn ends; "
                    + "browser_fill_credential on this field waits again.", AgentToolFailure(.timedOut, retry: .later))
            }
            try? await Task.sleep(for: max(pollInterval, .milliseconds(250)))
        }
    }

    /// Which of the site's items Yardlet took for a fill that named none, and why, so the agent can name another.
    static func chosenNote(_ grant: VaultFillGrant, host: String) -> String {
        guard let chosen = grant.chosen else { return "" }
        return " Of the \(chosen.among) items saved for \(host), Yardlet took \(VaultCenter.label(grant.item)) because "
            + "\(chosen.reason); to sign in with another, call again with its item."
    }

    /// What the page says of the account it signs in to (`VaultPageAccounts`), with the field to fill as `this`: the
    /// values of the form's username and email fields, hidden ones too, and the page's text.
    static let pageAccountsFunction = """
        function() {
          const scope = (this instanceof HTMLInputElement && this.form) || this.closest('form') || document;
          const named = /user|e-?mail|login|identifier|account/i;
          const values = Array.from(scope.querySelectorAll('input')).filter(e =>
            ['text', 'email', 'hidden'].includes(e.type) && e.value && e.value.length <= 200
              && (e.type === 'email' || (e.autocomplete || '').split(/\\s+/).some(t => t === 'username' || t === 'email')
                || named.test(e.name || '') || named.test(e.id || '')))
            .map(e => e.value);
          return { values, text: document.body ? document.body.innerText.slice(0, 20000) : '' };
        }
        """

    /// `browser_fill_credential` with `kind: new_password` (design §15), on the path a saved password's fill takes:
    /// Yardlet makes the password within what the field asks, saves it as a new item for the site before the page
    /// takes it (so a page that fails or submits on its own loses nothing), and fills the field and its confirmation
    /// only when the form sends them to that site.
    private func fillNewPassword(_ vault: VaultCenter, itemName: String?, ref: String, objectID: String,
                                 frame: VaultFillFrame, submit asked: Bool?,
                                 on page: BrowserAgentPage, sessionID: UUID) async throws -> AgentToolResult {
        let session = frame.frame.session
        let origin = frame.frame.origin
        let context = try await callInVaultWorld(page, objectID, VaultPageScripts.newPasswordContext, session: session)
        guard context["isPassword"]?.boolValue == true else {
            throw BrowserAgentToolError("\(ref) is not a password field. Give the ref of the new password field.")
        }
        let username = context["username"]?.stringValue ?? ""
        var request = VaultFillRequest(sessionID: sessionID, itemName: itemName, kind: .newPassword, origin: origin)
        request.framedBy = frame.framedBy
        request.afterAgentScript = page.scriptMayReach(frame.pageLoaderID)
        let confirmation: VaultUse.Confirmation
        switch await vault.authorizeNewPassword(request, username: username) {
        case .success(let confirmed): confirmation = confirmed
        case .failure(let refusal): throw BrowserAgentToolError(refusal.message, refusal.failure)
        }
        // The page may have moved on while the person was asked.
        guard (try? await mainFrame(of: page))?.loaderID == frame.pageLoaderID,
              await VaultPageScripts.stillShows(frame, on: page.cdp, timeout: commandTimeout),
              let site = VaultSite.suggestion(for: origin, suffixes: vault.suffixes) else {
            throw BrowserAgentToolError("The page navigated before Yardlet could fill it; nothing was filled or saved.")
        }
        // The password goes only into a form that sends it to the new item's site over https.
        let submission = try await callInVaultWorld(page, objectID, Self.submissionFunction, session: session)
        let targets = (submission["targets"]?.arrayValue ?? []).compactMap { target -> FormTarget? in
            guard let action = target["action"]?.stringValue, let method = target["method"]?.stringValue else { return nil }
            return FormTarget(action: action, method: method)
        }
        let destination = VaultItem(name: "", sites: [site], username: "")
        if let elsewhere = targets.first(where: { !Self.isItemDestination($0.action, of: destination) }) {
            let message = "Yardlet made no password: the form sends its fields to "
                + "\(VaultSite.origin(of: elsewhere.action) ?? "another address"), which is not \(site) over https."
            vault.recordRefusal(request, message)
            throw BrowserAgentToolError(message)
        }
        guard let password = vault.makePassword(rules: context["rules"]?.stringValue,
                                                minLength: Int(context["minLength"]?.integerValue ?? 0),
                                                maxLength: Int(context["maxLength"]?.integerValue ?? 0)) else {
            throw BrowserAgentToolError("The system's random source failed, so Yardlet made no password.")
        }
        let item: VaultItem
        do {
            item = try await vault.presaveMadePassword(password, origin: origin, username: username, name: itemName,
                                                 taskID: sessionID)
        } catch {
            throw BrowserAgentToolError("Yardlet could not save a new password, so it filled none.")
        }
        let grant = VaultFillGrant(item: item, password: password, confirmedBy: confirmation)
        // Before the value goes in, as for a saved password (`fillCredential`).
        vaultScrub.add(password)
        let record = BrowserAgentVaultFill(loaderID: frame.pageLoaderID, eventMark: page.cdp.eventLogMark,
                                           frame: frame.recordedPlace)
        page.vaultFills.record(record)
        if password.count >= VaultScrubList.shortest {
            page.guardFilledValues(VaultScrubList.spellings(of: password))
        }
        let filled: JSONValue
        do {
            filled = try await callInVaultWorld(page, objectID, Self.fillFunction, session: session, arguments: [
                .string(VaultFillKind.newPassword.rawValue), .null, .string(password), .null, .string(origin)
            ])
        } catch {
            // No answer: the field may hold the password, so the item and the page's record stay.
            vault.logMadePassword(item, .saved, origin: origin, taskID: sessionID,
                                  "The page gave no answer to the fill, so the item stays.")
            throw error
        }
        let kinds = filled["kinds"]?.arrayValue?.compactMap(\.stringValue) ?? []
        if let failure = filled["error"]?.stringValue {
            page.vaultFills.withdraw(record)
            try? await vault.deleteMadePassword(item.id, origin: origin, taskID: sessionID,
                                          "The page took nothing (\(failure)).")
            let message = Self.fillFailure(failure, ref: ref)
            vault.record(grant, for: request, filled: [], failure: message)
            throw BrowserAgentToolError(message)
        }
        vault.record(grant, for: request, filled: kinds)
        NotificationCenter.default.post(name: .vaultFilled, object: nil, userInfo: [VaultFillNotice.tabKey: page.tabID])

        // Submitted as a saved password's form is: a safe form unless the agent says not to, another never.
        var submitted = false
        var unsent = submission["form"]?.boolValue == true
            ? Self.submissionRisk(targets, pageOrigin: origin, password: true) : nil
        if asked != false, unsent == nil {
            switch try await callInVaultWorld(page, objectID, Self.submitFunction, session: session).stringValue {
            case "submitted":
                submitted = true
            case "address":
                unsent = Self.addressRisk
            default:
                if asked == true, let enter = BrowserAgentKeyPress.parse("Enter") {
                    try await dispatch(enter, on: page)
                    submitted = true
                }
            }
        }
        let fields = kinds.contains("new_password_and_confirmation") ? "the new password and its confirmation"
            : "the new password field"
        let saved = "saved it as “\(item.name)”" + (item.username.isEmpty ? "" : " for \(item.username)")
        let host = VaultSite.host(of: origin)
        if let unsent, asked != false {
            return .text("Made a new password, filled \(fields) on \(host) and \(saved), but did not submit the form: "
                + "\(unsent) Click the page's button to create the account. The value is not shown to you.")
        }
        return .text("Made a new password, filled \(fields) on \(host) and \(saved)"
            + (submitted ? ", then submitted the form." : ".") + " The value is not shown to you; sign in later with this item.")
    }

    /// Whether the vault filled a password or a code into the document the page shows now (design §5.3):
    /// the one it filled last, until the main frame opens another by a navigation or a reload, or one it
    /// filled earlier that going back brought again. A page can copy what it was given, so an emptied field
    /// does not end it. While it holds, the page's scripts are not run for the agent.
    func vaultFilledDocument(_ page: BrowserAgentPage) -> Bool {
        page.vaultFills.holdShownDocument(
            in: page.cdp.eventLog,
            startMark: page.cdp.eventLogStartMark,
            lastMainNavigation: page.cdp.lastMainNavigation)
    }

    /// Why the agent may not run `what` on the page now, or nil: the page is a document the vault filled, or a tab
    /// linked to it by `window.opener` shows one, whose document scripts here could read.
    func vaultObservationRefusal(_ page: BrowserAgentPage, _ what: String, linked: Bool = true) -> String? {
        if vaultFilledDocument(page) {
            return "This page holds a password or code (one Yardlet's password manager filled, one the person typed, or a "
                + "two-factor setup key), so \(what) does not run on it. Reload it (browser_navigate to its address) or go to "
                + "another page to use \(what) again; browser_snapshot, clicks and typing work as before."
        }
        if linked, let linked = page.linkedVaultFill() {
            return "tabId \"\(linked)\" shows a page that holds a password or code, and this tab is linked to it (one of them "
                + "opened the other), so \(what) does not run here until that tab goes to another page or closes. "
                + "browser_snapshot, clicks and typing work as before."
        }
        return nil
    }

    /// The elements on a filled page that hold or show a filled value, for a snapshot to leave out: the filled
    /// fields, and the innermost elements whose text has a filled value (a code drawn in boxes of the page's own, a
    /// password the page shows elsewhere). Empty when the page is no filled document; nil when they cannot be found,
    /// so that nothing is shown of the page.
    func vaultSecretNodes(on page: BrowserAgentPage) async -> Set<BrowserAgentSnapshot.Ref>? {
        guard vaultFilledDocument(page) else { return [] }
        let group = "yardlet-vault-secrets"
        guard let frame = try? await mainFrame(of: page) else { return nil }
        // The main frame's document, and that of each frame of the page a fill went into (design §6.2) still there.
        var places = [VaultFrame.Place(id: frame.id, session: nil)]
        let filled = Set(page.vaultFills.fills.compactMap(\.frame))
        if !filled.isEmpty {
            guard let present = try? await VaultPageScripts.frames(page.cdp, timeout: commandTimeout).map(\.place) else { return nil }
            // A filled frame's session that is still attached but did not describe its frames may still show the values.
            let attached = Set(page.cdp.frameSessions.map(\.id))
            let answered = Set(present.compactMap(\.session))
            guard filled.allSatisfy({ place in place.session.map { !attached.contains($0) || answered.contains($0) } ?? true }) else {
                return nil
            }
            places += present.filter { filled.contains($0) && $0.id != frame.id }
        }
        defer {
            let sessions = Set(places.map(\.session))
            Task { for session in sessions { _ = try? await self.send(page, "Runtime.releaseObjectGroup", ["objectGroup": .string(group)], session: session) } }
        }
        var nodes: Set<BrowserAgentSnapshot.Ref> = []
        for place in places {
            guard let context = try? await send(page, "Page.createIsolatedWorld", [
                      "frameId": .string(place.id), "worldName": .string(Self.vaultWorldName)
                  ], session: place.session)["executionContextId"]?.integerValue,
                  let list = try? await send(page, "Runtime.evaluate", [
                      "expression": .string(Self.secretElements), "contextId": .integer(context), "objectGroup": .string(group)
                  ], session: place.session)["result"]?["objectId"]?.stringValue,
                  let items = try? await send(page, "Runtime.getProperties", [
                      "objectId": .string(list), "ownProperties": .bool(true)
                  ], session: place.session)["result"]?.arrayValue else { return nil }
            for item in items where Int(item["name"]?.stringValue ?? "") != nil {
                guard let object = item["value"]?["objectId"]?.stringValue,
                      let node = try? await send(page, "DOM.describeNode", ["objectId": .string(object)],
                                                 session: place.session)["node"]?["backendNodeId"]?.integerValue else { return nil }
                nodes.insert(BrowserAgentSnapshot.Ref(node: Int(node), session: place.session))
            }
        }
        return nodes
    }

    /// In the vault's world of a filled document: the filled fields still on it and the innermost elements whose
    /// text holds a filled secret, spaces and dashes aside (`window.__yardletVaultSecrets`, which the fill keeps there).
    static let secretElements = """
        (() => {
          const plain = s => (s || '').replace(/[\\s\\-\\u2013\\u00b7\\u2022]/g, '');
          const found = new Set((window.__yardletVault || []).filter(e => e.isConnected));
          for (const value of new Set((window.__yardletVaultSecrets || []).map(plain).filter(v => v.length >= 4))) {
            if (!document.body || !plain(document.body.textContent).includes(value)) continue;
            let level = [document.body];
            while (level.length) {
              const next = [];
              for (const e of level) {
                const inner = Array.from(e.children).filter(c => plain(c.textContent).includes(value));
                if (inner.length) next.push(...inner); else found.add(e);
              }
              level = next;
            }
          }
          return Array.from(found).slice(0, 64);
        })()
        """

    // MARK: Pieces

    /// The page's main frame as the browser reports it: its ID, the document it shows, and its origin.
    /// Before the task's agent signs in to a site itself, or runs a page script where it may (`takesOwnProfile`): once
    /// the task took a profile of its own, the page the agent read has opened again there, so the call stops and says
    /// what to do again. `what` is what then stays the task's own.
    func takeOwnProfile(_ sessionID: UUID?, on page: BrowserAgentPage, what: String = "the sign-in it makes here",
                        how: String, undone: String, again: String) async throws {
        guard let sessionID, let takesOwnProfile else { return }
        let origin = try await mainFrame(of: page).origin
        guard takesOwnProfile(sessionID, VaultSite.host(of: origin), how) else { return }
        throw BrowserAgentToolError("This task now has a browser profile of its own, so \(what) leaves the "
            + "person's sign-ins in other tasks as they are. Its tabs opened again in that profile, which starts with the "
            + "person's cookies, and \(undone). Call browser_snapshot for new refs, then \(again).",
            AgentToolFailure(.refused, retry: .withChanges))
    }

    private func mainFrame(of page: BrowserAgentPage) async throws -> (id: String, loaderID: String, origin: String) {
        let tree = try await send(page, "Page.getFrameTree")
        let frame = tree["frameTree"]?["frame"]
        guard let id = frame?["id"]?.stringValue else { throw BrowserAgentToolError("The browser did not describe the page.") }
        let origin = VaultPageScripts.securityOrigin(of: frame) ?? frame?["url"]?.stringValue.flatMap(VaultSite.origin(of:)) ?? ""
        return (id, frame?["loaderId"]?.stringValue ?? "", origin)
    }

    /// The field `ref` names (its element, `element`), for a fill: the document that holds it, as the browser reports
    /// it with the origins around it, and the field bound to that document's vault world. Of the documents on the
    /// element's session, the session's own frame is looked in first (the main frame's, for the tab's session), then each
    /// frame below it. Whether one item's sites hold them all is `authorize`'s to say (`VaultFillRequest.framedBy`), so
    /// that a refusal of an item named on another site's page tells the person, whatever the frames are.
    private func vaultField(_ ref: String, _ element: BrowserAgentSnapshot.Ref, on page: BrowserAgentPage) async throws
        -> (frame: VaultFillFrame, objectID: String) {
        let frames = try await VaultPageScripts.frames(page.cdp, sessions: VaultPageScripts.sessions(to: element.session, in: page.cdp),
                                                       timeout: commandTimeout)
        guard let main = frames.first, !main.id.isEmpty else { throw BrowserAgentToolError("The browser did not describe the page.") }
        let refusal = BrowserAgentToolError("\(ref) is inside a frame the browser did not describe, so Yardlet did not fill "
            + "it: it fills a field in a frame only when the frame and every page around it are https pages of one saved "
            + "item's sites.")
        let own = "function() { return this instanceof HTMLElement && this.ownerDocument === document; }"
        let root = frames.first { $0.session == element.session }?.place
        // The last error a child frame's lookup raised, kept so the refusal reports the real cause instead of masking
        // every CDP error as "the browser did not describe the frame".
        var childError: Error?
        for frame in frames where frame.session == element.session {
            let isRoot = frame.place == root
            guard let around = VaultPageScripts.origins(around: frame, in: frames) else {
                if isRoot { throw refusal }
                continue
            }
            let place = VaultFillFrame(frame: frame, framedBy: around, pageLoaderID: main.loaderID)
            // The session's own frame answers as the page did before frames: a field that is gone, or a document that
            // went away meanwhile, reads as a stale reference. A frame below it that does not answer is passed over,
            // but its error is kept so the refusal below names what went wrong.
            do {
                let world = try await send(page, "Page.createIsolatedWorld", [
                    "frameId": .string(frame.id), "worldName": .string(Self.vaultWorldName)
                ], session: frame.session)
                guard let contextID = world["executionContextId"]?.integerValue else {
                    throw BrowserAgentToolError("The browser did not open a context to fill the page in.")
                }
                let resolved = try await send(page, "DOM.resolveNode", [
                    "backendNodeId": .integer(Int64(element.node)), "executionContextId": .integer(contextID)
                ], session: frame.session, ref: ref)
                // A field of another document of the process resolves too, and one of another origin as null.
                guard let objectID = resolved["object"]?["objectId"]?.stringValue,
                      try await callInVaultWorld(page, objectID, own, session: frame.session, ref: ref).boolValue == true
                else { continue }
                return (place, objectID)
            } catch let error as BrowserAgentDialogOpened {
                throw error
            } catch {
                if isRoot { throw error }
                childError = error
            }
        }
        if let childError { throw childError }
        throw refusal
    }

    private func callInVaultWorld(_ page: BrowserAgentPage, _ objectID: String, _ function: String, session: String? = nil,
                                  arguments: [JSONValue] = [], ref: String? = nil) async throws -> JSONValue {
        let result = try await send(page, "Runtime.callFunctionOn", [
            "functionDeclaration": .string(function), "objectId": .string(objectID),
            "arguments": .array(arguments.map { .object(["value": $0]) }), "returnByValue": .bool(true)
        ], session: session, ref: ref)
        if result["exceptionDetails"] != nil {
            throw BrowserAgentToolError("The fill did not run on this page.")
        }
        return result["result"]?["value"] ?? .null
    }

    private static func fillFailure(_ code: String, ref: String) -> String {
        switch code {
        case "no sign-in field": "\(ref) is not in a form with a username or password field."
        case "nothing to fill": "The item has no value for the fields of this form."
        case "not a code field": "\(ref) is not a one-time code field."
        case "not enough code boxes": "The code boxes after \(ref) are fewer than the code's digits."
        case "moved": "The page went to another site before Yardlet could fill it; nothing was filled."
        case "left its document": "\(ref) left its document before Yardlet could fill it; nothing was filled. Call browser_snapshot again."
        case "not a password field": "\(ref) is not a password field."
        default: "The fill did not run on this page."
        }
    }

    /// Runs in the vault's isolated world with the field as `this`. A password goes only into a
    /// password field, a sign-in's other secrets each into the password field of the same id, name or label (§17), a
    /// username into a text field of the same form, a code into a code field
    /// (design §5.2 step 3), and a password the vault made into a password field and its confirmation (§15);
    /// nothing goes into a document of another origin than the one the values were given for (the page may have
    /// moved on since). The fields that took a secret (a password, a code; not the username) and the secrets
    /// themselves are kept in this world, which the page's scripts cannot reach, for `secretElements`.
    static let fillFunction = """
        function(kind, username, password, code, origin, fields, secrets) {
          const target = this;
          if (typeof origin === 'string' && location.origin !== origin) return { error: 'moved' };
          // The field may have been moved into another document of the page since it was found.
          if (!(target instanceof Node) || target.ownerDocument !== document) return { error: 'left its document' };
          const visible = e => {
            if (!e.isConnected) return false;
            const r = e.getBoundingClientRect();
            if (r.width <= 0 || r.height <= 0) return false;
            if (typeof e.checkVisibility === 'function'
                && !e.checkVisibility({ opacityProperty: true, visibilityProperty: true })) return false;
            const s = getComputedStyle(e);
            return s.visibility !== 'hidden' && s.display !== 'none' && s.opacity !== '0';
          };
          const textTypes = ['text', 'email', 'tel', 'url', ''];
          const setter = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set;
          const put = (e, v) => {
            e.focus();
            setter.call(e, v);
            e.dispatchEvent(new InputEvent('input', { bubbles: true, inputType: 'insertReplacementText' }));
            e.dispatchEvent(new Event('change', { bubbles: true }));
          };
          const isInput = e => e instanceof HTMLInputElement;
          const secret = [], values = [], kinds = [];
          if (kind === 'login') {
            const scope = (isInput(target) && target.form) || target.closest('form') || document;
            const inputs = Array.from(scope.querySelectorAll('input')).filter(e => !e.disabled && !e.readOnly && visible(e));
            const same = (a, b) => !!a && !!b && a.toLowerCase() === b.toLowerCase();
            const labelOf = e => (Array.from(e.labels || []).map(l => l.textContent).join(' ') || e.getAttribute('aria-label')
              || e.placeholder || '').replace(/\\s+/g, ' ').trim().slice(0, 80);
            const isField = (e, f) => same(e.id, f.id) || same(e.getAttribute('name'), f.name) || same(labelOf(e), f.label);
            // The sign-in's other secrets (an organization's ID and password in masked fields), each into the password
            // field of the same id, name or label; the password goes into one none of them takes.
            const secretFields = [];
            for (const f of Array.isArray(secrets) ? secrets : []) {
              const field = f && typeof f.value === 'string' && f.value
                && inputs.find(e => e.type === 'password' && !secretFields.some(x => x.field === e) && isField(e, f));
              if (field) secretFields.push({ field, value: f.value });
            }
            const free = e => isInput(e) && e.type === 'password' && !secretFields.some(x => x.field === e);
            const passwordField = free(target) ? target : inputs.find(free);
            \(VaultPageScripts.usernameFieldTests)
            let userField = null;
            if (isInput(target) && target.type !== 'password' && textTypes.includes(target.type)) {
              userField = target;
            } else {
              // A password field hidden for the next step (`visible` filtered it out) gives `inputs.indexOf` -1, and
              // `inputs.slice(0, -1)` would then drop the one username field the page is showing. The guard keeps the
              // list whole and falls back to the shared `looksLikeUsername` helper (`e.type === 'email'` is its own
              // branch there, so an email field is picked without requiring `usernameWords` to match its name too).
              const passwordIndex = passwordField ? inputs.indexOf(passwordField) : -1;
              userField = inputs.find(e => textTypes.includes(e.type) && autocompleteOf(e).includes('username'))
                || (passwordIndex > 0 ? inputs.slice(0, passwordIndex).reverse().find(e => textTypes.includes(e.type)) : null)
                || inputs.find(looksLikeUsername);
            }
            if (!passwordField && !userField && !secretFields.length) return { error: 'no sign-in field' };
            if (typeof password === 'string' && passwordField) { put(passwordField, password); secret.push(passwordField); values.push(password); kinds.push('password'); }
            for (const x of secretFields) { put(x.field, x.value); secret.push(x.field); values.push(x.value); kinds.push('secret_field'); }
            if (typeof username === 'string' && userField) { put(userField, username); kinds.push('username'); }
            // The item's other fields (an account ID), each into the empty field of the same id, name or label.
            for (const f of Array.isArray(fields) ? fields : []) {
              const field = inputs.find(e => e !== userField && (textTypes.includes(e.type) || e.type === 'number') && !e.value
                && isField(e, f));
              if (field && typeof f.value === 'string') { put(field, f.value); kinds.push('field'); }
            }
            if (!kinds.length) return { error: 'nothing to fill' };
          } else if (kind === 'one_time_code') {
            \(VaultPageScripts.codeFieldTests)
            if (!isCodeField(target) || typeof code !== 'string') return { error: 'not a code field' };
            if (target.maxLength === 1) {
              const scope = target.form || target.closest('form') || document;
              const boxes = Array.from(scope.querySelectorAll('input')).filter(e => e.maxLength === 1 && visible(e));
              const run = boxes.slice(boxes.indexOf(target), boxes.indexOf(target) + code.length);
              if (run.length < code.length) return { error: 'not enough code boxes' };
              run.forEach((e, i) => { put(e, code[i]); secret.push(e); });
            } else {
              put(target, code); secret.push(target);
            }
            values.push(code);
            kinds.push('one_time_code');
          } else if (kind === 'new_password') {
            \(VaultPageScripts.newPasswordTests)
            if (!isInput(target) || target.type !== 'password' || typeof password !== 'string') return { error: 'not a password field' };
            const fields = newPasswordFields(target);
            for (const e of fields.length ? fields : [target]) { put(e, password); secret.push(e); madePasswords().add(e); }
            values.push(password);
            kinds.push(fields.length > 1 ? 'new_password_and_confirmation' : 'new_password');
          }
          window.__yardletVault = (window.__yardletVault || []).concat(secret);
          window.__yardletVaultSecrets = (window.__yardletVaultSecrets || []).concat(values);
          return { kinds };
        }
        """

    /// Where a form sends its fields, and how (`get`, `post`).
    struct FormTarget: Equatable {
        var action: String
        var method: String
    }

    /// Where the field's form sends its fields: `form` (whether the field is in one), and `targets`, the form's
    /// action and each submit button's own (`formaction`, `formmethod`) as absolute addresses, leaving out a
    /// `method="dialog"` that sends nothing. A field in no form has none: the page's script sends what it sends. The
    /// prototype's getters keep a field named `action` from answering.
    static let submissionFunction = """
        function() {
          const form = (this instanceof HTMLInputElement && this.form) || this.closest('form');
          if (!form) return { form: false, targets: [] };
          const get = (type, name, e) => Object.getOwnPropertyDescriptor(type.prototype, name).get.call(e);
          const formAction = get(HTMLFormElement, 'action', form), formMethod = get(HTMLFormElement, 'method', form);
          const targets = [{ action: formAction, method: formMethod }];
          for (const e of get(HTMLFormElement, 'elements', form)) {
            const type = e instanceof HTMLButtonElement ? HTMLButtonElement : e instanceof HTMLInputElement ? HTMLInputElement : null;
            if (!type || !['submit', 'image'].includes(get(type, 'type', e))) continue;
            targets.push({ action: e.hasAttribute('formaction') ? get(type, 'formAction', e) : formAction,
                           method: e.hasAttribute('formmethod') ? get(type, 'formMethod', e) : formMethod });
          }
          return { form: true, targets: targets.filter(t => t.method !== 'dialog') };
        }
        """

    /// Whether a form may send the item's secrets to `destination`: one of the item's sites over https (or the
    /// exact local origin a development item names), or a `javascript:` action, which sends nothing.
    static func isItemDestination(_ destination: String, of item: VaultItem) -> Bool {
        if destination.lowercased().hasPrefix("javascript:") { return true }
        guard let origin = VaultSite.origin(of: destination) else { return false }
        return item.sites.contains { VaultSite.matches($0, origin: origin) }
    }

    static let addressRisk = "the form sends its fields in the page's address (it has no method=\"post\"), which would "
        + "put the password there."

    /// Why Yardlet does not submit a form that holds a secret itself, or nil for a safe one: every way it sends goes
    /// to the page's own origin over https (or to the local development server the page is on), and by POST when it
    /// holds a password, which GET would put in the address. A one-time code may go by GET: it is spent once sent. An
    /// action of `javascript:` leaves sending to the page's script.
    static func submissionRisk(_ targets: [FormTarget], pageOrigin: String, password: Bool) -> String? {
        if password, targets.contains(where: { $0.method.lowercased() != "post" }) { return addressRisk }
        for target in targets where !target.action.lowercased().hasPrefix("javascript:") {
            guard let origin = VaultSite.origin(of: target.action), origin == VaultSite.origin(of: pageOrigin) else {
                return "the form sends its fields to \(VaultSite.origin(of: target.action) ?? "another address"), not to "
                    + "this page's own address."
            }
            if origin.hasPrefix("http://"), VaultSite.normalize(origin) != origin {
                return "the form sends its fields over plain http."
            }
        }
        return nil
    }

    /// Submits the field's form as a click on its submit button would (handlers that listen for the
    /// click still run): `submitted`, or `no form` when the field is in none. A form that holds a password
    /// and is sent by GET, as one without `method="post"` is, would put the password in the address: it is
    /// left unsent (`address`).
    static let submitFunction = """
        function() {
          const form = (this instanceof HTMLInputElement && this.form) || this.closest('form');
          if (!form) return 'no form';
          const button = Array.from(form.querySelectorAll('button, input[type=submit], input[type=image]'))
            .find(b => (b.type || 'submit') === 'submit' && !b.disabled);
          const get = (type, name, e) => Object.getOwnPropertyDescriptor(type.prototype, name).get.call(e);
          const method = button && button.hasAttribute('formmethod') ? button.formMethod : get(HTMLFormElement, 'method', form);
          const password = Array.from(get(HTMLFormElement, 'elements', form))
            .some(e => e instanceof HTMLInputElement && e.type === 'password' && e.value);
          if (method === 'get' && password) return 'address';
          if (button) button.click(); else if (form.requestSubmit) form.requestSubmit(); else form.submit();
          return 'submitted';
        }
        """
}
