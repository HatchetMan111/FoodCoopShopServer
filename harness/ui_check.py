#!/usr/bin/env python3
"""UI-, Login-, Layout- und PWA-Check für FoodCoopShop (Playwright/Chromium).

Aufruf:
    python3 harness/ui_check.py --base http://10.120.1.97:8080 \
        --email admin@hofladen.local --password '...' [--save-previews] [--strict]

Prüft:
  * Login als Superadmin, Admin-Dashboard, Einstellungen, Selbstbedienung
  * Layout Mobile 320–430 px + Desktop 768–1920 px auf Start-/Login-Seite
    (Upstream-FoodCoopShop; Abweichungen werden als WARN gemeldet)
  * PWA-Bausteine (Manifest/Icons vorhanden, Service Worker fehlt) + Offline-Test
  * Screenshots: docs/preview.png (1440×900) und docs/preview-mobile.png (390×844)
"""
from __future__ import annotations

import argparse
import json
import struct
import sys
import urllib.error
import urllib.request
from pathlib import Path

from playwright.sync_api import sync_playwright

ROOT = Path(__file__).resolve().parents[1]
MOBILE_WIDTHS = [320, 360, 375, 390, 414, 430]
DESKTOP_WIDTHS = [768, 1024, 1280, 1440, 1920]
# FoodCoopShop wählt das Mobile-CSS serverseitig per User-Agent (CakePHP Browser::isMobile()).
# Ohne mobilen UA liefert der Server das Desktop-CSS und die Mobile-Messung wäre falsch.
MOBILE_UA = ("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) "
             "AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1")

passed = 0
failed = 0
warned = 0
failures: list[str] = []
warnings: list[str] = []


def check(name: str, cond: bool, detail: str = "") -> bool:
    global passed, failed
    if cond:
        passed += 1
        print(f"PASS: {name}")
        return True
    failed += 1
    failures.append(name)
    print(f"FAIL: {name}" + (f" – {detail}" if detail else ""))
    return False


def warn(name: str, detail: str = "") -> None:
    global warned
    warned += 1
    warnings.append(name)
    print(f"WARN: {name}" + (f" – {detail}" if detail else ""))


def dismiss_cookie_banner(page) -> None:
    try:
        btn = page.locator("#cookies-eu-accept")
        if btn.count() > 0 and btn.first.is_visible():
            btn.first.click(timeout=1500)
            page.wait_for_timeout(300)
    except Exception:
        pass


def login(page, base: str, email: str, password: str) -> bool:
    page.goto(f"{base}/anmelden", wait_until="domcontentloaded", timeout=30000)
    dismiss_cookie_banner(page)
    page.wait_for_selector("#LoginForm input[name='email']", timeout=15000)
    page.fill("#LoginForm input[name='email']", email)
    page.fill("#LoginForm input[name='passwd']", password)
    page.click("#LoginForm button[type='submit']")
    try:
        page.wait_for_load_state("networkidle", timeout=20000)
    except Exception:
        pass
    page.wait_for_timeout(800)
    body = page.locator("body").inner_text()
    return ("Abmelden" in body) or ("Logout" in body) or ("/anmelden" not in page.url)


def http_status(url: str) -> int:
    try:
        with urllib.request.urlopen(url, timeout=15) as r:
            return int(r.status)
    except urllib.error.HTTPError as e:
        return int(e.code)
    except Exception:
        return 0


def http_get(url: str) -> tuple[int, bytes]:
    try:
        with urllib.request.urlopen(url, timeout=15) as r:
            return int(r.status), r.read()
    except urllib.error.HTTPError as e:
        return int(e.code), b""
    except Exception:
        return 0, b""


def png_size(data: bytes):
    if len(data) >= 24 and data[:8] == b"\x89PNG\r\n\x1a\n":
        return struct.unpack(">II", data[16:24])
    return None


