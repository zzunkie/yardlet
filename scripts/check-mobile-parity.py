#!/usr/bin/env python3
"""Checks that the phone apps keep to their contract (mobile-contract/README.md).

    python3 -I scripts/check-mobile-parity.py [--android-repo DIR] [--print-lock]

Without arguments it checks this repository alone: the contract's files and their shape, that the manifest lists
exactly the requests the iPhone app sends, and that the iPhone app's palette, metrics and widget policy are the
contract's. It prints the parity debt (what one app has and the other lacks) and fails when an entry has no reason.

--android-repo also checks an Android checkout: its vendored copy against contract-lock.json, the requests its
Frames.kt defines, the screens the manifest names, its Theme.kt palette and its widget policy. A difference the
manifest tracks as open debt is reported without failing; one it does not track fails.

--print-lock prints the contract-lock.json that matches this checkout's contract, for Android to vendor with it.

Standard library only, so CI runs it without installing anything.
"""

import argparse
import hashlib
import json
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
CONTRACT = ROOT / "mobile-contract"
IOS = ROOT / "Apps" / "iOS"
PROTOCOL = ROOT / "Sources" / "YardletRemote" / "RemoteProtocol.swift"
HARNESS_SWITCH = ROOT / "Sources" / "YardletRemote" / "RemoteHarnessSwitch.swift"
IOS_CLIENT = [ROOT / "Sources" / "YardletRemote" / "RemoteHostConnection.swift"]
THEME = IOS / "Yardlet" / "Views" / "YardletTheme.swift"
WIDGET = IOS / "Yardlet" / "Views" / "WidgetView.swift"

STATUSES = {"shipped", "partial", "missing", "not_applicable"}
HAS = {"shipped", "partial"}
CONTRACT_FILES = ["manifest.json", "tokens.json", "widget-policy.json"]


class Report:
    def __init__(self):
        self.errors = []
        self.notes = []

    def fail(self, message):
        self.errors.append(message)

    def note(self, message):
        self.notes.append(message)


def load(path, report):
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError) as error:
        report.fail(f"{path.relative_to(ROOT)}: {error}")
        return None


def check_manifest(manifest, report):
    if not isinstance(manifest, dict):
        return
    if manifest.get("schema") != 1:
        report.fail("manifest.json: schema must be 1")
    if set(manifest.get("statuses", [])) != STATUSES:
        report.fail(f"manifest.json: statuses must be {sorted(STATUSES)}")
    seen = set()
    for feature in manifest.get("features", []):
        fid = feature.get("id")
        if not isinstance(fid, str) or not fid:
            report.fail(f"manifest.json: a feature without an id: {feature}")
            continue
        if fid in seen:
            report.fail(f"manifest.json: {fid} is listed twice")
        seen.add(fid)
        for key in ("area", "requests", "ios", "android", "parity_required", "tracking"):
            if key not in feature:
                report.fail(f"manifest.json: {fid} has no {key}")
        if not isinstance(feature.get("requests"), list):
            report.fail(f"manifest.json: {fid} requests must be a list")
        for side in ("ios", "android"):
            if feature.get(side) not in STATUSES:
                report.fail(f"manifest.json: {fid} {side} is {feature.get(side)!r}, not one of {sorted(STATUSES)}")
        if not isinstance(feature.get("parity_required"), bool):
            report.fail(f"manifest.json: {fid} parity_required must be true or false")
        tracking = feature.get("tracking")
        if tracking is not None and not isinstance(tracking, str):
            report.fail(f"manifest.json: {fid} tracking must be text or null")
    screens = set()
    for screen in manifest.get("screens", []):
        sid = screen.get("id")
        if not sid or sid in screens:
            report.fail(f"manifest.json: screen {sid!r} has no id or is listed twice")
        screens.add(sid)
        for side in ("ios", "android"):
            if not screen.get(side):
                report.fail(f"manifest.json: screen {sid} names no {side} file")
        for path in screen.get("ios", []):
            if not (IOS / path).is_file():
                report.fail(f"manifest.json: screen {sid}: Apps/iOS/{path} does not exist")
    exceptions = set()
    for exception in manifest.get("platform_exceptions", []):
        eid = exception.get("id")
        if not eid or eid in exceptions:
            report.fail(f"manifest.json: platform exception {eid!r} has no id or is listed twice")
        exceptions.add(eid)
        for key in ("ios", "android", "reason"):
            if not exception.get(key):
                report.fail(f"manifest.json: platform exception {eid} has no {key}")
    overlap = seen & exceptions
    if overlap:
        report.fail(f"manifest.json: {sorted(overlap)} are both a feature and a platform exception")


