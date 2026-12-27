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
        try:
            page.wait_for_selector("#first_configuration", state="hidden", timeout=30000)
        except Exception:
            page.wait_for_timeout(2000)
        page.wait_for_timeout(3000)
        return "wizard"

    # Bereits eingerichtet: Loginmaske (liegt auf / bzw. /index.html)
    page.goto(base + "/", wait_until="domcontentloaded", timeout=30000)
    page.wait_for_timeout(1800)
    if page.locator("#login_email").count() > 0 and page.locator("#login_email").first.is_visible():
        page.fill("#login_email", email)
        page.fill("#login_password", password)
        page.locator("#loginform button[type=submit]").first.click()
        page.wait_for_timeout(3500)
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
    ap.add_argument("--sw-base", default="", help="URL mit Secure Context (z. B. http://localhost:15198 per SSH-Tunnel) für SW-/Offline-Test")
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

        # 2) Haupt-UI nach Wizard/Login: Bibliotheksseite
        page.goto(base + "/index.html?page=library", wait_until="domcontentloaded", timeout=30000)
        page.wait_for_timeout(3500)
        body_text = page.locator("body").inner_text()
        check("Hauptansicht lädt Inhalt", len(body_text.strip()) > 40, f"Textlänge {len(body_text)}")
        check("Wizard/Login abgeschlossen (kein Loginformular sichtbar)",
              not (page.locator("#login_email").count() > 0 and page.locator("#login_email").first.is_visible()),
              f"URL: {page.url}")
        check("Banner-Navigation sichtbar (#banner_target/#banner_cog)",
              page.locator("#banner_target").count() > 0 and page.locator("#banner_cog").count() > 0,
              "Banner fehlt")
        content_text = page.evaluate("document.getElementById('content')?.innerText || ''")
        check("Bibliotheks-Ansicht geladen (#games_library + Filter)",
              page.locator("#games_library").count() > 0 and page.locator("#games_filter").count() > 0,
              f"content={len(content_text.strip())} Zeichen")

        # Screenshot Desktop (Bibliotheks-Ansicht)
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
            mpage.goto(base + "/index.html?page=library", wait_until="domcontentloaded", timeout=30000)
            mpage.wait_for_timeout(2500)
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
            dpage.goto(base + "/index.html?page=library", wait_until="domcontentloaded", timeout=30000)
            dpage.wait_for_timeout(2000)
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

        # 4) PWA-Bausteine (Upstream: site.webmanifest, Icons, Service Worker)
        vctx = browser.new_context(viewport={"width": 390, "height": 844})
        vctx.add_cookies(cookies)
        vpage = vctx.new_page()
        vpage.goto(base + "/index.html", wait_until="domcontentloaded", timeout=30000)
        vpage.wait_for_timeout(1200)
        check("Meta-Viewport vorhanden", vpage.locator('meta[name="viewport"]').count() >= 1)
        vp_content = vpage.locator('meta[name="viewport"]').first.get_attribute("content") or ""
        if "viewport-fit=cover" not in vp_content:
            warn("Viewport ohne viewport-fit=cover (Upstream)", vp_content)
        check("Apple-Meta-Tags vorhanden", vpage.locator('meta[name="apple-mobile-web-app-capable"]').count() >= 1)
        check("apple-touch-icon verlinkt", vpage.locator('link[rel="apple-touch-icon"]').count() >= 1)
        manifest_links = vpage.locator('link[rel="manifest"]').count()
        manifest = {}
        if manifest_links == 0:
            warn("Kein Manifest-Link (Upstream)", "PWA-Install-Prompt eingeschränkt")
        else:
            manifest_href = vpage.locator('link[rel="manifest"]').first.get_attribute("href") or "/site.webmanifest"
            manifest_url = base + manifest_href if manifest_href.startswith("/") else manifest_href
            mcode = http_status(manifest_url)
            check("Manifest erreichbar (HTTP 200)", mcode == 200, f"HTTP {mcode} ({manifest_url})")
            if mcode == 200:
                try:
                    manifest = json.loads(urllib.request.urlopen(manifest_url, timeout=15).read().decode("utf-8"))
                    check("Manifest ist gültiges JSON", isinstance(manifest, dict))
                    for key in ("name", "short_name", "start_url", "display", "theme_color", "background_color"):
                        check(f"Manifest enthält {key}", bool(manifest.get(key)), f"Wert: {manifest.get(key)!r}")
                    icons = manifest.get("icons") or []
                    sizes = {ic.get("sizes"): ic for ic in icons}
                    has_192 = any(ic.get("sizes") == "192x192" for ic in icons)
                    has_512 = any(ic.get("sizes") == "512x512" for ic in icons)
                    has_maskable = any("maskable" in (ic.get("purpose") or "") for ic in icons)
                    check("Manifest-Icons 192x192 + 512x512 + maskable", has_192 and has_512 and has_maskable,
                          f"sizes={[ic.get('sizes') for ic in icons]}, purposes={[ic.get('purpose') for ic in icons]}")
                    for ic in icons:
                        src = ic.get("src") or ""
                        icon_url = base + src if src.startswith("/") else src
                        code = http_status(icon_url)
                        check(f"Manifest-Icon {src} erreichbar", code == 200, f"HTTP {code}")
                        if code == 200 and ic.get("sizes") in ("192x192", "512x512"):
                            want = ic["sizes"].split("x")
                            dims = vpage.evaluate(
                                """async (u) => new Promise(res => { const i = new Image(); i.onload = () => res([i.naturalWidth, i.naturalHeight]); i.onerror = () => res([0, 0]); i.src = u; })""",
                                icon_url,
                            )
                            check(f"Icon {src} hat Maße {ic['sizes']}", dims == [int(want[0]), int(want[1])], str(dims))
                except Exception as e:
                    check("Manifest ist gültiges JSON", False, str(e))
        ati_code = http_status(base + "/apple-touch-icon.png")
        check("apple-touch-icon.png erreichbar (HTTP 200)", ati_code == 200, f"HTTP {ati_code}")
        if ati_code == 200:
            adims = vpage.evaluate(
                """async (u) => new Promise(res => { const i = new Image(); i.onload = () => res([i.naturalWidth, i.naturalHeight]); i.onerror = () => res([0, 0]); i.src = u; })""",
                base + "/apple-touch-icon.png",
            )
            check("apple-touch-icon ist 180x180", adims == [180, 180], str(adims))
        sw_code = http_status(base + "/service-worker.js")
        check("Service Worker /service-worker.js erreichbar (HTTP 200)", sw_code == 200, f"HTTP {sw_code}")
        plist_code = http_status(base + "/pwa-file-list.json")
        check("Precache-Liste /pwa-file-list.json erreichbar (HTTP 200)", plist_code == 200, f"HTTP {plist_code}")
        vctx.close()

        # 5) Service Worker + Offline: im LAN (http://IP) kein Secure Context → SW nur über
        #    localhost-Tunnel (oder HTTPS). sw_base ist z. B. http://localhost:15198.
        sw_base = args.sw_base.rstrip("/") if args.sw_base else ""
        if sw_base:
            swctx = browser.new_context(viewport={"width": 390, "height": 844})
            swpage = swctx.new_page()
            sw_errors: list[str] = []
            swpage.on("console", lambda m: sw_errors.append(m.text) if m.type == "error" else None)
            swpage.goto(sw_base + "/index.html", wait_until="domcontentloaded", timeout=30000)
            sw_ready = False
            try:
                swpage.wait_for_function(
                    "async () => { if (!('serviceWorker' in navigator)) return false; const r = await navigator.serviceWorker.ready; return !!(r && r.active); }",
                    timeout=25000,
                )
                sw_ready = True
            except Exception:
                sw_ready = False
            check("Service Worker registriert und aktiv (localhost-Tunnel/HTTPS)", sw_ready)
            if sw_ready:
                # Auf Precache warten (Core-Assets + Dateiliste)
                cached_ok = False
                for _ in range(30):
                    try:
                        cached_ok = swpage.evaluate(
                            """async () => {
                              const names = await caches.keys();
                              for (const n of names) {
                                const c = await caches.open(n);
                                const keys = await c.keys();
                                if (keys.length >= 5) return true;
                              }
                              return false;
                            }"""
                        )
                    except Exception:
                        cached_ok = False
                    if cached_ok:
                        break
                    swpage.wait_for_timeout(1000)
                check("Service-Worker-Cache enthält App-Assets (>= 5 Einträge)", cached_ok)
                api_cached = swpage.evaluate(
                    """async () => {
                      for (const n of await caches.keys()) {
                        const c = await caches.open(n);
                        if (await c.match('/api/v1.1/HealthCheck')) return true;
                      }
                      return false;
                    }"""
                )
                check("API-Antworten werden nicht im SW-Cache gehalten", api_cached is False)

                # Offline: Shell muss aus dem Cache laden, API ist online-only
                swctx.set_offline(True)
                offline_reload_failed = False
                try:
                    swpage.reload(wait_until="domcontentloaded", timeout=15000)
                except Exception:
                    offline_reload_failed = True
                swpage.wait_for_timeout(2000)
                off_title = ""
                off_text = ""
                try:
                    off_title = swpage.title()
                    off_text = swpage.locator("body").inner_text()
                except Exception:
                    pass
                check("Offline: App-Shell lädt aus dem Service-Worker-Cache (kein Browser-Fehler)",
                      not offline_reload_failed and len(off_title.strip()) > 0,
                      f"Reload-Fehler={offline_reload_failed}, title={off_title!r}")
                check("Offline: App-Shell ohne Server-Inhalte (keine Fake-Daten; Bibliothek/API online-only)",
                      len(off_text.strip()) < 2000, f"Offline-Body {len(off_text)} Zeichen")
                swctx.set_offline(False)
            swctx.close()
        else:
            warn("SSH-/localhost-Tunnel nicht angegeben (--sw-base): SW-/Offline-Test übersprungen")

        # 5b) Offline im LAN-HTTP (kein Secure Context → kein SW): Browser-Fehlerseite, kein Fake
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
            check("Offline ohne SW (LAN-HTTP): Browser zeigt Fehlerseite (kein Fake-Inhalt)", True)
        else:
            check("Offline ohne SW (LAN-HTTP): keine echten App-Inhalte ohne Server", len(off_body.strip()) < 500,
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
