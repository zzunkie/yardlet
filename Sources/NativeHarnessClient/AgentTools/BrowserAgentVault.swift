import Foundation
import YardletAgentTools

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

    func carries(_ text: String, now: Date = Date()) -> Bool {
        let live = entries.filter { $0.until >= now }.map(\.value)
        guard !live.isEmpty else { return false }
        let bytes = Array(text.utf8)
        return bytes.indices.contains { index in live.contains { Self.end(of: $0, in: bytes, at: index) != nil } }
    }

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

    static func hexDigit(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 0x30...0x39: byte - 0x30
        case 0x41...0x46: byte - 0x41 + 10
        case 0x61...0x66: byte - 0x61 + 10
        default: nil
        }
    }
}

struct BrowserAgentVaultFill: Equatable {
    var loaderID: String
    var eventMark: Int
    var frame: VaultFrame.Place? = nil
}

struct VaultFrame: Equatable {
    struct Place: Equatable, Hashable {
        var id: String
        var session: String?
    }

    var id: String
    var parentID: String?
    var loaderID: String
    var origin: String
    var url: String
    var session: String?

    var place: Place { Place(id: id, session: session) }
}

struct VaultFillFrame: Equatable {
    var frame: VaultFrame
    var framedBy: [String]
    var pageLoaderID: String

    var isMain: Bool { framedBy.isEmpty && frame.parentID == nil && frame.session == nil }
    var recordedPlace: VaultFrame.Place? { isMain ? nil : frame.place }
}

@MainActor
final class BrowserVaultFills {
    private(set) var fills: [BrowserAgentVaultFill] = []
    private(set) var scriptedDocuments: Set<String> = []
    private(set) var showsScriptedDocument = false

    func noteScript(in loaderID: String?) {
        showsScriptedDocument = true
        noteScriptedDocument(loaderID)
    }

    func noteScriptedDocument(_ loaderID: String?) {
        guard let loaderID, !loaderID.isEmpty else { return }
        scriptedDocuments.insert(loaderID)
        if scriptedDocuments.count > 200 { scriptedDocuments.removeFirst() }
    }

    func documentStarted(reachedFromLinkedTab: Bool) {
        showsScriptedDocument = reachedFromLinkedTab
    }

    var documents: Set<String> { Set(fills.map(\.loaderID)) }

    func record(_ fill: BrowserAgentVaultFill) {
        fills.append(fill)
        if fills.count > 50 { fills.removeFirst() }
    }

    func withdraw(_ fill: BrowserAgentVaultFill) {
        if let index = fills.lastIndex(of: fill) { fills.remove(at: index) }
    }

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
    static let vaultFilled = Notification.Name("YardletVaultFilled")
}

enum VaultFillNotice {
    static let tabKey = "tab"
}

@MainActor
enum VaultPageScripts {
    static let offerBinding = "__yardletVaultOffer"

