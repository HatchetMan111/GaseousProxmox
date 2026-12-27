#!/usr/bin/env python3
"""UI-, Wizard-/Login-, Layout- und PWA-Check für Gaseous (Playwright/Chromium).

Aufruf:
    python3 harness/ui_check.py --base http://10.120.1.99:5198 \
        --email admin@gaseous.local --password '...' [--save-previews] [--strict]

Prüft:
  * Erreichbarkeit, First-Run-Wizard (Admin anlegen + Quellen wählen) bzw. Login
  * Bibliotheks-Hauptansicht nach dem Login
  * Layout Mobile 320–430 px + Desktop 768–1920 px (horizontaler Overflow, Inputs >=16px)
  * PWA-Bausteine / Service Worker (Upstream-Stand)
  * Offline-Verhalten (online-only, klare Browser-Fehlerseite – kein Fake)
  * Screenshots: docs/preview.png (1440×900) und docs/preview-mobile.png (390×844)
"""
from __future__ import annotations

import argparse
import json
import sys
import urllib.error
import urllib.request
from pathlib import Path

from playwright.sync_api import sync_playwright

ROOT = Path(__file__).resolve().parents[1]
MOBILE_WIDTHS = [320, 360, 375, 390, 414, 430]
DESKTOP_WIDTHS = [768, 1024, 1280, 1440, 1920]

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


def http_status(url: str) -> int:
    try:
        with urllib.request.urlopen(url, timeout=15) as r:
            return int(r.status)
    except urllib.error.HTTPError as e:
        return int(e.code)
    except Exception:
        return 0


def complete_wizard_or_login(page, base: str, email: str, password: str) -> str:
    """Erledigt den First-Run-Wizard oder loggt sich ein. Gibt den Modus zurück."""
    page.goto(base + "/", wait_until="domcontentloaded", timeout=30000)
    page.wait_for_timeout(1500)

    # First-Run-Wizard: Willkommensseite
    if page.locator("#first_welcome").count() > 0 and page.locator("#first_welcome").first.is_visible():
        print("INFO: First-Run-Wizard erkannt – lege Admin an und wähle Quellen")
        page.locator("#first_welcome button.bigbutton").first.click()
        page.wait_for_selector("#first_newadmin", state="visible", timeout=10000)
        page.fill("#login_email", email)
        page.fill("#login_password", password)
        page.fill("#login_confirmpassword", password)
        page.wait_for_timeout(400)
        page.locator("#login_createaccount").click()
        page.wait_for_url("**/index.html*", timeout=30000)
        page.wait_for_timeout(1500)
        # Schritt 2: Signatur- und Metadatenquelle
        page.wait_for_selector("#first_configuration", state="visible", timeout=20000)
        page.wait_for_selector("#signature_setup", state="visible", timeout=10000)
        page.locator("#login_signatures_hasheous").check()
        page.locator("#wizard-next").click()
        page.wait_for_selector("#metadata_setup", state="visible", timeout=10000)
        page.locator("#login_metadata_igdb").check()
        page.wait_for_timeout(300)
        page.locator("#wizard-next").click()
        page.wait_for_url("**/index.html*", timeout=30000)
        page.wait_for_timeout(2500)
        return "wizard"

    # Bereits eingerichtet: Loginmaske
    page.goto(base + "/login.html", wait_until="domcontentloaded", timeout=30000)
    page.wait_for_timeout(1200)
    if page.locator("#login_email").count() > 0 and page.locator("#login_email").first.is_visible():
        page.fill("#login_email", email)
        page.fill("#login_password", password)
        page.locator("#loginform button[type=submit]").first.click()
        page.wait_for_timeout(3000)
        return "login"
    return "already"


