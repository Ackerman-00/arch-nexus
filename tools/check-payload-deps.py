#!/usr/bin/env python3
"""check-payload-deps.py <build-dir> - every library in depends and every service in optdepends must be referenced by the installed payload."""
import glob
import os
import re
import subprocess
import sys

SONAME = r"(lib[A-Za-z0-9+~_]*(-[A-Za-z0-9+~_.]+)*|ld-[A-Za-z0-9_.+~-]*)\.so(\.[0-9]+)*"
SONAME_RE = re.compile(SONAME)
SERVICE = r"org\.[a-zA-Z0-9_.]+"
SERVICE_RE = re.compile(SERVICE)
RUNTIME_CLIENT = r"libpulse\.so\.0|libpipewire-0\.3\.so\.0|libspeechd\.so\.[0-9]+|enable-speech-dispatcher|appendSwitch\([\"']enable-speech-dispatcher[\"']\)|window\.speechSynthesis|[\"']speechSynthesis[\"']\s+in\s+window"
TRUST_STORE = r"/etc/ssl/(?:cert\.pem|certs(?![A-Za-z0-9_]))"


def payload_tokens(path, pattern):
    pat = re.compile(pattern)
    tokens = set()
    for dp, _, fs in os.walk(path):
        for f in fs:
            p = os.path.join(dp, f)
            try:
                b = open(p, "rb").read()
            except OSError:
                continue
            for enc in ("utf-8", "utf-16-le", "utf-16-be"):
                for m in pat.finditer(b.decode(enc, "replace")):
                    tokens.add(m.group(0))
    return tokens


def payload_stems(path):
    stems = set()
    for token in payload_tokens(path, SONAME):
        if SONAME_RE.fullmatch(token):
            stem = token.split(".so")[0]
            if stem:
                stems.add(stem)
    return stems


def payload_sonames(path):
    return {token for token in payload_tokens(path, SONAME) if SONAME_RE.fullmatch(token)}


def payload_services(path):
    services = set()
    for token in payload_tokens(path, SERVICE):
        if SERVICE_RE.fullmatch(token):
            services.add(token)
    return services


def payload_has_elf(path):
    for dp, _, fs in os.walk(path):
        for f in fs:
            try:
                with open(os.path.join(dp, f), "rb") as fh:
                    if fh.read(4) == b"\x7fELF":
                        return True
            except OSError:
                continue
    return False


_PACKAGE_STEMS = {}


def package_stems(pkg):
    if pkg in _PACKAGE_STEMS:
        return _PACKAGE_STEMS[pkg]
    try:
        out = subprocess.run(["pacman", "-Ql", pkg], capture_output=True, text=True, check=True).stdout
    except (OSError, subprocess.CalledProcessError):
        _PACKAGE_STEMS[pkg] = None
        return None
    stems = set()
    for line in out.splitlines():
        if " " not in line:
            continue
        base = os.path.basename(line.split(None, 1)[1])
        if ".so" in base:
            stems.add(base.split(".so")[0])
    _PACKAGE_STEMS[pkg] = stems
    return stems


_PACKAGE_SONAMES = {}


def package_sonames(pkg):
    if pkg in _PACKAGE_SONAMES:
        return _PACKAGE_SONAMES[pkg]
    try:
        out = subprocess.run(["pacman", "-Ql", pkg], capture_output=True, text=True, check=True).stdout
    except (OSError, subprocess.CalledProcessError):
        _PACKAGE_SONAMES[pkg] = None
        return None
    sonames = set()
    for line in out.splitlines():
        if " " not in line:
            continue
        base = os.path.basename(line.split(None, 1)[1])
        if ".so" in base:
            sonames.add(base)
    _PACKAGE_SONAMES[pkg] = sonames
    return sonames


def desktop_scheme_claims(payloads):
    claims = set()
    for payload in payloads:
        for dp, _, fs in os.walk(payload):
            for f in fs:
                if not f.endswith(".desktop"):
                    continue
                try:
                    text = open(os.path.join(dp, f), errors="replace").read()
                except OSError:
                    continue
                for m in re.finditer(r"x-scheme-handler/([a-zA-Z0-9+.-]+)", text):
                    claims.add(m.group(1).lower())
    return claims