HEX = re.compile(r"^#[0-9A-F]{6}$")


def check_tokens(tokens, report):
    if not isinstance(tokens, dict):
        return
    if tokens.get("schema") != 1:
        report.fail("tokens.json: schema must be 1")
    for group in ("palette", "status"):
        entries = tokens.get(group)
        if not isinstance(entries, dict) or not entries:
            report.fail(f"tokens.json: {group} is missing")
            continue
        for name, entry in entries.items():
            for mode in ("light", "dark"):
                if not isinstance(entry.get(mode), str) or not HEX.match(entry[mode]):
                    report.fail(f"tokens.json: {group}.{name}.{mode} is not #RRGGBB in capitals")
            if "android" not in entry:
                report.fail(f"tokens.json: {group}.{name} has no android name (null when Android has none)")
    for alias, target in tokens.get("aliases", {}).items():
        if target not in tokens.get("palette", {}):
            report.fail(f"tokens.json: alias {alias} names {target}, which the palette lacks")
    if not isinstance(tokens.get("metrics"), dict):
        report.fail("tokens.json: metrics is missing")
    typography = tokens.get("typography", {})
    for side in ("ios", "android"):
        if not isinstance(typography.get(side), dict):
            report.fail(f"tokens.json: typography.{side} is missing")


def check_widget_policy(policy, report):
    if not isinstance(policy, dict):
        return
    if policy.get("schema") != 1:
        report.fail("widget-policy.json: schema must be 1")
    directives = policy.get("contentSecurityPolicy")
    if not isinstance(directives, list) or not all(isinstance(d, list) and d for d in directives):
        report.fail("widget-policy.json: contentSecurityPolicy must be a list of [directive, source...]")
        return
    if directives[0] != ["default-src", "'none'"]:
        report.fail("widget-policy.json: the policy must start with default-src 'none'")
    by_name = {d[0]: d[1:] for d in directives}
    for kind, name in (("scripts", "script-src"), ("styles", "style-src"), ("fonts", "font-src")):
        hosts = [s[len("https://"):] for s in by_name.get(name, []) if s.startswith("https://")]
        if hosts != policy.get("allowedHosts", {}).get(kind):
            report.fail(f"widget-policy.json: allowedHosts.{kind} is not the https sources of {name}")
    if policy.get("storage", {}).get("persistent") is not False:
        report.fail("widget-policy.json: a widget's storage must not persist")


def request_cases():
    """RemoteRequest's cases, from its declaration in RemoteProtocol.swift."""
    text = PROTOCOL.read_text(encoding="utf-8")
    start = text.index("public enum RemoteRequest: Equatable, Sendable {")
    end = text.index("    public var type: String {", start)
    return set(re.findall(r"^    case (\w+)", text[start:end], re.M))


def switch_actions():
    """RemoteRequest.harnessSwitch carries a RemoteHarnessSwitchAction, and each action goes out as its own wire request.
    Returns each action's case, the pattern that writes one (its first labelled argument) and the request it sends."""
    text = HARNESS_SWITCH.read_text(encoding="utf-8")
    start = text.index("public enum RemoteHarnessSwitchAction")
    block = text[start:text.index("    public var isCommand: Bool {", start)]
    wire = {}
    for names, request in re.findall(r'^        case ((?:\.\w+(?:, )?)+): "(\w+)"$', block, re.M):
        for name in re.findall(r"\.(\w+)", names):
            wire[name] = request
    actions = {}
    for name, parameters in re.findall(r"^    case (\w+)\((.*)\)$", block, re.M):
        labels = [p.split(":")[0].strip() if ":" in p else None for p in parameters.split(",")]
        if labels[0]:
            pattern = r"\." + name + r"\(\s*" + labels[0] + r":"
        else:
            pattern = r"\." + name + r"\([^()]*?,\s*" + labels[1] + r":"
        actions[name] = (pattern, wire[name])
    return actions


