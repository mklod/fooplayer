# Last modified: 2026-12-10--0714
"""fooplayer over-the-air install page (adapted from duo-browser/tools/duo_ota_publish.py) for the owner's Duo while it's away from the home LAN (Dec 10).

  python -I tools/ios_ota_publish.py [<app path on the M4>] <short sha> "<stamp>" "<one line: what to check>"

Served from THIS PC over Tailscale (tailnet only; `tailscale serve --bg C:\\dev\\duo-ota`, never funnel), in our own
subfolder: https://calibre-pc.tail256c6b.ts.net/fooplayer/ . The root of C:\\dev\\duo-ota is CalibReader's
(index.html, builds.json, CalibReader-*.ipa, manifest-*.plist, board/): never write there, never touch the serve config.
1. M4: tools/ota-package.sh wraps the signed .app as an .ipa (Payload/Runner.app; checks the Duo is in the profile).
2. scp the .ipa to C:\\dev\\duo-ota\\fooplayer\\ (local disk: tailscaled runs as SYSTEM and can't see L:).
3. manifest-<sha>.plist + index.html (newest first; keeps the last KEEP builds, so one tap goes back).
"""
import html, io, json, os, subprocess, sys

BASE = "https://calibre-pc.tail256c6b.ts.net/fooplayer"
SITE = "C:/dev/duo-ota/fooplayer"
KEEP = 3
PACKAGER = "/Users/mklod/builds/fooplayer/tools/ios-ota-package.sh"
APP = "/Users/mklod/builds/fooplayer/app/build/ios/iphoneos/Runner.app"


def run(args):
    r = subprocess.run(args, capture_output=True, text=True, encoding="utf-8", errors="replace")
    if r.returncode != 0:
        sys.exit("FAILED: %s\n%s%s" % (" ".join(args), r.stdout, r.stderr))
    return r.stdout.strip()


def mac(cmd):
    return run(["ssh", "-o", "ConnectTimeout=8", "macmini", cmd])


def main():
    if len(sys.argv) == 4:
        sys.argv.insert(1, APP)
    if len(sys.argv) != 5:
        sys.exit(__doc__)
    app, sha, stamp, note = sys.argv[1:]
    os.makedirs(SITE, exist_ok=True)
    ipa = "fooplayer-%s.ipa" % sha
    remote = "/Users/mklod/builds/fooplayer-ota-out.noindex/" + ipa
    print(mac("zsh %s '%s' %s" % (PACKAGER, app, remote)))
    bundle = mac("/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' '%s/Info.plist'" % app)
    version = mac("/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' '%s/Info.plist'" % app)
    run(["scp", "-q", "macmini:" + remote, SITE + "/" + ipa])
    mac("python3 -c \"import os; os.remove(os.path.expanduser('%s'))\"" % remote)

    manifest = """<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>items</key><array><dict>
<key>assets</key><array><dict><key>kind</key><string>software-package</string><key>url</key><string>%s/%s</string></dict></array>
<key>metadata</key><dict><key>bundle-identifier</key><string>%s</string><key>bundle-version</key><string>%s</string><key>kind</key><string>software</string><key>title</key><string>fooplayer dev %s</string></dict>
</dict></array></dict></plist>
""" % (BASE, ipa, html.escape(bundle), html.escape(version), html.escape(sha))
    io.open(SITE + "/manifest-%s.plist" % sha, "w", encoding="utf-8", newline="\n").write(manifest)

    listing = SITE + "/builds.json"
    builds = json.load(io.open(listing, encoding="utf-8")) if os.path.exists(listing) else []
    builds = [b for b in builds if b["sha"] != sha]
    builds.insert(0, {"sha": sha, "stamp": stamp, "note": note})
    for old in builds[KEEP:]:
        for f in ("fooplayer-%s.ipa" % old["sha"], "manifest-%s.plist" % old["sha"]):
            p = SITE + "/" + f
            if os.path.exists(p):
                os.remove(p)
    builds = builds[:KEEP]
    io.open(listing, "w", encoding="utf-8", newline="\n").write(json.dumps(builds, ensure_ascii=False, indent=1))

    rows = []
    for i, b in enumerate(builds):
        url = "itms-services://?action=download-manifest&url=%s/manifest-%s.plist" % (BASE, b["sha"])
        rows.append('<section class="%s"><p class="k">%s</p><h2>%s</h2><p>%s</p><a class="btn" href="%s">Install</a></section>' % (
            "now" if i == 0 else "old", "Newest" if i == 0 else "Earlier build (to go back)",
            html.escape(b["stamp"]), html.escape(b["note"]), html.escape(url)))
    page = """<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>fooplayer dev builds</title><style>
:root{--bg:#f4f2ee;--ink:#1d1c1a;--muted:#6a665e;--line:#d6d1c6;--btn:#1d1c1a;--btnink:#f4f2ee}
@media (prefers-color-scheme:dark){:root{--bg:#000;--ink:#d8d4cc;--muted:#8d897f;--line:#2b2a27;--btn:#d8d4cc;--btnink:#000}}
body{margin:0;background:var(--bg);color:var(--ink);font:16px/1.45 -apple-system,"SF Pro Text",Georgia,serif}
main{max-width:560px;margin:0 auto;padding:22px 18px 60px}h1{font-size:26px;margin:0 0 6px}
.how{color:var(--muted);font-size:14.5px;margin:0 0 18px}
section{border-top:1px solid var(--line);padding:16px 0}h2{font:600 17px/1.3 Menlo,Consolas,monospace;margin:4px 0 6px}
.k{font:600 12px Menlo,Consolas,monospace;letter-spacing:.05em;text-transform:uppercase;color:var(--muted);margin:0}
.btn{display:inline-block;margin-top:6px;padding:12px 26px;border-radius:24px;background:var(--btn);color:var(--btnink);text-decoration:none;font-weight:600}
.old .btn{background:transparent;color:var(--ink);border:1px solid var(--ink)}
</style></head><body><main><h1>fooplayer dev builds</h1>
<p class="how"><b>Use Safari, not Duofari</b>: open this page in Safari with Tailscale on, tap Install and confirm. It installs over the fooplayer you have and keeps your music, queue and settings. Started from Duofari, the download starts but the install never finishes.</p>
%s
</main></body></html>
""" % "\n".join(rows)
    io.open(SITE + "/index.html", "w", encoding="utf-8", newline="\n").write(page)
    print("PUBLISHED", sha, stamp, "->", BASE + "/")


if __name__ == "__main__":
    main()