def desktop_launcher_issues(payloads, root):
    issues = []
    for payload in payloads:
        bins = set()
        icons = set()
        for dp, _, fs in os.walk(payload):
            norm = "/" + dp.replace(os.sep, "/").strip("/") + "/"
            for f in fs:
                if norm.endswith("/usr/bin/"):
                    bins.add(f)
                if "/usr/share/icons/" in norm:
                    icons.add(os.path.splitext(f)[0])
                if norm.endswith("/usr/share/pixmaps/"):
                    icons.add(os.path.splitext(f)[0])
        for dp, _, fs in os.walk(payload):
            for f in fs:
                if not f.endswith(".desktop"):
                    continue
                path = os.path.join(dp, f)
                try:
                    text = open(path, errors="replace").read()
                except OSError:
                    continue
                for key in ("Exec", "Icon"):
                    m = re.search(r"^%s=(.*)$" % key, text, re.M)
                    if not m:
                        continue
                    value = m.group(1).strip()
                    if key == "Exec":
                        words = value.split()
                        if words and words[0] == "env":
                            words = [w for w in words[1:] if "=" not in w]
                        exe = words[0] if words else ""
                        exe = exe.strip("'\"")
                        if not exe:
                            continue
                        if exe.startswith("/"):
                            exists = os.path.isfile(os.path.join(root, exe.lstrip("/")))
                        else:
                            exists = exe in bins
                        if not exists:
                            issues.append("%s Exec=%s is not installed in the package payload" % (f, value))
                    else:
                        icon = value.strip("'\"")
                        if not icon:
                            continue
                        if icon.startswith("/"):
                            exists = os.path.isfile(os.path.join(root, icon.lstrip("/")))
                        else:
                            exists = icon in icons or os.path.splitext(icon)[0] in icons
                        if not exists:
                            issues.append("%s Icon=%s does not resolve to an installed icon" % (f, value))
    return issues


def scheme_evidence(payloads, schemes):
    found = set()
    pats = {s: (s + "://").encode() for s in schemes}
    for payload in payloads:
        for dp, _, fs in os.walk(payload):
            for f in fs:
                if f.endswith(".desktop"):
                    continue
                p = os.path.join(dp, f)
                try:
                    b = open(p, "rb").read()
                except OSError:
                    continue
                for s, pat in pats.items():
                    if s not in found and (pat in b or ("x-scheme-handler/" + s).encode() in b):
                        found.add(s)
    return found


def payload_elf_needed(payloads):
    needed = set()
    bundled = set()
    for payload in payloads:
        for dp, _, fs in os.walk(payload):
            for f in fs:
                p = os.path.join(dp, f)
                try:
                    with open(p, "rb") as fh:
                        if fh.read(4) != b"\x7fELF":
                            continue
                except OSError:
                    continue
                base = os.path.basename(p)
                if ".so" in base:
                    bundled.add(base)
                try:
                    out = subprocess.run(["readelf", "-dW", p], capture_output=True, text=True, check=True).stdout
                except FileNotFoundError:
                    raise RuntimeError("readelf not found - install binutils (base-devel)")
                except subprocess.CalledProcessError as exc:
                    raise RuntimeError("readelf failed on %s: %s" % (p, (exc.stderr or "").strip()))
                for m in re.finditer(r"\(NEEDED\)\s+Shared library: \[([^\]]+)\]", out):
                    needed.add(m.group(1))
                m = re.search(r"\(SONAME\)\s+Library soname: \[([^\]]+)\]", out)
                if m and ".so" in m.group(1):
                    bundled.add(m.group(1))
    return needed, bundled


def installed_dep_map():
    try:
        out = subprocess.run(["pacman", "-Qi"], capture_output=True, text=True, check=True).stdout
    except (OSError, subprocess.CalledProcessError):
        return {}
    deps = {}
    for block in out.split("\n\n"):
        name = re.search(r"^Name\s*:\s*(\S+)", block, re.M)
        if not name:
            continue
        dep = re.search(r"^Depends On\s*:\s*(.*)$", block, re.M)
        names = []
        if dep:
            names = [re.split(r"[<>=:]", d)[0] for d in dep.group(1).split()]
            names = [n for n in names if n != "None"]
        deps[name.group(1)] = names
    return deps


def dependency_closure(names, deps):
    seen = set()
    stack = list(names)
    while stack:
        n = stack.pop()
        if n in seen:
            continue
        seen.add(n)
        stack.extend(deps.get(n, []))
    return seen


def array_block(text, name):
    m = re.search(r"^%s=\(" % name, text, re.M)
    if not m:
        return None
    depth = 0
    for i in range(m.end() - 1, len(text)):
        if text[i] == '(':
            depth += 1
        elif text[i] == ')':
            depth -= 1
            if depth == 0:
                return text[m.end():i]
    return None