def wire_requests(cases):
    """The requests a feature can list: RemoteRequest's cases, with harnessSwitch as the requests its actions send."""
    return (cases - {"harnessSwitch"}) | {request for _, request in switch_actions().values()}


def ios_requests(cases):
    """The RemoteRequest cases the iPhone app sends: each written where a request goes (a call that sends one, a
    response awaited for one, or a value typed RemoteRequest), so a Mail action or a tab of the same name is not one.
    harnessSwitch counts as the wire requests of the RemoteHarnessSwitchAction cases the app writes."""
    names = "|".join(sorted(cases, key=len, reverse=True))
    sites = [
        r"\b(?:request|send|perform)\(\s*\.(" + names + r")\b",
        r"\bresponse\(\s*to:\s*\.(" + names + r")\b",
        r"\brequest:\s*\.(" + names + r")\b",
        r"RemoteRequest\s*\{\s*(?:return\s+)?\.(" + names + r")\b",
        r"\bRemoteRequest\.(" + names + r")\b",
    ]
    found = {}
    files = sorted(IOS.rglob("*.swift")) + IOS_CLIENT
    for path in files:
        text = path.read_text(encoding="utf-8")
        for pattern in sites:
            for match in re.finditer(pattern, text):
                found.setdefault(match.group(1), set()).add(str(path.relative_to(ROOT)))
    if found.pop("harnessSwitch", None) is not None:
        for pattern, request in switch_actions().values():
            for path in files:
                if re.search(pattern, path.read_text(encoding="utf-8")):
                    found.setdefault(request, set()).add(str(path.relative_to(ROOT)))
    return found


def check_requests(manifest, report):
    cases = request_cases()
    used = ios_requests(cases)
    requests = wire_requests(cases)
    listed = {}
    for feature in manifest.get("features", []):
        for request in feature.get("requests", []):
            if request not in requests:
                report.fail(f"manifest.json: {feature['id']} lists {request}, which RemoteRequest does not have")
            if request in listed:
                report.fail(f"manifest.json: {request} is listed by {listed[request]['id']} and {feature['id']}")
            listed[request] = feature
    for request, files in sorted(used.items()):
        feature = listed.get(request)
        if feature is None:
            report.fail(f"The iPhone app sends {request} ({', '.join(sorted(files))}), which no manifest feature lists")
        elif feature["ios"] not in HAS:
            report.fail(f"The iPhone app sends {request}, but manifest feature {feature['id']} says ios is {feature['ios']}")
    for request, feature in sorted(listed.items()):
        if feature["ios"] in HAS and request not in used:
            report.fail(f"manifest.json: {feature['id']} says the iPhone app sends {request}, which it does not")
    return used


SWIFT_ADAPTIVE = re.compile(r"static let (\w+) = adaptive\(light: 0x([0-9A-Fa-f]{6}), dark: 0x([0-9A-Fa-f]{6})\)")
SWIFT_UICOLOR = re.compile(r"static var (\w+)UIColor: UIColor \{ uiColor\(light: 0x([0-9A-Fa-f]{6}), dark: 0x([0-9A-Fa-f]{6})\) \}")
SWIFT_ALIAS = re.compile(r"static let (\w+) = (\w+)$")


def ios_palette(report):
    colors, aliases, in_status = {}, {}, False
    for raw in THEME.read_text(encoding="utf-8").splitlines():
        line = raw.strip()
        if line.startswith("enum Status {"):
            in_status = True
            continue
        if in_status and line == "}":
            in_status = False
            continue
        found = SWIFT_ADAPTIVE.search(line) or SWIFT_UICOLOR.search(line)
        if found:
            name = ("status." if in_status and found.re is SWIFT_ADAPTIVE else "") + found.group(1)
            value = ["#" + found.group(2).upper(), "#" + found.group(3).upper()]
            if name in colors and colors[name] != value:
                report.fail(f"YardletTheme.swift: {name} is defined twice with different values")
            colors[name] = value
        elif not in_status:
            alias = SWIFT_ALIAS.search(line)
            if alias and alias.group(2) != "Color":
                aliases[alias.group(1)] = alias.group(2)
    return colors, aliases


def contract_palette(tokens):
    colors = {}
    for group, prefix in (("palette", ""), ("status", "status.")):
        for name, entry in tokens.get(group, {}).items():
            colors[prefix + name] = [entry.get("light"), entry.get("dark")]
    return colors