    static let codeFieldTests = #"""
        const codeTypes = ['text', 'tel', 'number', ''];
        const codePattern = (...parts) => new RegExp(parts.map(p => p.source).join('|'), 'u');
        // What the field says it is: its name, id, placeholder, title and accessible name or labels, in words
        // (camelCase and separators split, lowercased), with a space at each end for whole-word tests.
        const fieldText = e => [e.name, e.id, e.placeholder, e.title, e.getAttribute('aria-label')]
          .concat((e.getAttribute('aria-labelledby') || '').split(/\s+/).map(id => id && document.getElementById(id)))
          .concat(Array.from(e.labels || []))
          .map(p => (p instanceof Element ? p.textContent : p) || '').join(' ');
        const normalizedFieldWords = text => ' ' + text.replace(/(\p{Ll})(\p{Lu})/gu, '$1 $2')
          .toLowerCase().replace(/[^\p{L}\p{N}]+/gu, ' ') + ' ';
        const codeFieldWords = e => normalizedFieldWords(fieldText(e));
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
        const codePrompt = text => {
          const words = text.toLowerCase();
          return codeAsking.test(words) && codeNouns.test(words.replace(/비밀번호|密码|密碼/g, ''));
        };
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
            if (codePrompt(area.innerText || '')) return true;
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
        const takesCode = (e, asked) => {
          const s = codeSignals(e);
          return !!s && (s.sure || ((s.named || s.hinted || (e.maxLength > 0 && e.maxLength <= 10) || e.inputMode === 'numeric'
            || asked(e)) && !codeInCardForm(e)));
        };
        const isCodeField = e => takesCode(e, codeAsked);
        const looksLikeCodeField = e => {
          const s = codeSignals(e);
          return !!s && !e.disabled && !e.readOnly && (s.sure || ((s.named || (e.maxLength > 0 && e.maxLength <= 8 && s.numeric)
            || codeAsked(e)) && !codeInCardForm(e)));
        };
        """#

    static let walletFieldTests = #"""
        const walletKindNames = ['cc-name', 'cc-number', 'cc-exp', 'cc-exp-month', 'cc-exp-year', 'cc-csc', 'name',
          'given-name', 'family-name', 'organization', 'street-address', 'address-line1', 'address-line2', 'address-line3',
          'address-level1', 'address-level2', 'postal-code', 'country', 'country-name', 'tel', 'email'];
        const walletGuesses = [
          ['cc-csc', /cvc|cvv|csc|card.?(security|verification)|security.?code|보안\s?코드|cvc\s?번호/],
          ['cc-number', /card.?(number|no(?!t|n)|num)|cc.?num|cardnum|credit.?card|카드\s?번호/],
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
        const walletNumberBoxes = (first, scope) => {
          const isPart = e => e.maxLength >= 3 && e.maxLength <= 6;
          if (!first || !isPart(first)) return first ? [first] : [];
          const inputs = Array.from((scope || document).querySelectorAll('input')).filter(f => !f.disabled && walletShown(f));
          const boxes = [first];
          for (const f of inputs.slice(inputs.indexOf(first) + 1)) {
            if (boxes.length === 4 || !isPart(f) || !['text', 'tel', 'password', 'number', ''].includes(f.type)
                || !['cc-number', null].includes(walletKind(f))) break;
            boxes.push(f);
          }
          return boxes;
        };
        const walletSaid = field => {
          const value = field.value.trim();
          if (!(field instanceof HTMLSelectElement) || /[^\d\s._:-]/.test(value)) return value;
          const option = field.selectedOptions && field.selectedOptions[0];
          if (!option || (field.selectedIndex === 0 && !/[1-9]/.test(value))) return '';
          return option.text.trim();
        };
        const walletLeads = text => Number((/^\s*(\d+)/.exec(text) || [0, 0])[1]);
        const walletCountsFromZero = values => values.includes('0') && !values.includes('12');
        const walletMonth = field => {
          const value = field.value.trim();
          if (!(field instanceof HTMLSelectElement) || !/^\d+$/.test(value)) return value;
          const option = field.selectedOptions && field.selectedOptions[0], told = option ? walletLeads(option.text) : 0;
          if (told) return String(told);
          return walletCountsFromZero(Array.from(field.options, o => o.value.trim())) ? String(Number(value) + 1) : value;
        };
        """#

    static let walletChoices = #"""
        const walletOption = (kind, value, options, languages) => {
          const lower = v => String(v).trim().toLowerCase();
          const wanted = lower(value), digits = /^\d+$/.test(wanted), isASCII = /^[\x00-\x7f]*$/.test(wanted);
          const at = test => options.findIndex(o => test(lower(o.value), lower(o.text)));
          if (!wanted || (digits && ['country', 'address-level1'].includes(kind))) return -1;
          if (kind === 'cc-exp-month' && digits) {
            const told = options.findIndex(o => walletLeads(o.text) === Number(wanted));
            if (told >= 0) return told;
            const counted = Number(wanted) - (walletCountsFromZero(options.map(o => o.value.trim())) ? 1 : 0);
            return at(v => /^\d+$/.test(v) && Number(v) === counted);
          }
          const same = at((v, text) => v === wanted || text === wanted);
          if (same >= 0) return same;
          if (digits) {
            const asked = [Number(wanted)].concat(kind === 'cc-exp-year' ? Number(wanted) % 100 : []);
            return at((v, text) => asked.includes(walletLeads(text) || -1) || (/^\d+$/.test(v) && asked.includes(Number(v))));
          }
          if (kind === 'country') {
            const speakers = ['en'].concat(languages || []).map(language => {
              try { return new Intl.DisplayNames([language], { type: 'region' }); } catch { return null; }
            }).filter(Boolean);
            const isCode = v => /^[a-z]{2}$/.test(v);
            const names = code => speakers.map(speaker => lower(speaker.of(code.toUpperCase())));
            const said = isCode(wanted) ? names(wanted) : [];
            const country = isCode(wanted) ? at((v, text) => said.includes(text) || said.includes(v))
              : at(v => isCode(v) && names(v).includes(wanted));
            if (country >= 0) return country;
          }
          if (isASCII ? wanted.length < 4 : wanted.length < 2) return -1;
          if (kind === 'country' && ['korea', 'congo', 'china'].includes(wanted)) return -1;
          const goesOn = kind === 'country' ? /^\s*(\(|of (america|great britain))/ : isASCII ? /^[\s,(-]/ : /^/;
          const begins = options.filter(o => lower(o.text).startsWith(wanted) && goesOn.test(lower(o.text).slice(wanted.length)));
          return begins.length === 1 ? options.indexOf(begins[0]) : -1;
        };
        const walletExpiry = (short, long, maxLength, placeholder) => {
          const [month, year] = short.split('/');
          const asked = /mm(\s*[\/.-]?\s*)(y{4}|j{4}|a{4}|y{2}|j{2}|a{2})/i.exec(placeholder || '');
          const told = asked ? month + asked[1] + (asked[2].length === 4 ? long : year) : '';
          if (told && (!(maxLength > 0) || told.length <= maxLength)) return told;
          if (maxLength === 4) return month + year;
          return maxLength >= 7 ? month + '/' + long : short;
        };
        const walletParts = (number, sizes) => {
          if (sizes.reduce((sum, size) => sum + size, 0) < number.length) return null;
          let rest = number;
          return sizes.map(size => { const part = rest.slice(0, size); rest = rest.slice(size); return part; });
        };
        """#

    static let passwordFieldTests = codeFieldTests + "\n" + walletFieldTests + "\n" + #"""
        const signInInputs = target => {
          const form = (target instanceof HTMLInputElement && target.form) || target.closest('form');
          const scope = target.closest('form, dialog, [role=dialog]') || form || target.getRootNode();
          return Array.from(scope.querySelectorAll('input')).filter(e => e.form === form);
        };
        const wasPassword = () => window.__yardletWasPassword || (window.__yardletWasPassword = new WeakSet());
        const passwordWord = /\b(pass\s?(word|code)|passwd|pwd)\b|비밀번호|패스워드|암호|パスワード|密码|密碼/i;
        const passwordLabel = new RegExp('^\\s*(?:' + passwordWord.source + ')\\s*(?:[:：]|$)', 'im');
        const identityWord = /\b(?:user\s?name|e[- ]?mail|(?:user|login|member|account)(?:\s?id)?|otp|code)\b|아이디|회원번호|이메일|계정|사용자명|인증\s?코드|用户名|用戶名|邮箱|メール|ユーザー名/i;
        const join = '\\s*(?:\\b(?:and|or)\\b|[,&/]|또는|혹은|및|와|과|이나|거나|或|和|または|と)\\s*(?:your\\s+)?';
        const pair = (a, b) => '(?:' + a.source + ')' + join + '(?:' + b.source + ')';
        const joinedFields = new RegExp(pair(identityWord, passwordWord) + '|' + pair(passwordWord, identityWord), 'i');
        const passwordPrompt = line => passwordWord.test(line) && !joinedFields.test(line)
          && !/forgot|reset|recover|잊으|재설정|찾기|忘记|忘記|忘れ/i.test(line)
          && (passwordLabel.test(line) || /\b((re[- ]?)?enter|type|confirm|provide)\b|입력|入力|輸入|输入/i.test(line));
        function* promptParts(node, preserveLines = false) {
          if (node.nodeType === Node.TEXT_NODE) {
            yield preserveLines ? node.data : node.data.replace(/\s+/g, ' ');
            return;
          }
          if (!(node instanceof Element) || node.matches('script, style, [hidden], [aria-hidden="true" i]')) return;
          const style = getComputedStyle(node);
          if (style.display === 'none' || style.visibility !== 'visible' || style.opacity === '0'
              || style.contentVisibility === 'hidden') return;
          if (node.matches('a, [role=link]')) { yield '\uFFFC'; return; }
          if (node.matches('br')) { yield '\n'; return; }
          const block = !style.display.startsWith('inline') && style.display !== 'contents';
          if (block) yield '\n';
          const keepLines = /^(pre|break-spaces)/.test(style.whiteSpace);
          for (const child of node.childNodes) yield* promptParts(child, keepLines);
          if (block) yield '\n';
        }
        const singleFieldPrompt = (e, matches) => {
          for (let area = e.parentElement; area && area !== document.documentElement; area = area.parentElement) {
            if (area === document.body && area !== e.parentElement) break;
            const fields = Array.from(area.querySelectorAll(codeOtherFields)).filter(walletShown);
            if (fields.length !== 1 || fields[0] !== e) break;
            let text = '';
            for (const part of promptParts(area)) {
              if (text.length + part.length > 4000) return false;
              text += part;
            }
            if (text.split(/[\n\r.!?。！？]+/).some(matches)) return true;
            if (area.matches('dialog, [role=dialog]') || (area.matches('form') && !area.closest('dialog, [role=dialog]'))) break;
          }
          return false;
        };
        const passwordToken = t => t === 'current-password' || t === 'new-password';
        const passwordPurpose = e => {
          const raw = fieldText(e), words = normalizedFieldWords(raw);
          const tokens = codeAutocomplete(e), namedPassword = passwordWord.test(words);
          const fieldNames = namedPassword ? words.replace(/\b(user|login|account)\b|계정(?!명)/g, ' ') : words;
          if (joinedFields.test(raw) || joinedFields.test(words) || otherFieldNames.test(fieldNames)
              || otherCodeNames.test(words) || codeCardNames.test(words)
              || codeNames.test(words.replace(/\bpasscode\b/g, ''))
              || /\b(code|pin|token|filter|lookup|comment|bio|message|(user|account|member|login)\s?id)\b|사용자명|회원번호|계정명|필터|코드|コード|用户名|用戶名|ユーザー名/.test(words)
              || tokens.some(t => t === 'one-time-code' || (!passwordToken(t) && otherAutocomplete.test(t)))
              || walletKind(e) || e.closest('[role=search], [role=searchbox]') || ['search', 'numeric', 'decimal'].includes(e.inputMode)) return false;
          return namedPassword || tokens.some(passwordToken) || (e.type === 'text' && singleFieldPrompt(e, passwordPrompt));
        };
        const asksForPassword = e => e instanceof HTMLInputElement && ['text', 'email', 'tel', 'url'].includes(e.type)
          && (codeAutocomplete(e).some(passwordToken) || passwordPurpose(e));
        const isPasswordField = e => e instanceof HTMLInputElement && (e.type === 'password'
          || (window.__yardletWasPassword?.has(e) && ['text', 'email', 'tel', ''].includes(e.type))
          || (e.type === 'text' && ['disc', 'circle', 'square'].includes(getComputedStyle(e).webkitTextSecurity)
              && passwordPurpose(e) && !takesCode(e, f => singleFieldPrompt(f, codePrompt))));
        """#

    static let newPasswordTests = passwordFieldTests + "\n" + """
        const passwordFieldsIn = scope => Array.from((scope || document).querySelectorAll('input')).filter(isPasswordField);
        const autocompleteOf = e => (e.getAttribute('autocomplete') || '').toLowerCase().split(/\\s+/);
        const fieldWords = e => [e.name, e.id, e.placeholder, e.getAttribute('aria-label')]
          .concat(Array.from(e.labels || []).map(l => l.textContent)).join(' ');
        const isCurrentPassword = e => autocompleteOf(e).includes('current-password')
          || (!autocompleteOf(e).includes('new-password') && /current|old|existing|기존|현재/i.test(fieldWords(e)));
        const passwordFieldsWith = e => signInInputs(e).filter(isPasswordField)
          .filter(f => f === e || (!f.disabled && !f.readOnly && f.getBoundingClientRect().width > 0));
        // Whether a field to type in (shown or holding a value) stands between the first and the last of the password fields.
        const standApart = passwords => {
          if (passwords.length < 2) return false;
          const inputs = signInInputs(passwords[0]);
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

    static let watchScript = """
        (() => {
          if (window.__yardletVaultWatch) return;
          window.__yardletVaultWatch = true;
          const send = message => { if (typeof window.__yardletVaultOffer === 'function') window.__yardletVaultOffer(JSON.stringify(message)); };
          \(newPasswordTests)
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
                && !isPasswordField(e) && !asksForPassword(e)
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
            const numbered = fields.find(f => f.kind === 'cc-number');
            const number = walletNumberBoxes(numbered && numbered.field, scope).map(f => f.value).join('').replace(/[\\s-]/g, '');
            if (isCardForm(fields) && number && !(window.__yardletVaultSecrets || []).includes(number)) {
              const sentMonth = fields.find(f => f.kind === 'cc-exp-month' && f.field.value);
              const exp = value('cc-exp').match(/(\\d{1,2})\\s*[\\/-]?\\s*(\\d{2,4})$/);
              tell({ kind: 'card', name: value('cc-name'), number,
                     month: exp ? exp[1] : sentMonth ? walletMonth(sentMonth.field) : '',
                     year: exp ? exp[2] : value('cc-exp-year') });
            }
            if (isAddressForm(fields)) {
              const values = {};
              for (const x of fields) {
                if (!x.kind.startsWith('cc-') && x.field.value && !values[x.kind]) values[x.kind] = walletSaid(x.field);
              }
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
                  if (f === field || isPasswordField(f) || window.__yardletWasPassword?.has(f) || !named(f)) continue;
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
                && (isPasswordField(e.target) || (!isCodeField(e.target) && !looksLikeCodeField(e.target)))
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

    static let shownField = """
        const shownField = e => {
          if (!(e instanceof Element) || !e.isConnected || e.disabled || e.readOnly) return false;
          const r = e.getBoundingClientRect();
          if (r.width <= 0 || r.height <= 0) return false;
          if (typeof e.checkVisibility === 'function'
              && !e.checkVisibility({ opacityProperty: true, visibilityProperty: true })) return false;
          const s = getComputedStyle(e);
          return s.visibility !== 'hidden' && s.display !== 'none' && s.opacity !== '0';
        };
        """

    static let showsCodeField = "(() => { \(codeFieldTests) \(shownField) return Array.from(document.querySelectorAll('input'))"
        + ".some(e => shownField(e) && looksLikeCodeField(e)); })()"

    static let remoteCodeTarget = """
        (() => {
          \(codeFieldTests)
          \(shownField)
          const focused = document.activeElement;
          if (shownField(focused) && looksLikeCodeField(focused)) return focused;
          return Array.from(document.querySelectorAll('input')).find(e => shownField(e) && looksLikeCodeField(e)) || null;
        })()
        """

    static func personTarget(codeOnly: Bool) -> String {
        """
        (() => {
          \(passwordFieldTests)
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
          return inputs.find(isPasswordField)
            || inputs.find(e => signInTextTypes.includes(e.type) && looksLikeUsername(e))
            || inputs.find(looksLikeCodeField) || null;
        })()
        """
    }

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
          const nameAC = /^(name|tel(-.+)?)$/;
          const searchWords = /\b(search|query|filter|find|lookup)\b|검색|필터|찾기/i;
          const usernameP = /user|e\s?mail|login|account|아이디|이메일|계정/i;
          const nonAccountWallet = /^(cc-|street-address|address-|postal-code|country|organization|given-name|family-name|additional-name|nickname)/;
          const candidates = fields.slice(0, beforeIndex).reverse().filter(e => {
            if (!tt.includes(e.type) || !e.value || isPasswordField(e) || asksForPassword(e)) return false;
            const r = e.getBoundingClientRect();
            if (r.width <= 0 || r.height <= 0) return false;
            if (typeof e.checkVisibility === 'function') {
              if (!e.checkVisibility({ opacityProperty: true, visibilityProperty: true })) return false;
            } else {
              const s = getComputedStyle(e);
              if (s.visibility === 'hidden' || s.display === 'none' || s.opacity === '0') return false;
            }
            const ac = autocompleteOf(e);
            if (ac.some(t => nonAccountAC.test(t))) return false;
            if (ac.some(t => nameAC.test(t)) && !usernameP.test(uw(e))) return false;
            if (typeof isCodeField === 'function' && isCodeField(e)) return false;
            const w = uw(e);
            if (typeof otherCodeNames !== 'undefined' && otherCodeNames.test(w)) return false;
            if (e.type === 'search' || e.getAttribute('role') === 'searchbox' || searchWords.test(w)) return false;
            if (typeof walletKind === 'function') {
              const wk = walletKind(e);
              if (wk && wk !== 'email') {
                if (nonAccountWallet.test(wk)) return false;
                if (/^(name|tel(-.+)?)$/.test(wk) && !usernameP.test(uw(e))) return false;
              }
            }
            return true;
          });
          if (!candidates.length) return null;
          const emailF = candidates.find(e => e.type === 'email' || autocompleteOf(e).some(t => t === 'email'));
          if (emailF) return emailF;
          const named = candidates.find(e => usernameP.test(uw(e)));
          return named || candidates[0];
        };
    """#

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

    static func personFieldKind(_ cdp: any BrowserAgentCDP, sites: [String]? = nil, timeout: Duration) async -> VaultPickerKind? {
        let kind = """
            function() {
              \(passwordFieldTests)
              \(usernameFieldTests)
              const target = this;
              if (!(target instanceof HTMLInputElement)) return '';
              if (isPasswordField(target)) return 'signIn';
              if (looksLikeCodeField(target)) return 'code';
              if (asksForPassword(target)) return '';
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
              // A text/email field with a username-shaped name (Apple's `#account_name_text_field`) names a sign-in, even
              // when the page hides the password field for its next step. `looksLikeUsername` and `signInFieldWords`
              // share the helpers above, so this side sees the same field the person's fill does.
              const signIn = target.type === 'email' || autocomplete.some(t => ['username', 'email', 'current-password'].includes(t))
                || (signInTextTypes.includes(target.type) && looksLikeUsername(target))
                || (!isCodeField(target) && signInInputs(target).some(e => visible(e) && isPasswordField(e)));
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

    static let personFillFunction = """
        function(username, password, code, origin, fields, secrets) {
          \(passwordFieldTests)
          const kind = typeof code === 'string' && !isPasswordField(this) && (looksLikeCodeField(this) || (isCodeField(this) && typeof password !== 'string'))
            ? 'one_time_code' : 'login';
          return (\(BrowserAgentTools.fillFunction)).call(this, kind, username, password, code, origin, fields, secrets);
        }
        """

    static let typedUsername = """
        (() => {
          \(newPasswordTests)
          \(usernameExtractionHelper)
          const fields = Array.from(document.querySelectorAll('input'));
          const pass = fields.filter(e => isPasswordField(e)).pop();
          if (!pass) return '';
          const user = bestUsernameField(fields, fields.indexOf(pass));
          return user ? user.value : '';
        })()
        """

    static let newPasswordTarget = """
        (() => {
          \(newPasswordTests)
          const focused = document.activeElement;
          if (isPasswordField(focused)) return focused;
          return passwordFieldsIn(document)
            .find(e => newPasswordFields(e).length && e.getBoundingClientRect().width > 0) || null;
        })()
        """

    static let newPasswordContext = """
        function() {
          \(newPasswordTests)
          \(usernameExtractionHelper)
          const target = this;
          if (!isPasswordField(target)) return { isPassword: false };
          const inputs = signInInputs(target);
          const first = newPasswordFields(target)[0] || target;
          const user = bestUsernameField(inputs, inputs.indexOf(first));
          return { isPassword: true, rules: target.getAttribute('passwordrules') || '', minLength: target.minLength,
                   maxLength: target.maxLength, username: user ? user.value.trim() : '' };
        }
        """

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

    enum NewPasswordFill { case filled, nothing, unanswered }

    static func fillNewPassword(_ cdp: any BrowserAgentCDP, frame: VaultFillFrame, fills: BrowserVaultFills,
                                into objectID: String, password: String, timeout: Duration = .seconds(10)) async -> NewPasswordFill {
        guard (try? await shownFrame(cdp, timeout: timeout))?.loaderID == frame.pageLoaderID else { return .nothing }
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
            guard answer?["error"] != nil else { return .unanswered }
            fills.withdraw(record)
            return .nothing
        }
        if let now = try? await shownFrame(cdp, timeout: timeout), now.loaderID != frame.pageLoaderID {
            fills.record(BrowserAgentVaultFill(loaderID: now.loaderID, eventMark: record.eventMark))
        }
        return .filled
    }

    static let secretKinds: Set<String> = ["password", "secret_field", "one_time_code"]

    static func json(_ fields: [VaultFormField]?) -> JSONValue {
        guard let fields, !fields.isEmpty else { return .null }
        return .array(fields.map { .object(["id": .string($0.id), "name": .string($0.name), "label": .string($0.label),
                                             "value": .string($0.value)]) })
    }

    static let walletFillFunction = """
        function(values, secret, origin) {
          \(walletFieldTests)
          \(walletChoices)
          if (location.origin !== origin) return { error: 'moved' };
          const card = Object.keys(values).some(k => k.startsWith('cc-'));
          const focused = document.activeElement;
          const scope = walletKind(focused) ? walletScope(focused) : null;
          const fields = walletFields(scope).filter(x => x.kind.startsWith('cc-') === card && x.kind !== 'cc-csc');
          const languages = [document.documentElement.lang, navigator.language].filter(Boolean);
          const put = (e, kind, v) => {
            e.focus();
            if (e instanceof HTMLSelectElement) {
              const options = Array.from(e.options, o => ({ value: o.value, text: o.text }));
              const option = e.options[walletOption(kind, v, options, languages)];
              if (!option || option.disabled) return false;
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
              return walletExpiry(v, values['cc-exp-year'] || '', e.maxLength, e.placeholder);
            }
            if (kind === 'cc-exp-year' && e instanceof HTMLInputElement && e.maxLength === 2) return v.slice(-2);
            if (kind === 'street-address' && !(e instanceof HTMLTextAreaElement)) return v.split('\\n').join(' ');
            return v;
          };
          const secrets = [], kinds = [];
          for (const x of fields) {
            const v = values[x.kind];
            if (typeof v !== 'string' || !v || kinds.includes(x.kind)) continue;
            const boxes = x.kind === 'cc-number' ? walletNumberBoxes(x.field, scope) : [x.field];
            if (boxes.length > 1 || (x.kind === 'cc-number' && x.field.maxLength > 0 && x.field.maxLength <= 6)) {
              const parts = walletParts(v, boxes.map(box => box.maxLength));
              if (!parts || boxes.some(box => box.value)) continue;
              boxes.forEach((box, i) => { if (parts[i]) put(box, x.kind, parts[i]); });
              kinds.push(x.kind);
              if (secret) secrets.push(...boxes);
              continue;
            }
            if (!put(x.field, x.kind, shaped(x.field, x.kind, v))) continue;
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

    static func fillWallet(_ cdp: any BrowserAgentCDP, frame: (id: String, loaderID: String, origin: String),
                           fills: BrowserVaultFills, values: [String: String], secret: Bool,
                           timeout: Duration = .seconds(10)) async -> [String]? {
        guard let context = try? await vaultWorld(cdp, frame: frame.id, timeout: timeout),
              (try? await shownFrame(cdp, timeout: timeout))?.loaderID == frame.loaderID else { return nil }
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
        if secret, answer?["error"] != nil || kinds?.isEmpty == true { fills.withdraw(record) }
        return kinds
    }

    static func mainFrame(_ cdp: any BrowserAgentCDP, timeout: Duration) async throws
        -> (id: String, loaderID: String, origin: String) {
        for _ in 0..<3 {
            let mark = cdp.eventLogMark
            let tree = try await cdp.send("Page.getFrameTree", [:], timeout: timeout)
            let frame = tree["frameTree"]?["frame"]
            var origin = shownOrigin(of: frame)
            if VaultSite.needsCertificate(origin) {
                let certificate = await VaultPageCertificate.read(cdp, timeout: timeout)
                if cdp.events(since: mark).contains(where: BrowserVaultFills.isMainNavigation) { continue }
                guard let certificate else { throw VaultPageCertificate.unread }
                origin = certificate.origin(ofPage: origin)
            }
            return (frame?["id"]?.stringValue ?? "", frame?["loaderId"]?.stringValue ?? "", origin)
        }
        throw VaultPageCertificate.unread
    }

    static func shownFrame(_ cdp: any BrowserAgentCDP, timeout: Duration) async throws -> (id: String, loaderID: String) {
        let frame = try await cdp.send("Page.getFrameTree", [:], timeout: timeout)["frameTree"]?["frame"]
        return (frame?["id"]?.stringValue ?? "", frame?["loaderId"]?.stringValue ?? "")
    }

    private static func shownOrigin(of frame: JSONValue?) -> String {
        securityOrigin(of: frame) ?? frame?["url"]?.stringValue.flatMap(VaultSite.origin(of:)) ?? ""
    }

    static func securityOrigin(of frame: JSONValue?) -> String? {
        frame?["securityOrigin"]?.stringValue.flatMap { VaultSite.origin(of: $0) == nil ? nil : $0 }
    }

    static func frames(_ cdp: any BrowserAgentCDP, sessions: [String]? = nil, timeout: Duration) async throws -> [VaultFrame] {
        try await frames(cdp, sessions: sessions, readsCertificate: true, timeout: timeout)
    }

    static func shownPlaces(_ cdp: any BrowserAgentCDP, timeout: Duration) async throws -> [VaultFrame.Place] {
        try await frames(cdp, sessions: nil, readsCertificate: false, timeout: timeout).map(\.place)
    }

    private static func frames(_ cdp: any BrowserAgentCDP, sessions: [String]?, readsCertificate: Bool, timeout: Duration) async throws
        -> [VaultFrame] {
        let attached = cdp.frameSessions
        let remote = Set(attached.map(\.frameID))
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
        var certificate = VaultPageCertificate.trusted
        if readsCertificate, VaultSite.needsCertificate(shownOrigin(of: trees[nil]?["frameTree"]?["frame"])) {
            guard let read = await VaultPageCertificate.read(cdp, timeout: timeout) else { throw VaultPageCertificate.unread }
            certificate = read
        }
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
        func parentFrameIDByDOM(of frameID: String, parentSession: String?) async -> String? {
            let wait = min(timeout, .seconds(5))
            guard let owner = try? await cdp.send("DOM.getFrameOwner", ["frameId": .string(frameID)],
                                                  session: parentSession, timeout: wait),
                  let backendNodeID = owner["backendNodeId"]?.integerValue,
                  let document = try? await cdp.send("DOM.getDocument",
                                                     ["depth": .integer(-1), "pierce": .bool(true)],
                                                     session: parentSession, timeout: wait),
                  let root = document["root"] else { return nil }
            func search(_ node: JSONValue, docFrameID: String?) -> String? {
                if node["backendNodeId"]?.integerValue == backendNodeID { return docFrameID }
                for child in node["children"]?.arrayValue ?? [] {
                    if let found = search(child, docFrameID: docFrameID) { return found }
                }
                for root in node["shadowRoots"]?.arrayValue ?? [] {
                    if let found = search(root, docFrameID: docFrameID) { return found }
                }
                if let contentDoc = node["contentDocument"] {
                    let nested = node["frameId"]?.stringValue ?? contentDoc["frameId"]?.stringValue
                    if let found = search(contentDoc, docFrameID: nested) { return found }
                }
                return nil
            }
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
                guard let frame = node["frame"], let id = frame["id"]?.stringValue, isRoot || !remote.contains(id) else { continue }
                let main = session == nil && isRoot
                let origin = main ? certificate.origin(ofPage: shownOrigin(of: frame))
                    : certificate.origin(ofFrame: securityOrigin(of: frame) ?? "")
                let parentID: String?
                if main {
                    parentID = nil
                } else if isRoot, let session, let attached = sessionsByID[session] {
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
            guard !frames.isEmpty else { throw BrowserAgentToolError("The browser did not describe the page.") }
        }
        return frames
    }

    static func sessions(to session: String?, in cdp: any BrowserAgentCDP) -> [String] {
        var chain: [String] = []
        var current = session
        while let id = current, chain.count < 32, !chain.contains(id) {
            chain.insert(id, at: 0)
            current = cdp.frameSessions.first { $0.id == id }?.parent
        }
        return chain
    }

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

    static func fillFrames(_ cdp: any BrowserAgentCDP, sites: [String]?, timeout: Duration) async throws -> [VaultFillFrame] {
        fillFrames(of: try await frames(cdp, sessions: sites == nil ? [] : nil, timeout: timeout), sites: sites)
    }

    static func fillFrames(of all: [VaultFrame], sites: [String]?) -> [VaultFillFrame] {
        guard let main = all.first else { return [] }
        let framed = all.dropFirst().compactMap { frame -> VaultFillFrame? in
            guard let sites, let around = origins(around: frame, in: all),
                  VaultSite.matches(sites, origins: [frame.origin] + around) else { return nil }
            return VaultFillFrame(frame: frame, framedBy: around, pageLoaderID: main.loaderID)
        }
        return [VaultFillFrame(frame: main, framedBy: [], pageLoaderID: main.loaderID)] + framed
    }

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
            if trustedSameSite == nil { trustedSameSite = (frame, objectID) }
        }
        return sameOrigin ?? trustedSameSite
    }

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

    static func stillShows(_ frame: VaultFillFrame, on cdp: any BrowserAgentCDP, timeout: Duration) async -> Bool {
        guard !frame.isMain else { return true }
        guard let all = try? await frames(cdp, sessions: sessions(to: frame.frame.session, in: cdp), timeout: timeout),
              all.first?.loaderID == frame.pageLoaderID,
              let now = all.first(where: { $0.place == frame.frame.place }) else { return false }
        return now.loaderID == frame.frame.loaderID && now.origin == frame.frame.origin
            && origins(around: now, in: all) == frame.framedBy
    }

    static func shows(_ page: String, _ cdp: any BrowserAgentCDP, timeout: Duration = .seconds(10)) async -> Bool {
        let tree = try? await cdp.send("Page.getFrameTree", [:], timeout: timeout)
        return BrowserURLPolicy.sameAddress(tree?["frameTree"]?["frame"]?["url"]?.stringValue, page)
    }

    static func showing(_ page: String, _ cdp: any BrowserAgentCDP, sites: [[String]],
                        timeout: Duration = .seconds(10)) async -> String? {
        guard let all = try? await frames(cdp, timeout: timeout), let main = all.first else { return nil }
        if BrowserURLPolicy.sameAddress(main.url, page) { return page }
        let framed = sites.contains { sites in
            fillFrames(of: all, sites: sites).dropFirst().contains { BrowserURLPolicy.sameAddress($0.frame.url, page) }
        }
        return framed ? main.url : nil
    }

    static func vaultWorld(_ cdp: any BrowserAgentCDP, frame: String, session: String? = nil,
                           timeout: Duration) async throws -> Int64 {
        let world = try await cdp.send("Page.createIsolatedWorld", [
            "frameId": .string(frame), "worldName": .string(BrowserAgentTools.vaultWorldName)
        ], session: session, timeout: timeout)
        guard let context = world["executionContextId"]?.integerValue else { throw BrowserAgentToolError("no context") }
        return context
    }

    static func installWatch(_ cdp: any BrowserAgentCDP, timeout: Duration = .seconds(10)) async {
        _ = try? await cdp.attachFrames()
        await installWatch(cdp, session: nil, timeout: timeout)
        for session in cdp.frameSessions {
            await installWatch(cdp, session: session.id, timeout: timeout)
        }
    }

    static func installWatchForAttached(_ cdp: any BrowserAgentCDP, session: String, timeout: Duration = .seconds(10)) async {
        await installWatch(cdp, session: session, timeout: timeout)
    }

    private static func installWatch(_ cdp: any BrowserAgentCDP, session: String?, timeout: Duration) async {
        _ = try? await cdp.send("Runtime.enable", [:], session: session, timeout: timeout)
        _ = try? await cdp.send("Page.enable", [:], session: session, timeout: timeout)
        _ = try? await cdp.send("Runtime.addBinding", [
            "name": .string(offerBinding), "executionContextName": .string(BrowserAgentTools.vaultWorldName)
        ], session: session, timeout: timeout)
        _ = try? await cdp.send("Page.addScriptToEvaluateOnNewDocument", [
            "source": .string(watchScript), "worldName": .string(BrowserAgentTools.vaultWorldName)
        ], session: session, timeout: timeout)
        guard let tree = try? await cdp.send("Page.getFrameTree", [:], session: session, timeout: timeout),
              let id = tree["frameTree"]?["frame"]?["id"]?.stringValue, !id.isEmpty,
              let context = try? await vaultWorld(cdp, frame: id, session: session, timeout: timeout) else { return }
        _ = try? await cdp.send("Runtime.evaluate", ["expression": .string(watchScript), "contextId": .integer(context)],
                                session: session, timeout: timeout)
    }

    @discardableResult
    static func fillForPerson(_ cdp: any BrowserAgentCDP, frame: (id: String, loaderID: String, origin: String),
                              sites: [String]? = nil, codeSites: [String]? = nil, fills: BrowserVaultFills,
                              username: String?, password: String?, code: String?, fields: [VaultFormField]? = nil,
                              secretFields: [VaultFormField]? = nil, codeOnly: Bool = false,
                              timeout: Duration = .seconds(10)) async -> Bool {
        await filledKinds(cdp, frame: frame, sites: sites, codeSites: codeSites, fills: fills, username: username,
                          password: password, code: code, fields: fields, secretFields: secretFields, codeOnly: codeOnly,
                          timeout: timeout) != nil
    }

    static func fillCode(_ cdp: any BrowserAgentCDP, frame: (id: String, loaderID: String, origin: String),
                         fills: BrowserVaultFills, code: String, timeout: Duration = .seconds(10)) async -> Bool {
        await filledKinds(cdp, frame: frame, fills: fills, username: nil, password: nil, code: code, codeOnly: true,
                          target: remoteCodeTarget, timeout: timeout)?.contains("one_time_code") == true
    }

    private static func filledKinds(_ cdp: any BrowserAgentCDP, frame: (id: String, loaderID: String, origin: String),
                                    sites: [String]? = nil, codeSites: [String]? = nil, fills: BrowserVaultFills,
                                    username: String?, password: String?, code: String?, fields: [VaultFormField]? = nil,
                                    secretFields: [VaultFormField]? = nil, codeOnly: Bool, target: String? = nil,
                                    timeout: Duration) async -> [String]? {
        func takesCode(_ frame: VaultFillFrame) -> Bool {
            frame.isMain || codeSites.map { VaultSite.matches($0, origins: [frame.frame.origin] + frame.framedBy) } ?? true
        }
        guard !frame.loaderID.isEmpty,
              let frames = try? await fillFrames(cdp, sites: sites, timeout: timeout).filter({ !codeOnly || takesCode($0) }),
              frames.first?.pageLoaderID == frame.loaderID, frames.first?.frame.origin == frame.origin,
              let field = await personField(cdp, in: frames, target: target ?? personTarget(codeOnly: codeOnly), timeout: timeout),
              (try? await shownFrame(cdp, timeout: timeout))?.loaderID == frame.loaderID else { return nil }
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
        guard secret else { return kinds }
        if let kinds, !kinds.contains(where: VaultPageScripts.secretKinds.contains) {
            fills.withdraw(record)
        } else if let now = try? await shownFrame(cdp, timeout: timeout), now.loaderID != frame.loaderID {
            fills.record(BrowserAgentVaultFill(loaderID: now.loaderID, eventMark: record.eventMark))
        }
        return kinds
    }

    static func spellings(ofSetupKey key: Data) -> [String] {
        let whole = Base32.encode(key)
        guard whole.count >= VaultScrubList.shortest else { return [] }
        let grouped = stride(from: 0, to: whole.count, by: 4).map { start in
            String(whole.dropFirst(start).prefix(4))
        }.joined(separator: " ")
        return [whole, whole.lowercased(), grouped, grouped.lowercased()]
    }

    @discardableResult
    static func noteSecretsShown(_ secrets: [String], on cdp: any BrowserAgentCDP, fills: BrowserVaultFills,
                                 in place: VaultFrame.Place? = nil, timeout: Duration = .seconds(10)) async -> Bool {
        guard let frame = try? await shownFrame(cdp, timeout: timeout) else { return false }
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

    static func hasCodeField(_ cdp: any BrowserAgentCDP, timeout: Duration = .seconds(10)) async -> Bool {
        guard let frame = try? await shownFrame(cdp, timeout: timeout),
              let context = try? await vaultWorld(cdp, frame: frame.id, timeout: timeout),
              let found = try? await cdp.send("Runtime.evaluate", [
                  "expression": .string(showsCodeField),
                  "contextId": .integer(context), "returnByValue": .bool(true)
              ], timeout: timeout) else { return false }
        return found["result"]?["value"]?.boolValue == true
    }

    static func focusMayBePassword(_ cdp: any BrowserAgentCDP, timeout: Duration = .seconds(10)) async -> Bool {
        guard let frame = try? await shownFrame(cdp, timeout: timeout),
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
        return e && e.tagName === 'INPUT' && (e.type === 'password' || window.__yardletWasPassword?.has(e)
          || ['disc', 'circle', 'square'].includes(getComputedStyle(e).webkitTextSecurity)) ? 'password' : 'other'; })()
        """

    static func typedUsername(_ cdp: any BrowserAgentCDP, timeout: Duration = .seconds(10)) async -> String {
        guard let frame = try? await shownFrame(cdp, timeout: timeout),
              let context = try? await vaultWorld(cdp, frame: frame.id, timeout: timeout),
              let value = try? await cdp.send("Runtime.evaluate", [
                  "expression": .string(typedUsername), "contextId": .integer(context), "returnByValue": .bool(true)
              ], timeout: timeout) else { return "" }
        return value["result"]?["value"]?.stringValue ?? ""
    }
}

enum VaultSetupText {
    private static let address = try! NSRegularExpression(pattern:
        "(otpauth(?:-migration)?(?::|%3A)(?://|%2F%2F)[^\\s\"'<>]*?(?:[?&]|%3F|%26)(?:secret|data)(?:=|%3D))"
        + "((?:[^&\\s\"'<>%]|%(?!26)[0-9A-Fa-f]{2})+)", options: [.caseInsensitive])

    static func scrub(_ text: String) -> String {
        guard mentionsSetup(text) else { return text }
        return address.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text),
                                                withTemplate: "$1[saved value]")
    }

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
    static let vaultWorldName = "yardlet-vault"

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
        let field = try await vaultField(ref, element, on: page)
        let frame = field.frame
        let objectID = field.objectID
        try refuseUntrusted([frame.frame.origin] + frame.framedBy, kind, itemName: itemName, vault, sessionID: sessionID)
        if kind == .newPassword {
            return try await fillNewPassword(vault, itemName: itemName, ref: ref, objectID: objectID, frame: frame,
                                             submit: arguments["submit"]?.boolValue, on: page, sessionID: sessionID)
        }
        let session = frame.frame.session

        var request = VaultFillRequest(sessionID: sessionID, itemName: itemName, kind: kind, origin: frame.frame.origin)
        request.framedBy = frame.framedBy
        request.afterAgentScript = page.scriptMayReach(frame.pageLoaderID)
        var kept = ""
        if kind == .oneTimeCode, let setup = await setupShown(on: page, objectID: objectID, in: frame, sessionID: sessionID) {
            if let refusal = vault.refusalToKeepASetup(request) { throw BrowserAgentToolError(refusal.message, refusal.failure) }
            let item = try await askToKeep(setup, origin: frame.frame.origin, on: page, sessionID: sessionID)
            request.itemID = item.id
            kept = "The person saved the page's two-factor setup in “\(item.name)”. "
        }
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
        guard (try? await mainFrame(of: page))?.loaderID == frame.pageLoaderID,
              await VaultPageScripts.stillShows(frame, on: page.cdp, timeout: commandTimeout) else {
            vault.record(grant, for: request, filled: [], failure: "The page navigated before the fill.")
            throw BrowserAgentToolError("The page navigated before Yardlet could fill it; nothing was filled.")
        }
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

    func refuseUntrusted(_ origins: [String], _ kind: VaultFillKind, itemName: String?, _ vault: VaultCenter,
                         sessionID: UUID) throws {
        guard let untrusted = origins.first(where: VaultSite.isUntrusted) else { return }
        let message = "A certificate on this page (\(VaultSite.host(of: untrusted))) is not trusted, so Yardlet's password "
            + "manager does not work here. Tell the person; do not ask them for the password."
        vault.recordRefusal(VaultFillRequest(sessionID: sessionID, itemName: itemName, kind: kind, origin: untrusted), message)
        throw BrowserAgentToolError(message, AgentToolFailure(.refused, retry: .no))
    }

    private func setupShown(on page: BrowserAgentPage, objectID: String, in frame: VaultFillFrame,
                            sessionID: UUID) async -> OneTimeCodeSetup? {
        guard let vault, vault.isAllowedBuild, vault.isEnabled else { return nil }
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
        await vault.openForCodes(on: frame.frame.origin, sessionID: sessionID)
        for setup in setups {
            if vault.isClosed { new.append(setup) } else if await !vault.holds(setup.secret) { new.append(setup) }
        }
        return new.count == 1 ? new[0] : nil
    }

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
                "Save the two-factor code the agent set up for %@, so that it can fill its codes.", host), notice: notice, code: nil)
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

    static func chosenNote(_ grant: VaultFillGrant, host: String) -> String {
        guard let chosen = grant.chosen else { return "" }
        return " Of the \(chosen.among) items saved for \(host), Yardlet took \(VaultCenter.label(grant.item)) because "
            + "\(chosen.reason); to sign in with another, call again with its item."
    }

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
        guard (try? await mainFrame(of: page))?.loaderID == frame.pageLoaderID,
              await VaultPageScripts.stillShows(frame, on: page.cdp, timeout: commandTimeout),
              let site = VaultSite.suggestion(for: origin, suffixes: vault.suffixes) else {
            throw BrowserAgentToolError("The page navigated before Yardlet could fill it; nothing was filled or saved.")
        }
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

    func vaultFilledDocument(_ page: BrowserAgentPage) -> Bool {
        page.vaultFills.holdShownDocument(
            in: page.cdp.eventLog,
            startMark: page.cdp.eventLogStartMark,
            lastMainNavigation: page.cdp.lastMainNavigation)
    }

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

    func vaultSecretNodes(on page: BrowserAgentPage) async -> Set<BrowserAgentSnapshot.Ref>? {
        guard vaultFilledDocument(page) else { return [] }
        let group = "yardlet-vault-secrets"
        guard let frame = try? await mainFrame(of: page) else { return nil }
        var places = [VaultFrame.Place(id: frame.id, session: nil)]
        let filled = Set(page.vaultFills.fills.compactMap(\.frame))
        if !filled.isEmpty {
            guard let present = try? await VaultPageScripts.shownPlaces(page.cdp, timeout: commandTimeout) else { return nil }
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

    private func mainFrame(of page: BrowserAgentPage) async throws -> (id: String, loaderID: String) {
        let tree = try await send(page, "Page.getFrameTree")
        let frame = tree["frameTree"]?["frame"]
        guard let id = frame?["id"]?.stringValue else { throw BrowserAgentToolError("The browser did not describe the page.") }
        return (id, frame?["loaderId"]?.stringValue ?? "")
    }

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
        var childError: Error?
        for frame in frames where frame.session == element.session {
            let isRoot = frame.place == root
            guard let around = VaultPageScripts.origins(around: frame, in: frames) else {
                if isRoot { throw refusal }
                continue
            }
            let place = VaultFillFrame(frame: frame, framedBy: around, pageLoaderID: main.loaderID)
            do {
                guard let asked = try await vaultObject(ref, element, in: frame, world: Self.vaultWorldName + "-" + frame.id, on: page),
                      try await callInVaultWorld(page, asked, own, session: frame.session, ref: ref).boolValue == true
                else { continue }
                guard let objectID = try await vaultObject(ref, element, in: frame, world: Self.vaultWorldName, on: page) else {
                    throw refusal
                }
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

    private func vaultObject(_ ref: String, _ element: BrowserAgentSnapshot.Ref, in frame: VaultFrame, world: String,
                             on page: BrowserAgentPage) async throws -> String? {
        let made = try await send(page, "Page.createIsolatedWorld", [
            "frameId": .string(frame.id), "worldName": .string(world)
        ], session: frame.session)
        guard let contextID = made["executionContextId"]?.integerValue else {
            throw BrowserAgentToolError("The browser did not open a context to fill the page in.")
        }
        let resolved = try await send(page, "DOM.resolveNode", [
            "backendNodeId": .integer(Int64(element.node)), "executionContextId": .integer(contextID)
        ], session: frame.session, ref: ref)
        return resolved["object"]?["objectId"]?.stringValue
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
        case "unprotected password field": "\(ref) asks for a password but is not a protected password field. Use browser_handoff so the person can enter it."
        case "not a password field": "\(ref) is not a password field."
        default: "The fill did not run on this page."
        }
    }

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
          const secret = [], values = [], kinds = [];
          \(VaultPageScripts.newPasswordTests)
          const put = (e, v, accepts) => {
            e.focus();
            if (accepts && (!e.isConnected || e.ownerDocument !== document || !accepts(e))) return false;
            setter.call(e, v);
            e.dispatchEvent(new InputEvent('input', { bubbles: true, inputType: 'insertReplacementText' }));
            e.dispatchEvent(new Event('change', { bubbles: true }));
            return true;
          };
          const putPassword = (e, v) => {
            if (!put(e, v, isPasswordField)) return false;
            (window.__yardletVaultPasswords ||= new Set()).add(v);
            secret.push(e); values.push(v);
            return true;
          };
          const isInput = e => e instanceof HTMLInputElement;
          if (kind === 'login') {
            \(VaultPageScripts.usernameFieldTests)
            if (!isPasswordField(target) && asksForPassword(target)) return { error: 'unprotected password field' };
            const inputs = signInInputs(target).filter(e => !e.disabled && !e.readOnly && visible(e));
            const same = (a, b) => !!a && !!b && a.toLowerCase() === b.toLowerCase();
            const labelOf = e => (Array.from(e.labels || []).map(l => l.textContent).join(' ') || e.getAttribute('aria-label')
              || e.placeholder || '').replace(/\\s+/g, ' ').trim().slice(0, 80);
            const isField = (e, f) => same(e.id, f.id) || same(e.getAttribute('name'), f.name) || same(labelOf(e), f.label);
            // The sign-in's other secrets (an organization's ID and password in masked fields), each into the password
            // field of the same id, name or label; the password goes into one none of them takes.
            const secretFields = [];
            for (const f of Array.isArray(secrets) ? secrets : []) {
              const field = f && typeof f.value === 'string' && f.value
                && inputs.find(e => isPasswordField(e) && !secretFields.some(x => x.field === e) && isField(e, f));
              if (field) secretFields.push({ field, value: f.value });
            }
            const free = e => isPasswordField(e) && !secretFields.some(x => x.field === e);
            const passwordField = free(target) ? target : inputs.find(free);
            const plainField = e => !isPasswordField(e) && !asksForPassword(e);
            const userCandidate = e => isInput(e) && textTypes.includes(e.type) && plainField(e);
            let userField = null;
            if (userCandidate(target)) {
              userField = target;
            } else {
              // A password field hidden for the next step (`visible` filtered it out) gives `inputs.indexOf` -1, and
              // `inputs.slice(0, -1)` would then drop the one username field the page is showing. The guard keeps the
              // list whole and falls back to the shared `looksLikeUsername` helper (`e.type === 'email'` is its own
              // branch there, so an email field is picked without requiring `usernameWords` to match its name too).
              const passwordIndex = passwordField ? inputs.indexOf(passwordField) : -1;
              userField = inputs.find(e => userCandidate(e) && autocompleteOf(e).includes('username'))
                || (passwordIndex > 0 ? inputs.slice(0, passwordIndex).reverse().find(userCandidate) : null)
                || inputs.find(e => userCandidate(e) && looksLikeUsername(e));
            }
            if (!passwordField && !userField && !secretFields.length) return { error: 'no sign-in field' };
            if (typeof password === 'string' && passwordField) {
              if (!putPassword(passwordField, password)) return { error: 'unprotected password field' };
              kinds.push('password');
            }
            for (const x of secretFields) {
              if (putPassword(x.field, x.value)) kinds.push('secret_field');
            }
            if (typeof username === 'string' && userField && put(userField, username, userCandidate)) kinds.push('username');
            // The item's other fields (an account ID), each into the empty field of the same id, name or label.
            for (const f of Array.isArray(fields) ? fields : []) {
              const field = inputs.find(e => e !== userField && plainField(e) && (textTypes.includes(e.type) || e.type === 'number') && !e.value
                && isField(e, f));
              if (field && typeof f.value === 'string' && put(field, f.value, plainField)) kinds.push('field');
            }
            if (!kinds.length) return { error: 'nothing to fill' };
          } else if (kind === 'one_time_code') {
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
            if (!isPasswordField(target) || typeof password !== 'string') return { error: 'not a password field' };
            const fields = newPasswordFields(target);
            for (const e of fields.length ? fields : [target]) {
              if (putPassword(e, password)) madePasswords().add(e);
            }
            if (!secret.length) return { error: 'unprotected password field' };
            kinds.push(secret.length > 1 ? 'new_password_and_confirmation' : 'new_password');
          }
          window.__yardletVault = (window.__yardletVault || []).concat(secret);
          window.__yardletVaultSecrets = (window.__yardletVaultSecrets || []).concat(values);
          return { kinds };
        }
        """

    struct FormTarget: Equatable {
        var action: String
        var method: String
    }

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

    static func isItemDestination(_ destination: String, of item: VaultItem) -> Bool {
        if destination.lowercased().hasPrefix("javascript:") { return true }
        guard let origin = VaultSite.origin(of: destination) else { return false }
        return item.sites.contains { VaultSite.matches($0, origin: origin) }
    }

    static let addressRisk = "the form sends its fields in the page's address (it has no method=\"post\"), which would "
        + "put the password there."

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

    static let submitFunction = """
        function() {
          const form = (this instanceof HTMLInputElement && this.form) || this.closest('form');
          if (!form) return 'no form';
          const button = Array.from(form.querySelectorAll('button, input[type=submit], input[type=image]'))
            .find(b => b.form === form && (b.type || 'submit') === 'submit' && !b.disabled);
          const get = (type, name, e) => Object.getOwnPropertyDescriptor(type.prototype, name).get.call(e);
          const method = button && button.hasAttribute('formmethod') ? button.formMethod : get(HTMLFormElement, 'method', form);
          if (method === 'get') {
            \(VaultPageScripts.passwordFieldTests)
            if (Array.from(get(HTMLFormElement, 'elements', form)).some(e => e.value &&
                (isPasswordField(e) || window.__yardletVaultPasswords?.has(e.value)))) return 'address';
          }
          if (button) button.click(); else if (form.requestSubmit) form.requestSubmit(); else form.submit();
          return 'submitted';
        }
        """
}