def main():
    if len(sys.argv) != 2:
        print(__doc__)
        return 2
    build = sys.argv[1]
    payloads = sorted(glob.glob(os.path.join(build, "pkg", "*")))
    if not payloads:
        print("FAIL %s: makepkg left no package tree to check" % build)
        return 1
    text = open(os.path.join(build, "PKGBUILD")).read()
    block = array_block(text, "depends")
    deps = re.findall(r"'([^']+)'", block) if block else []
    optdep_block = array_block(text, "optdepends")
    optdep_text = optdep_block or ""
    optdeps = re.findall(r"'([^']+)'", optdep_block) if optdep_block else []
    stems = set()
    soname_refs = set()
    services = set()
    runtime_clients = set()
    self_updaters = []
    stale_apparmor = []
    sandbox_helpers = set()
    xdg_open_refs = set()
    trust_refs = set()
    enchant_payload = False
    bundled_dicts = False
    for payload in payloads:
        stems |= payload_stems(payload)
        soname_refs |= payload_sonames(payload)
        services |= payload_services(payload)
        runtime_clients |= payload_tokens(payload, RUNTIME_CLIENT)
        sandbox_helpers |= payload_tokens(payload, r"/usr/bin/(?:bwrap|xdg-dbus-proxy)")
        xdg_open_refs |= payload_tokens(payload, r"invoking xdg-open|/usr/bin/xdg-open")
        trust_refs |= payload_tokens(payload, TRUST_STORE)
        if "/usr/share/hunspell" in payload_tokens(payload, r"/usr/share/hunspell"):
            enchant_payload = True
        for dp, _, fs in os.walk(payload):
            for f in fs:
                if f in ("app-update.yml", "package-type"):
                    self_updaters.append(os.path.join(dp, f))
                if f == "apparmor-profile":
                    stale_apparmor.append(os.path.join(dp, f))
                if f.endswith((".dic", ".aff")):
                    bundled_dicts = True
                if f.startswith("libenchant-2.so") or f == "enchant_hunspell.so":
                    enchant_payload = True
    #data-only-payload:no-elf-means-no-soname-proof-applies
    data_only = not stems and not any(payload_has_elf(p) for p in payloads)
    if not stems and not data_only:
        print("FAIL %s: no shared library name found in the packaged payload" % build)
        return 1
    if data_only:
        deps = []
    bad = 0
    if self_updaters:
        print("FAIL %s: payload ships Electron self-updater metadata (%s) - strip it in package(), updates come through pacman/AUR"
              % (build, ", ".join(os.path.basename(p) for p in self_updaters)))
        bad = 1
    #apparmor-profile:electron-builder-helper-targets-upstream-install-path
    if stale_apparmor:
        print("FAIL %s: payload ships electron-builder apparmor-profile (%s) targeting the upstream install path - strip it in package()"
              % (build, ", ".join(os.path.basename(p) for p in stale_apparmor)))
        bad = 1
    #desktop-launcher:Exec-and-Icon-must-resolve-inside-the-package
    for issue in desktop_launcher_issues(payloads, os.path.dirname(payloads[0])):
        print("FAIL %s: %s" % (build, issue))
        bad = 1
    #scheme-claim:desktop-MimeType-handler-must-have-payload-evidence
    claims = desktop_scheme_claims(payloads)
    if claims:
        evidenced = scheme_evidence(payloads, claims)
        for scheme in sorted(claims - evidenced):
            print("FAIL %s: desktop entry claims x-scheme-handler/%s but payload has no %s:// handler - drop the MimeType or fix it"
                  % (build, scheme, scheme))
            bad = 1
    for dep in deps:
        name = re.split(r"[<>=:]", dep)[0].strip()
        ships = package_stems(name)
        if ships is None:
            print("FAIL %s: depends entry is not installed, cannot prove it" % name)
            bad = 1
            continue
        if not ships:
            continue
        if not ships & stems:
            print("FAIL %s: ships %s but the payload never references it - drop it or fix the evidence"
                  % (name, ", ".join(sorted(ships)[:4])))
            bad = 1
            continue
        m = re.match(r"^(.+)-[0-9]+$", name)
        if m:
            pkg_sonames = package_sonames(name) or set()
            base_sonames = package_sonames(m.group(1)) or set()
            base_only = sorted((base_sonames - pkg_sonames) & soname_refs)
            if base_only:
                print("FAIL %s: payload references %s shipped by %s but not by %s - depend on the base package"
                      % (build, ", ".join(base_only[:2]), m.group(1), name))
                bad = 1
    if optdeps:
        for dep in optdeps:
            found = SERVICE_RE.search(dep)
            if found:
                service = found.group(0)
                #service-scan:rodata-concatenates-neighbouring-strings-so-match-substring
                if not any(service in token for token in services):
                    print("FAIL %s: optdepends declares %s but the installed payload never references it - drop it or fix the evidence"
                          % (re.split(r"[<>=:]", dep)[0].strip(), service))
                    bad = 1
                continue
            name = re.split(r"[<>=:]", dep)[0].strip()
            ships = package_stems(name)
            if ships is None:
                continue
            if not ships:
                continue
            if not ships & stems:
                print("FAIL %s: ships %s but the payload never references it - drop it or fix the evidence"
                      % (name, ", ".join(sorted(ships)[:4])))
                bad = 1
    if trust_refs and not any(re.split(r"[<>=:]", dep)[0].strip().startswith("ca-certificates") for dep in deps):
        print("FAIL %s: payload reads the system TLS trust store (%s) but depends has no ca-certificates package"
              % (build, ", ".join(sorted(trust_refs)[:3])))
        bad = 1
    opt_names = {re.split(r"[<>=:]", dep)[0].strip() for dep in optdeps}
    dep_names = {re.split(r"[<>=:]", dep)[0].strip() for dep in deps}
    #soname-closure:every-DT_NEEDED-soname-must-be-bundled-or-supplied-by-depends-closure

    if not data_only:
        try:
            needed, bundled_sonames = payload_elf_needed(payloads)
        except RuntimeError as exc:
            print("FAIL %s: cannot inspect payload DT_NEEDED: %s" % (build, exc))
            return 1
        closure = dependency_closure(dep_names | {"glibc"}, installed_dep_map())
        closure_sonames = set()
        for name in sorted(closure):
            ships = package_sonames(name)
            if ships:
                closure_sonames |= ships
        for soname in sorted(needed):
            if soname in bundled_sonames:
                continue
            if soname not in closure_sonames:
                print("FAIL %s: payload DT_NEEDED %s is neither bundled nor shipped by the depends closure - add its provider to depends"
                      % (build, soname))
                bad = 1
    if {"libpulse.so.0", "libpipewire-0.3.so.0"} & runtime_clients and not (
            opt_names & {"pipewire", "pipewire-pulse", "pulseaudio"}):
        print("FAIL %s: payload references libpulse/libpipewire audio clients but optdepends declares no audio server service (pipewire/pulseaudio)"
              % build)
        bad = 1
    #tts-service:speechSynthesis-app-needs-speech-dispatcher
    if any(("speech-dispatcher" in token or "speechSynthesis" in token or "libspeechd" in token) for token in runtime_clients) and "speech-dispatcher" not in opt_names:
        print("FAIL %s: payload uses speechSynthesis/TTS but optdepends lacks speech-dispatcher" % build)
        bad = 1
    if any("org.freedesktop.NetworkManager" in token for token in services) and "networkmanager" not in opt_names:
        print("FAIL %s: payload references org.freedesktop.NetworkManager but optdepends declares no networkmanager service" % build)
        bad = 1
    if {"libva", "libva-drm"} & stems and "libva" not in (dep_names | opt_names):
        print("FAIL %s: payload references libva VA-API but neither depends nor optdepends declares libva" % build)
        bad = 1
    if "/usr/bin/bwrap" in sandbox_helpers and "bubblewrap" not in (dep_names | opt_names):
        print("FAIL %s: payload invokes /usr/bin/bwrap but neither depends nor optdepends declares bubblewrap" % build)
        bad = 1
    if "/usr/bin/xdg-dbus-proxy" in sandbox_helpers and "xdg-dbus-proxy" not in (dep_names | opt_names):
        print("FAIL %s: payload invokes /usr/bin/xdg-dbus-proxy but neither depends nor optdepends declares xdg-dbus-proxy" % build)
        bad = 1
    #xdg-open-fallback:open-URI-without-portal-spawns-xdg-open-from-xdg-utils
    if xdg_open_refs and "xdg-utils" not in (dep_names | opt_names):
        print("FAIL %s: payload invokes xdg-open (%s) but neither depends nor optdepends declares xdg-utils"
              % (build, ", ".join(sorted(xdg_open_refs)[:2])))
        bad = 1
    #wayland-probe:dlopen-by-name-needs-wayland-in-depends-closure
    if {"libwayland-client", "libwayland-egl"} & stems and "wayland" not in dependency_closure(dep_names, installed_dep_map()):
        print("FAIL %s: payload dlopens libwayland-client/libwayland-egl by name but depends does not pull wayland" % build)
        bad = 1
    if enchant_payload and not bundled_dicts and not any(n.startswith(("hunspell", "myspell")) for n in opt_names):
        print("FAIL %s: payload invokes enchant/hunspell spellcheck but ships no dictionaries and optdepends declares no hunspell-* dictionary package" % build)
        bad = 1
    #service-reverse:payload-service-references-need-a-declared-provider
    for ref_tokens, opt_tokens, label in (
        (("org.freedesktop.Notifications",), ("org.freedesktop.Notifications",), "notification daemon service"),
        (("org.freedesktop.Secret.", "org.freedesktop.secrets"), ("org.freedesktop.secrets", "org.freedesktop.Secret.Service"), "org.freedesktop.secrets credential service"),
        (("org.kde.StatusNotifierItem",), ("org.kde.StatusNotifierItem",), "StatusNotifier tray host"),
        (("org.freedesktop.GeoClue2",), ("org.freedesktop.GeoClue2",), "geoclue geolocation service"),
        (("org.freedesktop.RealtimeKit1",), ("org.freedesktop.RealtimeKit1",), "rtkit real-time scheduling service"),
        (("org.freedesktop.PackageKit",), ("org.freedesktop.PackageKit",), "PackageKit update service"),
        (("org.freedesktop.portal.IBus",), ("org.freedesktop.portal.IBus",), "ibus input-method service"),
        (("org.fcitx.Fcitx",), ("org.fcitx.Fcitx",), "fcitx5 input-method service"),
    ):
        if any(t in s for s in services for t in ref_tokens) and not any(t in optdep_text for t in opt_tokens):
            print("FAIL %s: payload references %s but optdepends declares no %s" % (build, "/".join(ref_tokens), label))
            bad = 1
    #portal-frontend:payload-portal-calls-need-the-portal-service-package
    if any("org.freedesktop.portal." in s for s in services) and "xdg-desktop-portal" not in (dep_names | opt_names):
        print("FAIL %s: payload references org.freedesktop.portal.* but neither depends nor optdepends declares xdg-desktop-portal" % build)
        bad = 1
    #screencast-capture:portal-ScreenCast/Camera-needs-the-PipeWire-service
    if any(("org.freedesktop.portal.ScreenCast" in s or "org.freedesktop.portal.Camera" in s) for s in services) and "pipewire" not in (dep_names | opt_names):
        print("FAIL %s: payload references portal ScreenCast/Camera capture but neither depends nor optdepends declares the pipewire capture service" % build)
        bad = 1
    #globalshortcuts-backend:wlr-backend-lacks-GlobalShortcuts-needs-hyprland
    if any("org.freedesktop.portal.GlobalShortcuts" in s for s in services) and "xdg-desktop-portal-hyprland" not in opt_names:
        print("FAIL %s: payload references org.freedesktop.portal.GlobalShortcuts but optdepends declares no xdg-desktop-portal-hyprland backend" % build)
        bad = 1
    #powerprofile-backend:portal-PowerProfileMonitor-reads-power-profiles-daemon
    if any("org.freedesktop.portal.PowerProfileMonitor" in s for s in services) and "power-profiles-daemon" not in opt_names:
        print("FAIL %s: payload references org.freedesktop.portal.PowerProfileMonitor but optdepends declares no power-profiles-daemon service" % build)
        bad = 1
    #upower-split:PowerProfiles-is-a-distinct-bus-service-from-battery-UPower
    battery_tokens = [s.replace("org.freedesktop.UPower.PowerProfiles", "") for s in services]
    if any("org.freedesktop.UPower" in s for s in battery_tokens) and "upower" not in opt_names:
        print("FAIL %s: payload references org.freedesktop.UPower battery service but optdepends declares no upower service" % build)
        bad = 1
    if any("org.freedesktop.UPower.PowerProfiles" in s for s in services) and "power-profiles-daemon" not in opt_names:
        print("FAIL %s: payload references org.freedesktop.UPower.PowerProfiles but optdepends declares no power-profiles-daemon service" % build)
        bad = 1
    #portal-backends:portal-frontend-needs-its-service-backend-package
    for iface, service, label in (
        ("org.freedesktop.portal.Location", "geoclue", "geoclue Location portal backend"),
        ("org.freedesktop.portal.Realtime", "rtkit", "rtkit Realtime portal backend"),
        ("org.freedesktop.portal.GameMode", "gamemode", "gamemode GameMode portal backend"),
    ):
        if any(iface in s for s in services) and service not in opt_names:
            print("FAIL %s: payload references %s but optdepends declares no %s" % (build, iface, label))
            bad = 1
    if bad:
        return 1
    if data_only:
        print("OK   data-only payload (no ELF shipped): soname reference proof not applicable, service proof passed")
    else:
        print("OK   every library in depends and every service in optdepends is referenced by the payload")
    return 0


if __name__ == "__main__":
    sys.exit(main())