def check_ios_theme(tokens, report):
    colors, aliases = ios_palette(report)
    expected = contract_palette(tokens)
    for name in sorted(set(colors) | set(expected)):
        if colors.get(name) != expected.get(name):
            report.fail(f"YardletTheme.swift {name} is {colors.get(name)}, tokens.json has {expected.get(name)}")
    if aliases != tokens.get("aliases", {}):
        report.fail(f"YardletTheme.swift aliases {aliases} are not tokens.json's {tokens.get('aliases')}")
    text = THEME.read_text(encoding="utf-8")
    metrics = {m.group(1): int(m.group(2)) for m in re.finditer(r"static let (\w+): CGFloat = (\d+)", text)}
    if metrics != tokens.get("metrics"):
        report.fail(f"YardletTheme.swift metrics {metrics} are not tokens.json's {tokens.get('metrics')}")
    ios = tokens.get("typography", {}).get("ios", {})
    for needle in (f"style.lineBreakStrategy = .{ios.get('lineBreakStrategy')}",
                   f"style.lineBreakMode = .{ios.get('lineBreakMode')}",
                   f"paragraphStyle(lineSpacing: CGFloat = {ios.get('proseLineSpacing')})"):
        if needle not in text:
            report.fail(f"YardletTheme.swift lacks {needle!r} (tokens.json typography.ios)")


def ios_widget_policy():
    text = WIDGET.read_text(encoding="utf-8")
    match = re.search(r"static let policy = \[(.*?)\]\.joined\(separator: \"; \"\)", text, re.S)
    if not match:
        return None, text
    return [s.split(" ") for s in re.findall(r'"([^"]*)"', match.group(1))], text


def check_ios_widget(policy, report):
    directives, text = ios_widget_policy()
    if directives is None:
        report.fail("WidgetView.swift: WidgetDocument.policy not found")
        return
    if directives != policy.get("contentSecurityPolicy"):
        report.fail(f"WidgetView.swift's policy is not widget-policy.json's:\n  {directives}")
    document = policy.get("document", {})
    for name, value in document.get("responseHeaders", {}).items():
        if f'"{name}": "{value}"' not in text:
            report.fail(f"WidgetView.swift does not answer {name}: {value}")
    needles = ['"Content-Security-Policy": WidgetDocument.policy',
               f'<meta name="referrer" content="{document.get("metaReferrer")}">',
               '<meta http-equiv="Content-Security-Policy" content="\\(policy)">',
               "configuration.websiteDataStore = .nonPersistent()"]
    heights = policy.get("inlineHeight", {})
    needles += [f"static let {n}: CGFloat = {heights.get(k)}"
                for n, k in (("minInlineHeight", "min"), ("maxInlineHeight", "max"), ("initialInlineHeight", "initial"))]
    for needle in needles:
        if needle not in text:
            report.fail(f"WidgetView.swift lacks {needle!r} (widget-policy.json)")


def check_readme_screens(manifest, report):
    """README.md's screen table is the manifest's `screens`, row for row."""
    try:
        text = (CONTRACT / "README.md").read_text(encoding="utf-8")
    except OSError:
        return
    rows = []
    for line in text.split("## Screens", 1)[-1].splitlines():
        cells = [c.strip() for c in line.strip().strip("|").split("|")] if line.startswith("| `") else None
        if cells and len(cells) == 3:
            rows.append([re.findall(r"`([^`]+)`", c) for c in cells])
    expected = [[[s.get("id")], s.get("ios", []), s.get("android", [])] for s in manifest.get("screens", [])]
    if rows != expected:
        report.fail("mobile-contract/README.md's screen table is not manifest.json's screens")


def parity_debt(manifest, report):
    rows = []
    for feature in manifest.get("features", []):
        ios, android = feature.get("ios"), feature.get("android")
        open_debt = feature.get("parity_required") and (ios != android or ios not in HAS)
        if not open_debt or {ios, android} == {"not_applicable"}:
            if feature.get("tracking"):
                report.fail(f"manifest.json: {feature['id']} has a tracking reason but no open debt; clear it")
            continue
        if not (feature.get("tracking") or "").strip():
            report.fail(f"manifest.json: {feature['id']} is ios {ios}, android {android} with no tracking reason")
        rows.append((feature["id"], ios, android, feature.get("tracking") or ""))
    return rows