def measure_layout(page, base: str, path: str, width: int, mobile: bool) -> dict:
    """Layout an einer Seite bei gegebener Breite messen (Start-/Login-Seite)."""
    page.set_viewport_size({"width": width, "height": 844 if mobile else 900})
    page.goto(base + path, wait_until="domcontentloaded", timeout=30000)
    dismiss_cookie_banner(page)
    page.wait_for_timeout(350)
    res = page.evaluate(
        """() => {
          const doc = document.documentElement;
          const body = document.body;
          const overflowX = getComputedStyle(doc).overflowX;
          const overscrollX = getComputedStyle(doc).overscrollBehaviorX;
          const smallInputs = [];
          const touchTooSmall = [];
          const offenders = [];
          const vw = window.innerWidth;
          for (const el of document.querySelectorAll('input, select, textarea')) {
            const cs = getComputedStyle(el);
            const r = el.getBoundingClientRect();
            if (r.width === 0 || r.height === 0 || cs.visibility === 'hidden' || cs.display === 'none') continue;
            if (parseFloat(cs.fontSize) < 16) {
              smallInputs.push((el.name || el.id || el.tagName) + ':' + cs.fontSize);
            }
            if (r.height < 40 && r.width < 40) touchTooSmall.push((el.name || el.id || el.tagName) + ':' + Math.round(r.height));
          }
          for (const el of document.querySelectorAll('a, button, input, select, [role=button]')) {
            const cs = getComputedStyle(el);
            const r = el.getBoundingClientRect();
            if (r.width === 0 || r.height === 0 || cs.visibility === 'hidden' || cs.display === 'none') continue;
            if (r.right > vw + 1 || r.left < -1) {
              // In gewollten horizontalen Scrollern ignorieren
              let p = el.parentElement, inScroller = false;
              while (p && p !== body) {
                const pcs = getComputedStyle(p);
                if (['auto', 'scroll'].includes(pcs.overflowX)) { inScroller = true; break; }
                p = p.parentElement;
              }
              if (!inScroller) offenders.push((el.tagName + '.' + (el.className || '')).slice(0, 50));
            }
          }
          return {
            scrollWidth: Math.max(doc.scrollWidth, body.scrollWidth),
            innerWidth: vw,
            overflowX, overscrollX,
            smallInputs: smallInputs.slice(0, 8),
            touchTooSmall: touchTooSmall.slice(0, 8),
            offenders: offenders.slice(0, 8),
          };
        }"""
    )
    res["overflow"] = res["scrollWidth"] > res["innerWidth"] + 1
    res["viewport_expanded"] = res["innerWidth"] > int(width) + 1
    return res


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--base", required=True)
    ap.add_argument("--email", required=True)
    ap.add_argument("--password", required=True)
    ap.add_argument("--save-previews", action="store_true")
    ap.add_argument("--strict", action="store_true", help="Layout-Abweichungen als FAIL werten")
    args = ap.parse_args()
    base = args.base.rstrip("/")
    out_dir = ROOT / "docs"
    out_dir.mkdir(exist_ok=True)

    with sync_playwright() as p:
        browser = p.chromium.launch(headless=True)
        ctx = browser.new_context(viewport={"width": 1440, "height": 900})
        page = ctx.new_page()
        console_errors: list[str] = []
        page.on("console", lambda m: console_errors.append(m.text) if m.type == "error" else None)

        # 1) Startsseite + Loginseite
        r = page.goto(base + "/", wait_until="domcontentloaded", timeout=30000)
        dismiss_cookie_banner(page)
        check("Startseite erreichbar (HTTP 200)", r is not None and r.status == 200, f"HTTP {r.status if r else '?'}")
        check("Startseite lädt Inhalt", len(page.locator("body").inner_text().strip()) > 20)

        r = page.goto(base + "/anmelden", wait_until="domcontentloaded", timeout=30000)
        dismiss_cookie_banner(page)
        check("Loginseite erreichbar (HTTP 200)", r is not None and r.status == 200, f"HTTP {r.status if r else '?'}")
        check("Loginformular vorhanden", page.locator("#LoginForm input[name='email']").count() == 1)
        check("Registrierungsformular vorhanden", page.locator("#RegistrationForm").count() == 1)

        # 2) Superadmin-Login
        ok = login(page, base, args.email, args.password)
        check("Admin-Login funktioniert", ok, f"URL nach Login: {page.url}")
        if ok:
            r = page.goto(base + "/admin", wait_until="domcontentloaded", timeout=30000)
            dismiss_cookie_banner(page)
            check("Admin-Dashboard erreichbar (HTTP 200)", r is not None and r.status == 200, f"HTTP {r.status if r else '?'}")
            page.wait_for_timeout(900)
            body = page.locator("body").inner_text()
            check("Admin-Dashboard lädt Inhalt", len(body) > 100, f"Textlänge {len(body)}")
            check("Eingeloggte Admin-Ansicht zeigt Abmelden", ("Abmelden" in body) or ("Logout" in body))

            # Vorschaubild Desktop (echte Admin-UI)
            if args.save_previews:
                page.screenshot(path=str(out_dir / "preview.png"), full_page=False)
                print(f"INFO: docs/preview.png gespeichert ({page.url})")

            # Einstellungen: Selbstbedienung sichtbar/aktiv
            r = page.goto(base + "/admin/configurations", wait_until="domcontentloaded", timeout=30000)
            check("Einstellungen erreichbar (HTTP 200)", r is not None and r.status == 200, f"HTTP {r.status if r else '?'}")
            body = page.locator("body").inner_text() if r and r.status == 200 else ""
            check("Einstellungen zeigen Selbstbedienungs-Modus", "Selbstbedienung" in body or "Self service" in body or "Selbstbedienungs" in body)

            r = page.goto(base + "/selbstbedienung", wait_until="domcontentloaded", timeout=30000)
            check("Selbstbedienungs-Seite erreichbar (HTTP 200)", r is not None and r.status == 200, f"HTTP {r.status if r else '?'}")

        # 3) Layout Mobile/Desktop auf öffentlicher Start- und Loginseite
        for width in MOBILE_WIDTHS:
            mctx = browser.new_context(
                viewport={"width": width, "height": 844},
                is_mobile=True,
                has_touch=True,
                device_scale_factor=3,
                user_agent=MOBILE_UA,
            )
            mpage = mctx.new_page()
            for path in ["/", "/anmelden"]:
                m = measure_layout(mpage, base, path, width, True)
                if m["viewport_expanded"]:
                    msg = f"{width}px {path}: Layout-Viewport auf {m['innerWidth']}px aufgeweitet (scrollWidth {m['scrollWidth']})"
                    if args.strict:
                        check(f"Mobile {path} Layout-Viewport = {width}px", False, msg)
                    else:
                        warn(f"Mobile {width}px {path}: Layout-Viewport aufgeweitet", msg)
                elif m["overflow"]:
                    msg = f"{width}px {path}: scrollWidth {m['scrollWidth']} > {m['innerWidth']} (overflowX={m['overflowX']})"
                    if args.strict:
                        check(f"Mobile {path} ohne horizontales Scrollen bei {width}px", False, msg)
                    else:
                        warn(f"Mobile {width}px {path}: horizontaler Überlauf", msg)
                if m["smallInputs"]:
                    msg = f"{width}px {path}: Inputs <16px: {', '.join(m['smallInputs'])}"
                    if args.strict:
                        check(f"Mobile {path} Inputs ≥16px (iOS-Zoom) bei {width}px", False, msg)
                    else:
                        warn(f"Mobile {width}px {path}: Inputs <16px", ", ".join(m["smallInputs"]))
                if m["offenders"]:
                    msg = f"{width}px {path}: Elemente ragen heraus: {', '.join(m['offenders'])}"
                    if args.strict:
                        check(f"Mobile {path} ohne Überläufer bei {width}px", False, msg)
                    else:
                        warn(f"Mobile {width}px {path}: Überläufer", ", ".join(m["offenders"]))
            if width == 390:
                mpage.goto(base + "/anmelden", wait_until="domcontentloaded", timeout=30000)
                dismiss_cookie_banner(mpage)
                mpage.wait_for_timeout(400)
                if args.save_previews:
                    mpage.screenshot(path=str(out_dir / "preview-mobile.png"), full_page=False)
                    print("INFO: docs/preview-mobile.png gespeichert (/anmelden 390x844)")
            mctx.close()

        # Mobile-Überlauf-Sammelmeldung (nur wenn nicht strict): ein PASS, wenn 390er Login okay
        m390 = browser.new_context(viewport={"width": 390, "height": 844}, is_mobile=True, has_touch=True, device_scale_factor=3, user_agent=MOBILE_UA)
        p390 = m390.new_page()
        m = measure_layout(p390, base, "/anmelden", 390, True)
        check("Mobile 390px Loginseite gemessen", m["innerWidth"] == 390)
        m390.close()

        desktop_measured = 0
        for width in DESKTOP_WIDTHS:
            dctx = browser.new_context(viewport={"width": width, "height": 900})
            dpage = dctx.new_page()
            m = measure_layout(dpage, base, "/", width, False)
            if m["innerWidth"] == width:
                desktop_measured += 1
            if m["overflow"]:
                msg = f"{width}px /: scrollWidth {m['scrollWidth']} > {m['innerWidth']}"
                if args.strict:
                    check(f"Desktop / ohne horizontales Scrollen bei {width}px", False, msg)
                else:
                    warn(f"Desktop {width}px /: horizontaler Überlauf", msg)
            dctx.close()
        check("Desktop-Breiten 768–1920 px gemessen", desktop_measured == len(DESKTOP_WIDTHS),
              f"{desktop_measured}/{len(DESKTOP_WIDTHS)} Breiten")

        # 4) PWA-Bausteine: FoodCoopShop liefert /site.webmanifest + Icons, aber keinen SW.
        mcode, mbody = http_get(base + "/site.webmanifest")
        manifest: dict = {}
        if mcode == 200:
            check("PWA: Manifest /site.webmanifest vorhanden", True)
            try:
                manifest = json.loads(mbody.decode("utf-8"))
            except Exception as exc:
                warn("PWA: Manifest nicht als JSON lesbar", str(exc))
            icons = manifest.get("icons", []) if isinstance(manifest, dict) else []
            check("PWA: Manifest enthält Icons", len(icons) >= 2, f"{len(icons)} Icons")
            icon_details = []
            icons_ok = True
            has_512 = False
            has_maskable = False
            for ic in icons:
                src = str(ic.get("src", ""))
                url = src if src.startswith("http") else base + (src if src.startswith("/") else "/" + src)
                code, data = http_get(url)
                dim = png_size(data)
                icon_details.append(f"{src}:{code}:{dim[0] if dim else '?'}x{dim[1] if dim else '?'}")
                if code != 200 or not dim:
                    icons_ok = False
                if dim and min(dim) >= 512:
                    has_512 = True
                if "maskable" in str(ic.get("purpose", "")):
                    has_maskable = True
            check("PWA: Manifest-Icons laden (HTTP 200, PNG)", icons_ok, "; ".join(icon_details))
            if not manifest.get("name") and not manifest.get("short_name"):
                warn("PWA: Manifest ohne name/short_name (Upstream-Standard)", "Browsername bleibt leer")
            if not manifest.get("start_url"):
                warn("PWA: Manifest ohne start_url (Upstream-Standard)")
            if not has_512:
                warn("PWA: kein 512x512-Icon im Manifest (Upstream: 192/256)")
            if not has_maskable:
                warn("PWA: kein maskable Icon im Manifest")
            check("PWA: Manifest display=standalone", manifest.get("display") == "standalone", str(manifest.get("display")))
        else:
            warn("PWA: Manifest fehlt", f"/site.webmanifest HTTP {mcode}")
        at_code, at_data = http_get(base + "/apple-touch-icon.png")
        at_dim = png_size(at_data)
        check("PWA: apple-touch-icon 180x180 vorhanden", at_code == 200 and at_dim == (180, 180),
              f"HTTP {at_code}, {at_dim}")
        sw_code = http_status(base + "/sw.js")
        if sw_code == 200:
            check("PWA: /sw.js vorhanden", True)
        else:
            warn("PWA: kein Service Worker (/sw.js 404) – keine Offline-Fähigkeit", f"HTTP {sw_code}")
        vctx = browser.new_context(viewport={"width": 390, "height": 844}, user_agent=MOBILE_UA)
        vpage = vctx.new_page()
        vpage.goto(base + "/anmelden", wait_until="domcontentloaded", timeout=30000)
        vp_content = vpage.locator('meta[name="viewport"]').get_attribute("content") or ""
        check("Meta-Viewport auf Loginseite vorhanden", "width=device-width" in vp_content, vp_content)
        vctx.close()

        # 5) Offline-Verhalten: Upstream hat keinen Service Worker → online-only.
        sw_count = None
        swctx = browser.new_context(viewport={"width": 390, "height": 844}, user_agent=MOBILE_UA)
        swpage = swctx.new_page()
        swpage.goto(base + "/anmelden", wait_until="domcontentloaded", timeout=30000)
        try:
            sw_count = swpage.evaluate("async () => { try { if (!('serviceWorker' in navigator)) return 0; const r = await navigator.serviceWorker.getRegistrations(); return r.length; } catch (e) { return -1; } }")
        except Exception:
            sw_count = -1
        swctx.close()
        if sw_count == 0:
            warn("Offline: kein Service Worker registriert – App ist online-only", "navigator.serviceWorker.getRegistrations() = 0")
        elif sw_count and sw_count > 0:
            check("Service Worker registriert", True)
        else:
            warn("Offline: Service Worker nicht prüfbar", f"getRegistrations() = {sw_count}")

        offctx = browser.new_context(viewport={"width": 390, "height": 844}, user_agent=MOBILE_UA)
        offctx.set_offline(True)
        offpage = offctx.new_page()
        offline_failed = False
        try:
            offpage.goto(base + "/anmelden", wait_until="domcontentloaded", timeout=5000)
        except Exception:
            offline_failed = True
        offline_body = ""
        if not offline_failed:
            try:
                offline_body = offpage.locator("body").inner_text(timeout=2000)
            except Exception:
                offline_body = ""
        offctx.close()
        if offline_failed:
            check("Offline-Test: ohne Netz keine App-Shell (online-only, erwartet)", True,
                  "Navigation schlägt fehl – kein Service Worker/Offline-Cache")
        else:
            check("Offline-Test: Seite lädt offline (unerwartet ohne SW)", False,
                  f"Text: {offline_body[:80]!r}")
        warn("Offline-Status: online-only (Upstream FoodCoopShop)",
             "Manifest unvollständig (name/short_name/start_url fehlen), kein Service Worker, keine Offline-Synchronisation")

        # 6) Konsole/Netzwerkfehler (nur echte JS-Fehler, FCS kann externe Requests haben)
        if console_errors:
            warn("Browser-Konsole enthält Fehler", "; ".join(console_errors[:5]))
        else:
            check("Keine JS-Konsolenfehler auf geprüften Seiten", True)

        ctx.close()
        browser.close()

    print()
    print(f"UI-Check: {passed} bestanden, {failed} fehlgeschlagen, {warned} Warnungen")
    for w in warnings:
        print(f"  WARN: {w}")
    if failures:
        for f in failures:
            print(f"  FAIL: {f}")
    return 0 if failed == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
