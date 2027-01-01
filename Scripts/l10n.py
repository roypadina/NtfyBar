#!/usr/bin/env python3
"""Keeps the string catalogs in Resources/ in step with the code. Needs Xcode (xcstringstool).

  Scripts/l10n.py           adds the new texts of the code to the catalogs, drops the ones that are gone, lists what is left to do
  Scripts/l10n.py --check   changes nothing and fails when something is left: a catalog behind the code, a text without a translation, or
                            a readable text that nothing looks up. Real non-texts go into Tests/NtfyBarAppTests/untranslated.txt
  Scripts/l10n.py --quick   the same from the sources alone, without a build; `swift test` runs it
"""
import argparse, json, pathlib, re, shutil, subprocess, sys, tempfile

ROOT = pathlib.Path(__file__).resolve().parent.parent
APP, INFO, PLUGINS, SERVICES = (ROOT / "Resources" / f"{n}.xcstrings" for n in ("Localizable", "InfoPlist", "BundledPlugins", "ServicesMenu"))
LANGUAGES = ["zh-Hans"]
ALLOWED = ROOT / "Tests/NtfyBarAppTests/untranslated.txt"


def end_of_string(src, i, found):
    """`i` is at its opening quote. Adds it, and the literals inside its interpolations, to `found`."""
    quote = '"""' if src.startswith('"""', i) else '"'
    start = j = i + len(quote)
    while not src.startswith(quote, j):
        j = end_of_interpolation(src, j + 2, found) if src.startswith("\\(", j) else j + (2 if src[j] == "\\" else 1)
    found.append((i, src[start:j]))
    return j + len(quote)


def end_of_interpolation(src, i, found):
    depth = 1
    while depth:
        if src[i] == '"':
            i = end_of_string(src, i, found)
        else:
            depth += {"(": 1, ")": -1}.get(src[i], 0)
            i += 1
    return i


def literals(src):
    """(offset, raw text) of every string literal, also the ones inside interpolations; comments skipped."""
    found, i = [], 0
    while i < len(src):
        if src.startswith("//", i):
            i = src.find("\n", i)
            if i < 0:
                break
        elif src.startswith("/*", i):
            i = src.index("*/", i) + 2
        elif m := re.compile(r'(#+)"').match(src, i):
            i = src.index('"' + m[1], m.end()) + 1 + len(m[1])  # raw strings hold patterns and JSON, never a shown text
        elif src[i] == '"':
            i = end_of_string(src, i, found)
        else:
            i += 1
    return found


def shape(text):
    """A literal and its catalog key in one form: placeholders and interpolations are %."""
    out, i = "", 0
    while i < len(text):
        if text.startswith("\\(", i):
            i = end_of_interpolation(text, i + 2, [])
            out += "%"
        elif text[i] == "\\":
            m = re.compile(r"\\u\{([0-9A-Fa-f]+)\}").match(text, i)
            out += chr(int(m[1], 16)) if m else {"n": "\n", "t": "\t", "\n": ""}.get(text[i + 1], text[i + 1])
            i = m.end() if m else i + 2
        else:
            out += text[i]
            i += 1
    return re.sub(r"%%|%(\d+\$)?(lld|lf|@|d)", "%", out)


def readable(text):
    words = re.sub(r"\s+", " ", text).strip()
    return bool(re.search(r"[A-Za-z]{2,}[^A-Za-z]* [^A-Za-z]*[A-Za-z]{2,}", words) or re.fullmatch(r"[A-Z][a-z]{2,}[….:]?", words))


def extracted(folder):
    """Builds with the compiler's text extraction, in its own build folder."""
    log = subprocess.run(["swift", "build", "--scratch-path", str(ROOT / ".build/l10n"), "-Xswiftc", "-emit-localized-strings",
                          "-Xswiftc", "-emit-localized-strings-path", "-Xswiftc", str(folder)], cwd=ROOT, capture_output=True, text=True)
    if log.returncode:
        sys.exit(log.stdout[-3000:] + log.stderr[-3000:])
    kept = ROOT / ".build/l10n/texts"  # an incremental build writes only what it compiled
    kept.mkdir(exist_ok=True)
    for f in folder.glob("*.stringsdata"):
        shutil.copy(f, kept)
    names = {p.stem for d in ("Sources", ".build/l10n/checkouts/PadinaDesignSystem/Sources/PadinaDesignSystem") for p in (ROOT / d).rglob("*.swift")}
    for f in kept.glob("*.stringsdata"):
        if f.stem not in names:
            f.unlink()
    return sorted(kept.glob("*.stringsdata"))