def print_debt(rows):
    print(f"Parity debt ({len(rows)}):")
    if not rows:
        return
    width = max(len(r[0]) for r in rows)
    print(f"  {'feature'.ljust(width)}  {'ios':8}  {'android':8}  tracking")
    for fid, ios, android, tracking in rows:
        print(f"  {fid.ljust(width)}  {ios:8}  {android:8}  {tracking}")


def lock_for_contract():
    files = {}
    for path in sorted(CONTRACT.rglob("*")):
        if path.is_file() and path.name != "contract-lock.json":
            files[str(path.relative_to(CONTRACT))] = hashlib.sha256(path.read_bytes()).hexdigest()
    return {"schema": 1, "source": "yardlet", "files": files}


def debt_open(manifest, fid):
    feature = next((f for f in manifest.get("features", []) if f.get("id") == fid), None)
    return feature is not None and feature.get("android") not in HAS and bool(feature.get("tracking"))


def kotlin_colors(text, name):
    """`name = Color(0xFFRRGGBB)` pairs inside `val <name> = ...(` up to its closing parenthesis."""
    match = re.search(r"val " + name + r" = \w+\((.*?)\n\)", text, re.S)
    if not match:
        return None
    return {k: "#" + v.upper() for k, v in re.findall(r"(\w+) = Color\(0x[Ff]{2}([0-9A-Fa-f]{6})\)", match.group(1))}


def kotlin_string(text, name):
    match = re.search(r"const val " + name + r" =\s*((?:\"[^\"]*\"\s*\+?\s*)+)", text)
    return "".join(re.findall(r'"([^"]*)"', match.group(1))) if match else None


def check_android(directory, manifest, tokens, policy, report):
    android = pathlib.Path(directory).resolve()
    sources = android / manifest.get("platforms", {}).get("android", {}).get("sources", "app/src/main/java")
    frames = sorted(sources.glob("**/protocol/Frames.kt"))
    if len(frames) != 1:
        report.fail(f"--android-repo: {android} is not a checkout of the Android app (no single protocol/Frames.kt)")
        return
    source = frames[0].parent.parent

    lock_path = android / "mobile-contract" / "contract-lock.json"
    expected = lock_for_contract()["files"]
    if not lock_path.is_file():
        message = "Android has no mobile-contract/contract-lock.json"
        (report.note if debt_open(manifest, "contract.vendored_lock") else report.fail)(message + " (contract.vendored_lock)")
    else:
        lock = load(lock_path, report) or {}
        locked = lock.get("files", {})
        if set(locked) != set(expected):
            report.fail(f"contract-lock.json lists {sorted(set(locked) ^ set(expected))} differently from this contract")
        for name, digest in sorted(locked.items()):
            if expected.get(name) != digest:
                report.fail(f"contract-lock.json: {name} is not this contract's (sha256 {digest[:12]}…)")
            vendored = android / "mobile-contract" / name
            if not vendored.is_file() or hashlib.sha256(vendored.read_bytes()).hexdigest() != digest:
                report.fail(f"Android's mobile-contract/{name} does not match its lock")

    sent = set(re.findall(r'RemoteRequest\(\s*"(\w+)"', frames[0].read_text(encoding="utf-8")))
    for feature in manifest.get("features", []):
        for request in feature.get("requests", []):
            if feature["android"] in HAS and request not in sent:
                report.fail(f"Android's Frames.kt lacks {request}, which {feature['id']} says Android sends")
            if feature["android"] not in HAS and request in sent:
                report.fail(f"Android's Frames.kt has {request}, but {feature['id']} says android is {feature['android']}")
    listed = {r for f in manifest.get("features", []) for r in f.get("requests", [])}
    for request in sorted(sent - listed):
        report.fail(f"Android's Frames.kt has {request}, which no manifest feature lists")

    for screen in manifest.get("screens", []):
        for path in screen.get("android", []):
            if not (source / path).is_file():
                report.fail(f"manifest.json: screen {screen['id']}: Android's {path} does not exist")

    theme = (source / "ui" / "theme" / "Theme.kt").read_text(encoding="utf-8")
    schemes = {mode: kotlin_colors(theme, prefix + "Colors") for mode, prefix in (("light", "Light"), ("dark", "Dark"))}
    states = {mode: kotlin_colors(theme, prefix + "Status") for mode, prefix in (("light", "Light"), ("dark", "Dark"))}
    differences = []
    for group in ("palette", "status"):
        for name, entry in tokens.get(group, {}).items():
            key = entry.get("android")
            if not key:
                continue
            for mode in ("light", "dark"):
                table = states[mode] if key.startswith("status.") else schemes[mode]
                actual = (table or {}).get(key.split(".", 1)[-1])
                if actual != entry[mode]:
                    differences.append(f"{group}.{name} {mode}: Theme.kt {key} is {actual}, tokens.json {entry[mode]}")
    if differences:
        tracked = debt_open(manifest, "theme.palette_sync")
        for difference in differences:
            (report.note if tracked else report.fail)(difference + (" (theme.palette_sync)" if tracked else ""))
    android_type = tokens.get("typography", {}).get("android", {})
    if android_type.get("wordBreak") and android_type["wordBreak"] not in theme:
        report.fail(f"Theme.kt does not use {android_type['wordBreak']} (tokens.json typography.android)")

    card = source / "ui" / "conversation" / "WidgetCard.kt"
    csp = kotlin_string(card.read_text(encoding="utf-8"), "CSP") if card.is_file() else None
    if csp is None:
        report.fail("Android's WidgetCard.kt has no CSP constant")
        return
    android_policy = {d.split()[0]: d.split()[1:] for d in csp.split(";") if d.strip()}
    contract_policy = {d[0]: d[1:] for d in policy.get("contentSecurityPolicy", [])}
    if effective_policy(android_policy) != effective_policy(contract_policy):
        report.fail(f"Android's widget CSP allows other than widget-policy.json's:\n  {csp}")
    elif android_policy != contract_policy:
        left_out = sorted(set(contract_policy) - set(android_policy))
        report.note(f"Android's widget CSP leaves out {', '.join(left_out)}, which its default-src covers")


