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
RUNTIME_CLIENT = r"libpulse\.so\.0|libpipewire-0\.3\.so\.0|appendSwitch\([\"']enable-speech-dispatcher[\"']\)"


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


def package_stems(pkg):
    try:
        out = subprocess.run(["pacman", "-Ql", pkg], capture_output=True, text=True, check=True).stdout
    except (OSError, subprocess.CalledProcessError):
        return None
    stems = set()
    for line in out.splitlines():
        if " " not in line:
            continue
        base = os.path.basename(line.split(None, 1)[1])
        if ".so" in base:
            stems.add(base.split(".so")[0])
    return stems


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
    services = set()
    runtime_clients = set()
    self_updaters = []
    sandbox_helpers = set()
    enchant_payload = False
    bundled_dicts = False
    for payload in payloads:
        stems |= payload_stems(payload)
        services |= payload_services(payload)
        runtime_clients |= payload_tokens(payload, RUNTIME_CLIENT)
        sandbox_helpers |= payload_tokens(payload, r"/usr/bin/(?:bwrap|xdg-dbus-proxy)")
        if "/usr/share/hunspell" in payload_tokens(payload, r"/usr/share/hunspell"):
            enchant_payload = True
        for dp, _, fs in os.walk(payload):
            for f in fs:
                if f in ("app-update.yml", "package-type"):
                    self_updaters.append(os.path.join(dp, f))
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
            base_ships = package_stems(m.group(1))
            if base_ships and base_ships & stems:
                print("FAIL %s: the payload also references %s shipped by %s - depend on the base package"
                      % (name, ", ".join(sorted(base_ships & stems)[:2]), m.group(1)))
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
    opt_names = {re.split(r"[<>=:]", dep)[0].strip() for dep in optdeps}
    dep_names = {re.split(r"[<>=:]", dep)[0].strip() for dep in deps}
    if {"libpulse.so.0", "libpipewire-0.3.so.0"} & runtime_clients and not (
            opt_names & {"pipewire", "pipewire-pulse", "pulseaudio"}):
        print("FAIL %s: payload references libpulse/libpipewire audio clients but optdepends declares no audio server service (pipewire/pulseaudio)"
              % build)
        bad = 1
    if any("enable-speech-dispatcher" in token for token in runtime_clients) and "speech-dispatcher" not in opt_names:
        print("FAIL %s: payload enables speech-dispatcher but optdepends lacks speech-dispatcher" % build)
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
    #wayland-probe:dlopen-by-name-needs-wayland-in-depends-closure
    if {"libwayland-client", "libwayland-egl"} & stems and "wayland" not in dependency_closure(dep_names, installed_dep_map()):
        print("FAIL %s: payload dlopens libwayland-client/libwayland-egl by name but depends does not pull wayland" % build)
        bad = 1
    if enchant_payload and not bundled_dicts and not any(n.startswith(("hunspell", "myspell")) for n in opt_names):
        print("FAIL %s: payload invokes enchant/hunspell spellcheck but ships no dictionaries and optdepends declares no hunspell-* dictionary package" % build)
        bad = 1
    #service-reverse:payload-service-references-need-a-declared-provider
    for ref_tokens, opt_tokens, label in (
        (("org.freedesktop.portal.",), ("org.freedesktop.portal.",), "xdg-desktop-portal portal service"),
        (("org.freedesktop.Notifications",), ("org.freedesktop.Notifications",), "notification daemon service"),
        (("org.freedesktop.Secret.", "org.freedesktop.secrets"), ("org.freedesktop.secrets", "org.freedesktop.Secret.Service"), "org.freedesktop.secrets credential service"),
        (("org.kde.StatusNotifierItem",), ("org.kde.StatusNotifierItem",), "StatusNotifier tray host"),
    ):
        if any(t in s for s in services for t in ref_tokens) and not any(t in optdep_text for t in opt_tokens):
            print("FAIL %s: payload references %s but optdepends declares no %s" % (build, "/".join(ref_tokens), label))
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