def guide_texts():
    """The page texts in GuideContent.swift: the kit looks them up by itself, so the compiler can't see them."""
    src = (ROOT / "Sources/NtfyBarApp/GuideContent.swift").read_text()
    found = {}
    for call in re.finditer(r"GuidePage\((tour|news):", src):
        depth, i = 1, call.start() + len("GuidePage(")
        while depth:
            if src[i] == '"':
                i = src.index('"', i + 1)
                while src[i - 1] == "\\":
                    i = src.index('"', i + 1)
            depth += {"(": 1, ")": -1}.get(src[i], 0)
            i += 1
        for name, text in re.findall(r'\b(title|text|picture|changed): "((?:[^"\\]|\\.)*)"', src[call.start():i]):
            found[json.loads(f'"{text}"')] = f"Guide page, {name}"
    return found


def plugin_texts():
    found = {}
    for f in sorted((ROOT / "Resources/BundledPlugins").glob("*/plugin.json")):
        d = json.loads(f.read_text())

        def add(text, what):
            if text and re.search(r"[A-Za-z]{3}", text):
                found.setdefault(text, f"{d['name']}: {what}")

        add(d["name"], "name of the plugin")
        add(d["description"], "description of the plugin")
        for text in d.get("permissionReasons", {}).values():
            add(text, "why it asks for a permission")
        for p in d.get("providers", []):
            add(p["name"], p["kind"])
            add(p["description"], f"description of {p['name']}")
            for q in p.get("params", []):
                add(q["label"], f"setting of {p['name']}")
                for c in q.get("choices", []):
                    add(c, f"choice of {q['label']}")
    return found


def load(path):
    return json.loads(path.read_text()) if path.exists() else {"sourceLanguage": "en", "strings": {}, "version": "1.0"}


def manual(catalog, texts):
    """Texts the compiler can't see: added by hand here, so the sync leaves them alone."""
    for text, comment in texts.items():
        catalog["strings"].setdefault(text, {}).update(comment=comment, extractionState="manual")
    for text in [t for t, e in catalog["strings"].items() if e.get("extractionState") == "manual" and t not in texts]:
        del catalog["strings"][text]


def dump(catalog):
    catalog["strings"] = dict(sorted(catalog["strings"].items()))
    return json.dumps(catalog, ensure_ascii=False, indent=2, separators=(",", " : "), sort_keys=False) + "\n"


def placeholders(text):
    """%lld, %@ … with their position, so 来自 %2$@ 的 %1$lld fits "%lld from %@"."""
    found = re.findall(r"%(?:(\d+)\$)?(lld|lf|@|d)", text.replace("%%", ""))
    return sorted((int(n or i), kind) for i, (n, kind) in enumerate(found, 1))


def values(localization):
    """The text of a language, or each of its plural forms."""
    if "stringUnit" in localization:
        return [localization["stringUnit"]["value"]] if localization["stringUnit"]["state"] == "translated" else []
    return [v["stringUnit"]["value"] for forms in localization.get("variations", {}).values() for v in forms.values()]


def problems(catalogs):
    """Texts without a translation, or with other placeholders than the English."""
    out = []
    for path, catalog in catalogs:
        for key, entry in catalog["strings"].items():
            if entry.get("shouldTranslate") is False:
                continue
            english = entry.get("localizations", {}).get("en", {}).get("stringUnit", {}).get("value", key)
            for lang in LANGUAGES:
                texts = values(entry.get("localizations", {}).get(lang, {}))
                if not texts or not all(t.strip() or t == key for t in texts):
                    out.append(f"{path.stem} {lang}, no translation: {key!r}")
                elif any(placeholders(t) != placeholders(english) for t in texts):
                    out.append(f"{path.stem} {lang}, other placeholders: {key!r} -> {texts}")
    return out