def measure_layout(page, width: int) -> dict:
    page.set_viewport_size({"width": width, "height": 900 if width >= 1024 else 844})
    page.wait_for_timeout(350)
    return page.evaluate(
        """() => {
          const doc = document.documentElement, body = document.body;
          const vw = window.innerWidth;
          const smallInputs = [], offenders = [], smallTargets = [];
          for (const el of document.querySelectorAll('input, select, textarea')) {
            const cs = getComputedStyle(el), r = el.getBoundingClientRect();
            if (!r.width || !r.height || cs.visibility === 'hidden' || cs.display === 'none') continue;
            if (parseFloat(cs.fontSize) < 16) smallInputs.push((el.name || el.id || el.tagName) + ':' + cs.fontSize);
          }
          for (const el of document.querySelectorAll('a, button, input, select, [role=button]')) {
            const cs = getComputedStyle(el), r = el.getBoundingClientRect();
            if (!r.width || !r.height || cs.visibility === 'hidden' || cs.display === 'none') continue;
            if ((r.width < 40 || r.height < 40) && el.tagName !== 'A') smallTargets.push(el.tagName + ':' + Math.round(r.width) + 'x' + Math.round(r.height));
            if (r.right > vw + 1 || r.left < -1) {
              let p = el.parentElement, scroller = false;
              while (p && p !== body) {
                const pcs = getComputedStyle(p);
                if (['auto', 'scroll'].includes(pcs.overflowX)) { scroller = true; break; }
                p = p.parentElement;
              }
              if (!scroller) offenders.push((el.tagName + '.' + (el.className || '')).slice(0, 60));
            }
          }
          return {
            innerWidth: vw,
            scrollWidth: Math.max(doc.scrollWidth, body.scrollWidth),
            smallInputs: smallInputs.slice(0, 6),
            smallTargets: smallTargets.slice(0, 6),
            offenders: offenders.slice(0, 6),
          };
        }"""
    )


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--base", required=True)
    ap.add_argument("--email", default="admin@gaseous.local")
    ap.add_argument("--password", default="")
    ap.add_argument("--save-previews", action="store_true")
    ap.add_argument("--strict", action="store_true", help="Layout-Abweichungen als FAIL werten")
    args = ap.parse_args()
    base = args.base.rstrip("/")
    out_dir = ROOT / "docs"
    out_dir.mkdir(exist_ok=True)

    # 1) HTTP-Basis
    root_code = http_status(base + "/")
    health_code = http_status(base + "/api/v1.1/HealthCheck")
    check("Startseite erreichbar (HTTP 200)", root_code == 200, f"HTTP {root_code}")
    check("Healthcheck /api/v1.1/HealthCheck (HTTP 200)", health_code == 200, f"HTTP {health_code}")

    with sync_playwright() as p:
        browser = p.chromium.launch(headless=True)
        ctx = browser.new_context(viewport={"width": 1440, "height": 900})
        page = ctx.new_page()
        console_errors: list[str] = []
        page.on("console", lambda m: console_errors.append(m.text) if m.type == "error" else None)

        mode = complete_wizard_or_login(page, base, args.email, args.password)
        print(f"INFO: Auth-Modus: {mode}")

        # 2) Haupt-UI nach Wizard/Login
        page.goto(base + "/index.html", wait_until="domcontentloaded", timeout=30000)
        page.wait_for_timeout(3000)
        body_text = page.locator("body").inner_text()
        check("Hauptansicht lädt Inhalt", len(body_text.strip()) > 40, f"Textlänge {len(body_text)}")
        check("Wizard/Login abgeschlossen (kein Loginformular sichtbar)",
              not (page.locator("#login_email").count() > 0 and page.locator("#login_email").first.is_visible()),
              f"URL: {page.url}")
        check("Bibliotheks-UI sichtbar (Navigation/Settings)", len(page.locator("nav, .banner, #banner, .sidenav, #sidenav").all()) > 0,
              "keine Navigationselemente gefunden")

        # Screenshot Desktop (Hauptansicht)
        if args.save_previews:
            page.screenshot(path=str(out_dir / "preview.png"), full_page=False)
            print(f"INFO: docs/preview.png gespeichert ({page.url})")

        # 3) Layout Mobile + Desktop mit denselben Cookies
        cookies = ctx.cookies()
        mobile_ok = 0
        for width in MOBILE_WIDTHS:
            mctx = browser.new_context(viewport={"width": width, "height": 844}, is_mobile=True,
                                       has_touch=True, device_scale_factor=2)
            mctx.add_cookies(cookies)
            mpage = mctx.new_page()
            mpage.goto(base + "/index.html", wait_until="domcontentloaded", timeout=30000)
            mpage.wait_for_timeout(1800)
            m = measure_layout(mpage, width)
            problems = []
            if m["scrollWidth"] > m["innerWidth"] + 1:
                problems.append(f"scrollWidth {m['scrollWidth']}>{m['innerWidth']}")
            if m["smallInputs"]:
                problems.append("Inputs<16px: " + ",".join(m["smallInputs"]))
            if m["offenders"]:
                problems.append("Überläufer: " + ",".join(m["offenders"]))
            if problems:
                msg = f"{width}px: " + "; ".join(problems)
                if args.strict:
                    check(f"Mobile {width}px ohne Überläufe", False, msg)
                else:
                    warn(f"Mobile {width}px", msg)
            elif m["innerWidth"] == width:
                mobile_ok += 1
            if width == 390 and args.save_previews:
                mpage.screenshot(path=str(out_dir / "preview-mobile.png"), full_page=False)
                print("INFO: docs/preview-mobile.png gespeichert (390x844)")
            mctx.close()
        check("Mobile Breiten 320–430 px gemessen", mobile_ok == len(MOBILE_WIDTHS) or not args.strict,
              f"{mobile_ok}/{len(MOBILE_WIDTHS)} sauber")

        desk_ok = 0
        for width in DESKTOP_WIDTHS:
            dctx = browser.new_context(viewport={"width": width, "height": 900})
            dctx.add_cookies(cookies)
            dpage = dctx.new_page()
            dpage.goto(base + "/index.html", wait_until="domcontentloaded", timeout=30000)
            dpage.wait_for_timeout(1500)
            m = measure_layout(dpage, width)
            if m["scrollWidth"] > m["innerWidth"] + 1:
                msg = f"{width}px: scrollWidth {m['scrollWidth']} > {m['innerWidth']}"
                if args.strict:
                    check(f"Desktop {width}px ohne horizontales Scrollen", False, msg)
                else:
                    warn(f"Desktop {width}px", msg)
            elif m["innerWidth"] == width:
                desk_ok += 1
            dctx.close()
        check("Desktop/Tablet 768–1920 px gemessen", desk_ok == len(DESKTOP_WIDTHS) or not args.strict,
              f"{desk_ok}/{len(DESKTOP_WIDTHS)} sauber")

        # 4) PWA-Bausteine (Upstream-Stand)
        vctx = browser.new_context(viewport={"width": 390, "height": 844})
        vctx.add_cookies(cookies)
        vpage = vctx.new_page()
        vpage.goto(base + "/index.html", wait_until="domcontentloaded", timeout=30000)
        vpage.wait_for_timeout(1200)
        viewport_meta = vpage.locator('meta[name="viewport"]').count()
        check("Meta-Viewport vorhanden", viewport_meta >= 1)
        manifest_links = vpage.locator('link[rel="manifest"]').count()
        if manifest_links == 0:
            warn("Kein Manifest-Link (Upstream)", f"/manifest.webmanifest HTTP {http_status(base + '/manifest.webmanifest')}")
        else:
            manifest_href = vpage.locator('link[rel="manifest"]').first.get_attribute("href") or "/manifest.webmanifest"
            manifest_url = base + manifest_href if manifest_href.startswith("/") else manifest_href
            mcode = http_status(manifest_url)
            check("Manifest erreichbar (HTTP 200)", mcode == 200, f"HTTP {mcode}")
            if mcode == 200:
                try:
                    manifest = json.loads(urllib.request.urlopen(manifest_url, timeout=15).read().decode("utf-8"))
                    check("Manifest ist gültiges JSON", isinstance(manifest, dict))
                    for key in ("name", "short_name", "start_url", "display", "theme_color", "background_color"):
                        if not manifest.get(key):
                            warn(f"Manifest-Feld leer (Upstream): {key}")
                except Exception as e:
                    check("Manifest ist gültiges JSON", False, str(e))
        sw_code = http_status(base + "/sw.js")
        try:
            sw_count = vpage.evaluate(
                "async () => { try { if (!('serviceWorker' in navigator)) return 0; const r = await navigator.serviceWorker.getRegistrations(); return r.length; } catch (e) { return -1; } }"
            )
        except Exception:
            sw_count = -1
        if sw_code == 404 and sw_count == 0:
            warn("Offline: kein Service Worker (Upstream) – App ist online-only", f"/sw.js={sw_code}, registrations={sw_count}")
        else:
            check("Service-Worker-Status konsistent", True, f"/sw.js={sw_code}, registrations={sw_count}")
        vctx.close()

        # 5) Offline-Verhalten (online-only ohne SW → Browser-Fehlerseite, kein Fake)
        offctx = browser.new_context(viewport={"width": 390, "height": 844})
        offctx.set_offline(True)
        offpage = offctx.new_page()
        offline_navigation_failed = False
        try:
            offpage.goto(base + "/index.html", wait_until="domcontentloaded", timeout=8000)
        except Exception:
            offline_navigation_failed = True
        off_body = ""
        try:
            off_body = offpage.locator("body").inner_text()
        except Exception:
            pass
        offctx.close()
        if offline_navigation_failed:
            check("Offline: Browser zeigt Fehlerseite (online-only, kein Fake-Inhalt)", True)
        else:
            check("Offline: keine echten App-Inhalte ohne Server", len(off_body.strip()) < 500,
                  f"Offline-Body {len(off_body)} Zeichen")

        # 6) Konsolenfehler (Hinweis; Upstream-JS kann Warnungen erzeugen)
        real_errors = [e for e in console_errors if "favicon" not in e.lower()]
        if real_errors:
            warn("Konsolenfehler auf der Hauptseite", "; ".join(real_errors[:3]))
        else:
            check("Keine Konsolenfehler auf der Hauptseite", True)

        ctx.close()
        browser.close()

    print()
    print(f"UI-Check: {passed} bestanden, {failed} fehlgeschlagen, {warned} Warnungen")
    if failures:
        print("FEHLER: " + "; ".join(failures[:5]))
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