FETCH_DIRECTIVES = ["child-src", "connect-src", "font-src", "frame-src", "img-src", "manifest-src", "media-src",
                    "object-src", "script-src", "style-src", "worker-src"]


def effective_policy(directives):
    effective = dict(directives)
    for name in FETCH_DIRECTIVES:
        if name not in effective and "default-src" in effective:
            effective[name] = effective["default-src"]
    return effective


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--android-repo", metavar="DIR", help="also check this Android checkout")
    parser.add_argument("--print-lock", action="store_true", help="print the contract-lock.json for this contract")
    arguments = parser.parse_args()
    if arguments.print_lock:
        print(json.dumps(lock_for_contract(), indent=2, sort_keys=True))
        return 0

    report = Report()
    for name in CONTRACT_FILES + ["README.md"]:
        if not (CONTRACT / name).is_file():
            report.fail(f"mobile-contract/{name} is missing")
    manifest = load(CONTRACT / "manifest.json", report) or {}
    tokens = load(CONTRACT / "tokens.json", report) or {}
    policy = load(CONTRACT / "widget-policy.json", report) or {}
    for folder in ("fixtures/wire", "fixtures/projection"):
        files = sorted((CONTRACT / folder).glob("*.json"))
        if not files:
            report.fail(f"mobile-contract/{folder} has no fixtures")
        for path in files:
            load(path, report)

    check_manifest(manifest, report)
    check_readme_screens(manifest, report)
    check_tokens(tokens, report)
    check_widget_policy(policy, report)
    before = len(report.errors)
    used = check_requests(manifest, report) if manifest else {}
    requests_hold = len(report.errors) == before
    if tokens:
        check_ios_theme(tokens, report)
    if policy:
        check_ios_widget(policy, report)
    rows = parity_debt(manifest, report)
    if arguments.android_repo and manifest and tokens and policy:
        check_android(arguments.android_repo, manifest, tokens, policy, report)

    print(f"Requests the iPhone app sends: {len(used)}" + (", as manifest.json lists them" if requests_hold else ""))
    print_debt(rows)
    for note in report.notes:
        print(f"note: {note}")
    for error in report.errors:
        print(f"error: {error}", file=sys.stderr)
    if report.errors:
        print(f"check-mobile-parity: {len(report.errors)} problem(s)", file=sys.stderr)
        return 1
    print("check-mobile-parity: the contract holds")
    return 0


if __name__ == "__main__":
    sys.exit(main())