def readable_literals():
    """(place, line in untranslated.txt, form, compiler location) of every literal that could be a shown text and is not on that list."""
    allowed = set(ALLOWED.read_text().splitlines()) if ALLOWED.exists() else set()
    for f in sorted((ROOT / "Sources").rglob("*.swift")):
        if f == ROOT / "Sources/NtfyBarCore/History/NoticeHistory.swift":
            continue  # The unchanged HistoryKit model's English defaults are never shown by NtfyBar.
        if f"{f.name}\t*" in allowed:
            continue
        src = f.read_text()
        for at, raw in literals(src):
            text = shape(raw)
            entry = f"{f.name}\t" + text.replace("\n", "⏎").replace("\t", " ")
            if readable(text) and entry not in allowed:
                line, start = src.count("\n", 0, at) + 1, src.rfind("\n", 0, at) + 1
                yield f"{f.relative_to(ROOT)}:{line}", entry, text, (f.stem, line, len(src[start:at].encode()) + 1)


def quick():
    """Without a build: what `swift test` runs."""
    catalogs = [(p, load(p)) for p in (APP, PLUGINS, INFO, SERVICES)]
    known = {shape(e.get("localizations", {}).get("en", {}).get("stringUnit", {}).get("value", k)) for k, e in catalogs[0][1]["strings"].items()}
    out = [f"{place}: not in Localizable.xcstrings: {text!r}" for place, _, text, _ in readable_literals() if text not in known]
    for path, texts in ((APP, guide_texts()), (PLUGINS, plugin_texts())):
        out += [f"{path.stem}: missing: {t!r}" for t in texts if t not in load(path)["strings"]]
    return out + problems(catalogs)


def update(check):
    with tempfile.TemporaryDirectory() as tmp:
        tmp = pathlib.Path(tmp)
        (tmp / "data").mkdir()
        data = extracted(tmp / "data")
        work = tmp / "Localizable.xcstrings"
        app = load(APP)
        manual(app, guide_texts())
        work.write_text(dump(app))
        subprocess.run(["xcrun", "xcstringstool", "sync", str(work)] + [a for f in data for a in ("--stringsdata", str(f))], check=True)
        app = json.loads(work.read_text())
    for text, entry in list(app["strings"].items()):
        if entry.get("extractionState") == "stale" or not text:
            del app["strings"][text]
        elif text not in (", ", "; ") and not re.search(r"[A-Za-z]", re.sub(r"%(\d+\$)?(lld|lf|@|d)", "", text)):
            entry["shouldTranslate"] = False  # "%@ · %@", "2"
    plugins = load(PLUGINS)
    manual(plugins, plugin_texts())
    out = []
    for path, catalog in ((APP, app), (PLUGINS, plugins)):
        if check and (not path.exists() or path.read_text() != dump(catalog)):
            out.append(f"{path.name} is behind the code: run Scripts/l10n.py")
        elif not check:
            path.write_text(dump(catalog))
    looked_up = set()  # where the compiler saw a text that is looked up
    for f in data:
        for entries in json.loads(f.read_text())["tables"].values():
            looked_up |= {(f.stem, e["location"]["startingLine"], e["location"]["startingColumn"]) for e in entries}
    guide = set(map(shape, guide_texts()))
    for place, entry, text, at in readable_literals():
        if at not in looked_up and text not in guide:
            out.append(f"{place}: shown, but never looked up? Else a line for untranslated.txt: {entry}")
    return out + problems([(APP, app), (PLUGINS, plugins), (INFO, load(INFO)), (SERVICES, load(SERVICES))])


parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
parser.add_argument("--check", action="store_true", help="change nothing, compare the catalogs with a fresh build")
parser.add_argument("--quick", action="store_true", help="change nothing, read the sources only (swift test runs this)")
options = parser.parse_args()
found = quick() if options.quick else update(options.check)
print("\n".join(found + [f"{len(found)} to do"]))
sys.exit(1 if found and (options.quick or options.check) else 0)
